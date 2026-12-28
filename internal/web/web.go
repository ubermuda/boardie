// Package web serves the web app. Each page comes with the data it shows, so
// opening an address takes one request.
package web

import (
	"bytes"
	"context"
	"embed"
	"encoding/json"
	"html"
	"io/fs"
	"log/slog"
	"net/http"
	"path"
	"regexp"
	"strings"
	"sync/atomic"

	"github.com/go-chi/chi/v5"
	"github.com/klauspost/compress/gzhttp"

	"github.com/ubermuda/boardie/internal/api"
	"github.com/ubermuda/boardie/internal/boards"
	"github.com/ubermuda/boardie/internal/core"
)

//go:embed all:dist
var built embed.FS

type Site struct {
	api     *api.Server
	files   fs.FS
	present bool

	own, other *look // other is nil without another address for the files
	shown      atomic.Pointer[look]
	warned     bool
}

// look is the page, with its files at one address.
type look struct {
	index  string // the page, split where the server adds to it
	policy string
	assets map[string]string // name without its hash → address
	sums   map[string]string // address → what the browser checks, for another address
}

var (
	inline  = regexp.MustCompile(`(?s)<script(?: type="importmap")?>(.*?)</script>`)
	hashed  = regexp.MustCompile(`^(.+)-[A-Za-z0-9_-]{8}(\.\w+)$`)
	title   = regexp.MustCompile(`<title>.*?</title>`)
	bootTag = regexp.MustCompile(`(<script type="application/json" id="boot">).*?(</script>)`)
)

func New(a *api.Server) *Site {
	files, _ := fs.Sub(built, "dist")
	s := &Site{api: a, files: files, own: &look{}}
	s.shown.Store(s.own)
	b, err := fs.ReadFile(files, "index.html")
	if err != nil {
		return s
	}
	s.present = true
	// An iPhone shows an icon small in its share sheet, and fills the tile only with
	// a picture. The address has to be a whole one.
	index := strings.Replace(string(b), "<!--head-->", `<meta property="og:image" content="`+html.EscapeString(a.Config.URL)+`/icon-maskable-512.png"><!--head-->`, 1)
	*s.own = look{index: index, policy: policy(index, ""), assets: s.addresses("")}
	if at := a.Config.AssetsURL; at != "" {
		index, sums := s.elsewhere(index, at)
		s.other = &look{index: index, policy: policy(index, at), assets: s.addresses(at), sums: map[string]string{}}
		for name, sum := range sums {
			s.other.sums[at+"/assets/"+name] = sum
		}
	}
	return s
}

func (s *Site) addresses(at string) map[string]string {
	out := map[string]string{}
	names, _ := fs.Glob(s.files, "assets/*")
	for _, n := range names {
		if m := hashed.FindStringSubmatch(path.Base(n)); m != nil {
			out[m[1]+m[2]] = at + "/" + n
		}
	}
	return out
}

var pages = []string{"/", "/b/{code}", "/for-you", "/archive", "/settings", "/settings/{tab}", "/setup", "/sign-in", "/reset", "/approve", "/join/{invite}", "/waiting", "/waiting/leave"}

// Mount adds the pages and files of the web app to a router.
func (s *Site) Mount(r chi.Router) {
	r.Group(func(r chi.Router) {
		r.Use(s.api.Page, func(h http.Handler) http.Handler { return gzhttp.GzipHandler(h) })
		for _, p := range pages {
			r.Get(p, s.page)
		}
	})
	r.Get("/assets/*", s.asset)
	for _, f := range []string{"/icon.svg", "/favicon.png", "/icon-192.png", "/icon-512.png", "/icon-maskable-512.png", "/apple-touch-icon.png", "/manifest.json", "/source.tar.gz", "/licenses.txt"} {
		r.Get(f, s.file)
	}
	r.NotFound(func(w http.ResponseWriter, r *http.Request) {
		http.Error(w, "There is nothing at this address.", http.StatusNotFound)
	})
}

// boot is the data a page starts with.
type boot struct {
	Session api.Session           `json:"session"`
	Seq     int64                 `json:"seq"`
	Boards  []boards.BoardSummary `json:"boards,omitempty"`
	Board   *boards.BoardView     `json:"board,omitempty"`
	Card    *api.CardView         `json:"card,omitempty"`
}

