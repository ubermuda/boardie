package web

import (
	"archive/tar"
	"bytes"
	"context"
	"io"
	"net/http"
	"net/http/httptest"
	"path"
	"strings"
	"testing"

	"github.com/ubermuda/boardie/internal/api"
	"github.com/ubermuda/boardie/internal/config"
)

// The files that boardie assets writes are what the server wants to find at the other address.
func TestFilesElsewhere(t *testing.T) {
	var b bytes.Buffer
	if err := WriteAssets(&b); err != nil {
		t.Skip(err)
	}
	files := map[string][]byte{}
	for r := tar.NewReader(&b); ; {
		h, err := r.Next()
		if err == io.EOF {
			break
		} else if err != nil {
			t.Fatal(err)
		}
		files["/"+h.Name], _ = io.ReadAll(r)
	}
	allow := "*"
	there := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if allow != "" {
			w.Header().Set("Access-Control-Allow-Origin", allow)
		}
		w.Write(files[strings.TrimPrefix(r.URL.Path, "/boardie")])
	}))
	defer there.Close()
	at := there.URL + "/boardie"
	s := New(&api.Server{Deps: api.Deps{Config: config.Config{URL: "https://boardie.example.com", AssetsURL: at}}})
	check := func() error { return s.same(context.Background(), at, s.loaded()) }

	if err := check(); err != nil {
		t.Error("all files are there:", err)
	}
	main := s.loaded()[0]
	if !strings.HasPrefix(main, "index-") || path.Ext(main) != ".js" {
		t.Errorf("the main script comes first, got %s", main)
	}
	allow = ""
	if check() == nil {
		t.Error("a browser couldn’t use these files")
	}
	allow = "https://boardie.example.com"
	if err := check(); err != nil {
		t.Error(err)
	}
	files["/assets/"+main] = append([]byte("//"), files["/assets/"+main]...)
	if check() == nil {
		t.Error("a changed file wasn’t noticed")
	}

	if s.shown.Load() != s.own || strings.Contains(s.own.index+s.own.policy, at) {
		t.Error("before the check, everything comes from the server")
	}
	if strings.Contains(s.other.index, `="/assets/`) || !strings.Contains(s.other.index, `src="`+at+"/assets/"+main+`" integrity="sha384-`) {
		t.Error("the page doesn’t load its files from the other address, with a checksum")
	}
	if strings.Count(s.other.policy, at+"/assets/") != 3 || strings.Count(s.other.policy, "'sha256-") != strings.Count(s.own.policy, "'sha256-")+2 {
		t.Error("policy:", s.other.policy)
	}
}
