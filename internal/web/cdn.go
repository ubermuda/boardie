package web

import (
	"archive/tar"
	"bytes"
	"context"
	"crypto/sha256"
	"crypto/sha512"
	"encoding/base64"
	"encoding/json"
	"fmt"
	"io"
	"io/fs"
	"log/slog"
	"net/http"
	"path"
	"regexp"
	"strings"
	"time"
)

const (
	checkEvery = time.Minute
	ownFiles   = "files=own" // in a page's address: load nothing from the other one
)

var fileTag = regexp.MustCompile(`(src|href)="/assets/([^"]+)"`)

func integrity(b []byte) string {
	sum := sha512.Sum384(b)
	return "sha384-" + base64.StdEncoding.EncodeToString(sum[:])
}

// loaded names the files that a page loads by itself, the main script first. Its name changes
// with every other one, because it loads them. The page asks for the pictures here.
func (s *Site) loaded() (names []string) {
	all, _ := fs.ReadDir(s.files, "assets")
	for _, f := range all {
		switch path.Ext(f.Name()) {
		case ".js", ".css", ".woff2":
			if names = append(names, f.Name()); strings.HasPrefix(f.Name(), "index-") && path.Ext(f.Name()) == ".js" {
				names[0], names[len(names)-1] = names[len(names)-1], names[0]
			}
		}
	}
	return names
}

// elsewhere changes the page to load its files from another address. The browser refuses a
// script or style that isn't the same as the server's own.
func (s *Site) elsewhere(index, at string) (string, map[string]string) {
	sums, scripts := map[string]string{}, map[string]string{}
	for _, name := range s.loaded() {
		b, _ := fs.ReadFile(s.files, "assets/"+name)
		sums[name] = integrity(b)
		if path.Ext(name) == ".js" {
			scripts[at+"/assets/"+name] = sums[name]
		}
	}
	index = fileTag.ReplaceAllStringFunc(index, func(t string) string {
		m := fileTag.FindStringSubmatch(t)
		return fmt.Sprintf(`%s="%s/assets/%s" integrity="%s"`, m[1], at, m[2], sums[m[2]])
	})
	// The map has the sums of the scripts that load later. The other script opens the page again
	// with the server's own files when the browser can't get these.
	m, _ := json.Marshal(map[string]any{"integrity": scripts})
	from, _ := json.Marshal(at + "/")
	return strings.Replace(index, "<title>", `<script type="importmap">`+string(m)+`</script>`+
		`<script>addEventListener('error',e=>{const u=new URL(location);if((e.target.src||e.target.href||'').startsWith(`+string(from)+`)&&!u.searchParams.has('files')){u.searchParams.set('files','own');location.replace(u)}},true)</script>`+
		"<title>", 1), sums
}

// Run watches the other address, if there is one, until ctx ends. Pages use it only
// while it has the same files as the server.
func (s *Site) Run(ctx context.Context) {
	if s.other == nil {
		return
	}
	at := s.api.Config.AssetsURL
	for {
		names := s.loaded()
		if s.shown.Load() == s.other {
			names = names[:min(1, len(names))] // the others were there before
		}
		err := s.same(ctx, at, names)
		if ctx.Err() != nil {
			return
		}
		switch now := s.shown.Load(); {
		case err == nil && now != s.other:
			s.shown.Store(s.other)
			slog.Info("pages load their files from another address", "address", at)
		case err != nil && (now == s.other || !s.warned):
			s.shown.Store(s.own)
			s.warned = true
			slog.Warn("pages load their files from this server, because the other address doesn’t have them", "address", at, "error", err)
		}
		select {
		case <-ctx.Done():
			return
		case <-time.After(checkEvery):
		}
	}
}

// same checks that the other address has these files, and lets a browser use them.
func (s *Site) same(ctx context.Context, at string, names []string) error {
	ctx, cancel := context.WithTimeout(ctx, 30*time.Second)
	defer cancel()
	for _, name := range names {
		own, err := fs.ReadFile(s.files, "assets/"+name)
		if err != nil {
			return err
		}
		req, err := http.NewRequestWithContext(ctx, http.MethodGet, at+"/assets/"+name, nil)
		if err != nil {
			return err
		}
		req.Header.Set("Origin", s.api.Config.URL)
		res, err := http.DefaultClient.Do(req)
		if err != nil {
			return err
		}
		b, err := io.ReadAll(io.LimitReader(res.Body, int64(len(own))+1))
		res.Body.Close()
		if err != nil {
			return err
		}
		if res.StatusCode != http.StatusOK || !bytes.Equal(b, own) {
			return fmt.Errorf("%s isn’t there, or isn’t the same (%s)", name, res.Status)
		}
		if a := res.Header.Get("Access-Control-Allow-Origin"); a != "*" && a != s.api.Config.URL {
			return fmt.Errorf("%s has no Access-Control-Allow-Origin header", name)
		}
	}
	return nil
}

// headers is how Cloudflare Pages and Netlify are told what to send along.
const headers = `/assets/*
  Access-Control-Allow-Origin: *
  Cache-Control: public, max-age=31536000, immutable
`

// WriteAssets writes a tar with the files that another address has to have.
func WriteAssets(w io.Writer) error {
	s := &Site{}
	s.files, _ = fs.Sub(built, "dist")
	names := s.loaded()
	if len(names) == 0 {
		return fmt.Errorf("the web app isn’t built")
	}
	out := tar.NewWriter(w)
	add := func(name string, b []byte) error {
		if err := out.WriteHeader(&tar.Header{Name: name, Mode: 0o644, Size: int64(len(b))}); err != nil {
			return err
		}
		_, err := out.Write(b)
		return err
	}
	if err := add("_headers", []byte(headers)); err != nil {
		return err
	}
	for _, name := range names {
		b, err := fs.ReadFile(s.files, "assets/"+name)
		if err == nil {
			err = add("assets/"+name, b)
		}
		if err != nil {
			return err
		}
	}
	return out.Close()
}

// policy is what a page may load. at is the other address of its files, or empty.
func policy(index, at string) string {
	files := " 'self'"
	if at != "" {
		files += " " + at + "/assets/"
	}
	p := "default-src 'none'; script-src" + files
	for _, m := range inline.FindAllStringSubmatch(index, -1) {
		sum := sha256.Sum256([]byte(m[1]))
		p += " 'sha256-" + base64.StdEncoding.EncodeToString(sum[:]) + "'"
	}
	return p + "; style-src" + files + "; font-src" + files + "; img-src 'self' data: blob:; connect-src 'self'; manifest-src 'self'; form-action 'self'; base-uri 'none'; frame-ancestors 'none'"
}
