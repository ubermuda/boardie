package app_test

import (
	"path/filepath"
	"regexp"
	"strings"
	"testing"

	"github.com/ubermuda/boardie/internal/config"
)

// A page has its title and data only for someone who may see them, and
// strangers can't tell which boards exist.
func TestPages(t *testing.T) {
	in := start(t)
	owner := in.setUp()
	b := owner.board("Secret </script> plans")
	owner.ok("POST", "/api/v1/lists/"+b.Lists[0].ID+"/cards", map[string]any{"title": "Hidden & card"}, nil)
	var v struct {
		Board struct{ Code string }
		Cards []struct{ ID, Code string }
	}
	owner.ok("GET", "/api/v1/boards/"+b.Board.ID, nil, &v)
	board, card, unknown := "/b/"+v.Board.Code, "/b/"+v.Cards[0].Code, "/b/NOPE"

	status, head, body := owner.send("GET", board, nil)
	page := string(body)
	if status == 501 {
		t.Skip("the web app isn’t built")
	}
	if status != 200 || !strings.Contains(page, "<title>Secret &lt;/script&gt; plans · Boardie</title>") || !strings.Contains(page, "Hidden \\u0026 card") {
		t.Fatalf("board page: %d %s", status, page)
	}
	if strings.Count(page, "</script>") != strings.Count(page, "<script") {
		t.Error("a name ended the script early")
	}
	if !strings.Contains(head.Get("Content-Security-Policy"), "script-src 'self' 'sha256-") || head.Get("Cache-Control") != "no-store" {
		t.Error("headers", head)
	}
	if status, _, body := owner.send("GET", card, nil); status != 200 || !strings.Contains(string(body), "<title>Hidden &amp; card · Boardie</title>") {
		t.Errorf("card page: %d", status)
	}
	// The page names the later files it needs, so that they load at once.
	owner.ok("PATCH", "/api/v1/me", map[string]any{"name": "Owner", "color": "blue"}, nil)
	owner.ok("PATCH", "/api/v1/settings/sign-in", map[string]any{"localSignIn": "ask"}, nil)
	for at, parts := range map[string][]string{card: {"rest"}, "/archive": {"rest"}, "/for-you": {"rest"}, "/settings": {"pages"}, "/reset": {"pages"}} {
		_, _, body := owner.send("GET", at, nil)
		for _, part := range parts {
			if !strings.Contains(string(body), `<link rel="modulepreload" crossorigin href="/assets/`+part+"-") {
				t.Errorf("%s doesn't name %s", at, part)
			}
		}
	}
	// These are the only addresses: codes, and all under /b/.
	for _, at := range []string{unknown, card + "9", "/b/not-a-code", "/b/" + b.Board.ID, "/b/" + v.Cards[0].ID, "/c/" + v.Cards[0].Code, "/c/" + v.Cards[0].ID} {
		if status, _, body := owner.send("GET", at, nil); status != 404 || strings.Contains(string(body), "Hidden") {
			t.Errorf("%s: %d", at, status)
		}
	}

	stranger := in.from(outside)
	for _, f := range []string{"/icon.svg", "/favicon.png", "/icon-192.png", "/icon-512.png", "/icon-maskable-512.png", "/apple-touch-icon.png", "/manifest.json"} {
		status, h, _ := stranger.send("GET", f, nil)
		if status != 200 {
			t.Errorf("%s: %d", f, status)
		}
		// Only what an install depends on is asked for each time.
		if kept := h.Get("Cache-Control") != ""; kept == (f == "/manifest.json") {
			t.Errorf("%s: kept by the browser: %v", f, kept)
		}
	}
	// Pictures are sent compressed, and a browser only draws what says it is one.
	stranger.head = map[string]string{"Accept-Encoding": "br"}
	files, _ := filepath.Glob("../web/dist/assets/*.svg")
	for _, f := range files {
		if _, h, _ := stranger.send("GET", "/assets/"+filepath.Base(f), nil); h.Get("Content-Type") != "image/svg+xml" {
			t.Errorf("%s is sent as %q", f, h.Get("Content-Type"))
		}
	}
	stranger.head = nil
	_, _, plain := stranger.send("GET", unknown, nil)
	if !regexp.MustCompile(`<meta property="og:image" content="https?://[^/"]+/icon-maskable-512\.png">`).Match(plain) {
		t.Error("no picture for sharing")
	}
	for _, at := range []string{board, card} {
		status, _, body := stranger.send("GET", at, nil)
		if status != 200 || string(body) != string(plain) || strings.Contains(string(body), "Secret") {
			t.Errorf("a stranger can tell something about %s: %d", at, status)
		}
	}
}

// Only an install with a name of its own on https tells browsers to stay there.
func TestStrictTransport(t *testing.T) {
	for address, want := range map[string]bool{"https://boards.example.com": true, "https://nas.example.com:8443": false, "http://nas.example.com": false} {
		in := start(t, func(c *config.Config) { c.URL = address })
		c := in.from(outside)
		_, c.host, _ = strings.Cut(address, "://")
		_, h, _ := c.send("GET", "/", nil)
		if got := h.Get("Strict-Transport-Security") != ""; got != want {
			t.Errorf("%s: got %v", address, got)
		}
		if _, h, _ = in.from(outside).send("GET", "/", nil); h.Get("Strict-Transport-Security") != "" {
			t.Errorf("%s: also at another address", address)
		}
	}
}
