package api

import (
	"crypto/hmac"
	"crypto/rand"
	"crypto/sha256"
	"encoding/base64"
	"log/slog"
	"net/http"
	"net/netip"
	"strings"
	"sync"
	"time"
)

// A browser that has signed in keeps a cookie that says so, also after signing out. It gives
// no access. Its requests and attempts are counted on their own instead of by address, so
// that others at the same address can't use up its share.

const knownTime = 400 * 24 * time.Hour // the longest that browsers keep a cookie

func (s *Server) knownCookie() string { return s.sessions.Cookie.Name + "-known" }

func (s *Server) sign(id string) string {
	m := hmac.New(sha256.New, s.BrowserSecret)
	m.Write([]byte(id))
	return base64.RawURLEncoding.EncodeToString(m.Sum(nil))
}

// knownBrowser returns the ID of a browser that signed in before.
func (s *Server) knownBrowser(r *http.Request) (id string, ok bool) {
	c, err := r.Cookie(s.knownCookie())
	if err != nil {
		return "", false
	}
	id, signature, _ := strings.Cut(c.Value, ".")
	return id, hmac.Equal([]byte(signature), []byte(s.sign(id)))
}

// browserName says which browser it is in words. Others may claim to be any, so it is only a hint.
func browserName(agent string) string {
	first := func(names ...string) string {
		for i := 0; i < len(names); i += 2 {
			if strings.Contains(agent, names[i]) {
				return names[i+1]
			}
		}
		return ""
	}
	// Most name the others too, so the order matters.
	name := first("Edg", "Edge", "OPR/", "Opera", "SamsungBrowser", "Samsung Internet", "Firefox", "Firefox", "FxiOS", "Firefox", "CriOS", "Chrome", "Chrome", "Chrome", "Safari", "Safari")
	on := first("iPhone", "iPhone", "iPad", "iPad", "Android", "Android", "CrOS", "ChromeOS", "Windows", "Windows", "Macintosh", "Mac", "Linux", "Linux")
	if name == "" {
		name = "A browser"
	}
	if on == "" {
		return name
	}
	return name + " on " + on
}

// remember gives a browser that is signed in its cookie, once.
func (s *Server) remember(w http.ResponseWriter, r *http.Request) {
	if _, ok := s.knownBrowser(r); ok {
		return
	}
	id := rand.Text()
	http.SetCookie(w, &http.Cookie{
		Name: s.knownCookie(), Value: id + "." + s.sign(id), Path: "/", MaxAge: int(knownTime.Seconds()),
		HttpOnly: true, Secure: s.sessions.Cookie.Secure, SameSite: http.SameSiteLaxMode,
	})
}

// proxies logs each unknown proxy once. Anyone can seem to be one, so it stops after a few.
type proxies struct {
	mu   sync.Mutex
	seen map[netip.Addr]bool
}

func (p *proxies) warn(a netip.Addr) {
	p.mu.Lock()
	defer p.mu.Unlock()
	if p.seen[a] || len(p.seen) >= 10 {
		return
	}
	if p.seen == nil {
		p.seen = map[netip.Addr]bool{}
	}
	p.seen[a] = true
	slog.Warn("a visit came through a reverse proxy that Boardie doesn’t know, so everyone behind it counts as one visitor. If the proxy is yours, list its address in BOARDIE_TRUSTED_PROXIES, and let it add the visitor’s address to X-Forwarded-For", "address", a)
}