func (s *Site) page(w http.ResponseWriter, r *http.Request) {
	h := w.Header()
	h.Set("Cache-Control", "no-store")
	if !s.present {
		http.Error(w, "The web app isn’t built. Run: just build", http.StatusNotImplemented)
		return
	}
	b, name, err := s.load(r.Context(), r.URL.Path, chi.URLParam(r, "code"))
	status := http.StatusOK
	switch core.KindOf(err) {
	case core.KindNotFound, core.KindInvalid:
		status = http.StatusNotFound
	case 0:
		if err != nil {
			slog.Error("a page failed", "error", err)
			http.Error(w, "Something went wrong on the server. Try again.", http.StatusInternalServerError)
			return
		}
	}
	data, err := json.Marshal(b)
	if err != nil {
		http.Error(w, "Something went wrong on the server. Try again.", http.StatusInternalServerError)
		return
	}
	l := s.shown.Load()
	if strings.Contains(r.URL.RawQuery, ownFiles) {
		l = s.own
	}
	var head bytes.Buffer
	head.WriteString(`<link rel="preload" as="font" type="font/woff2" crossorigin href="` + l.assets["figtree-latin-wght-normal.woff2"] + `">`)
	for _, part := range parts(b, r.URL.Path) {
		if at := l.assets[part+".js"]; at != "" {
			head.WriteString(`<link rel="modulepreload" crossorigin href="` + at + `"`)
			if sum := l.sums[at]; sum != "" {
				head.WriteString(` integrity="` + sum + `"`)
			}
			head.WriteString(">")
		}
	}
	if name != "" {
		name += " · "
	}
	page := strings.Replace(l.index, "<!--head-->", head.String(), 1)
	page = title.ReplaceAllLiteralString(page, "<title>"+html.EscapeString(name)+"Boardie</title>")
	// JSON for HTML has no < in it, so it can't end the script early.
	page = bootTag.ReplaceAllStringFunc(page, func(t string) string {
		m := bootTag.FindStringSubmatch(t)
		return m[1] + string(data) + m[2]
	})
	h.Set("Content-Type", "text/html; charset=utf-8")
	h.Set("Content-Security-Policy", l.policy)
	w.WriteHeader(status)
	w.Write([]byte(page))
}

// load reads what a page shows, and its title. Someone not signed in gets
// neither, and can't tell whether a board or card exists.
func (s *Site) load(ctx context.Context, at, code string) (b boot, name string, err error) {
	if b.Session, err = s.api.Session(ctx); err != nil || b.Session.State != "open" {
		return b, "", err
	}
	a, err := core.ActorFrom(ctx)
	if err != nil {
		return b, "", err
	}
	// Read first: the live stream then repeats what the rest may lack.
	if b.Seq, err = s.api.Journal.LastSeq(ctx, a.OwnerID); err != nil {
		return b, "", err
	}
	switch {
	case at == "/":
		b.Boards, err = s.api.Boards.Boards(ctx)
	case boards.IsBoardCode(code):
		v, err := s.api.Boards.BoardPart(ctx, core.ID(code), boards.Part{Recent: true})
		if err != nil {
			return b, "", err
		}
		b.Board, name = &v, v.Board.Name
	case boards.IsCardCode(code):
		c, err := s.api.Card(ctx, core.ID(code))
		if err != nil {
			return b, "", err
		}
		b.Card, name = &c, c.Card.Title
		v, err := s.api.Boards.BoardPart(ctx, c.Card.BoardID, boards.Part{Recent: true})
		if err != nil {
			return b, "", err
		}
		b.Board = &v
	case strings.HasPrefix(at, "/b/"):
		return b, "", core.NotFound("There is nothing at this address.")
	}
	return b, name, err
}

// parts names the pieces of the app a page needs, besides the main one.
func parts(b boot, at string) []string {
	switch {
	case b.Session.State != "open" || b.Session.AskLocal || b.Session.Person != nil && !b.Session.Person.Named || at == "/reset" || at == "/approve" || strings.HasPrefix(at, "/join/") || strings.HasPrefix(at, "/waiting"):
		return []string{"pages"}
	case b.Card != nil || at == "/archive" || at == "/for-you":
		return []string{"rest"}
	case strings.HasPrefix(at, "/settings"):
		return []string{"pages"}
	}
	return nil
}

// asset serves files whose names change with their content.
func (s *Site) asset(w http.ResponseWriter, r *http.Request) {
	name := strings.TrimPrefix(path.Clean(r.URL.Path), "/")
	if _, err := fs.Stat(s.files, name); err != nil {
		http.NotFound(w, r)
		return
	}
	h := w.Header()
	h.Set("Cache-Control", "public, max-age=31536000, immutable")
	h.Set("Vary", "Accept-Encoding")
	for _, enc := range []struct{ name, ext string }{{"br", ".br"}, {"gzip", ".gz"}} {
		if !strings.Contains(r.Header.Get("Accept-Encoding"), enc.name) {
			continue
		}
		if b, err := fs.ReadFile(s.files, name+enc.ext); err == nil {
			switch path.Ext(name) {
			case ".js":
				h.Set("Content-Type", "text/javascript; charset=utf-8")
			case ".css":
				h.Set("Content-Type", "text/css; charset=utf-8")
			case ".svg":
				h.Set("Content-Type", "image/svg+xml")
			}
			h.Set("Content-Encoding", enc.name)
			w.Write(b)
			return
		}
	}
	http.ServeFileFS(w, r, s.files, name)
}

func (s *Site) file(w http.ResponseWriter, r *http.Request) {
	switch path.Ext(r.URL.Path) {
	case ".svg", ".png":
		// The browser asks for an icon with every page. A new one may come a day later.
		w.Header().Set("Cache-Control", "public, max-age=86400")
	}
	http.ServeFileFS(w, r, s.files, strings.TrimPrefix(r.URL.Path, "/"))
}
