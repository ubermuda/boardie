package titles

import (
	"context"
	"fmt"
	"io"
	"net"
	"net/http"
	"net/http/httptest"
	"net/netip"
	"net/url"
	"strings"
	"testing"
	"time"
)

func none() []netip.Prefix { return nil }

func TestOpen(t *testing.T) {
	mine := prefixes("8.8.4.4/24", "2a02:1234:5:6::10/64")
	for _, x := range []struct {
		address     string
		public, all bool
	}{
		{"93.184.215.14", true, true}, {"2606:4700::1111", true, true}, {"::ffff:93.184.215.14", true, true},
		{"10.0.0.1", false, true}, {"172.20.0.2", false, true}, {"192.168.1.1", false, true}, {"100.101.1.2", false, true}, {"fd12::1", false, true}, {"::ffff:192.168.1.1", false, true},
		{"127.0.0.1", false, false}, {"127.1.2.3", false, false}, {"::1", false, false}, {"::ffff:127.0.0.1", false, false}, {"0.0.0.0", false, false}, {"::", false, false},
		{"169.254.169.254", false, false}, {"100.100.100.200", false, false}, {"fd00:ec2::254", false, false}, {"fe80::1", false, false}, {"fe80::1%eth0", false, false},
		{"224.0.0.1", false, false}, {"255.255.255.255", false, false}, {"ff02::1", false, false}, {"198.18.0.1", false, false}, {"192.0.2.1", false, false},
		{"64:ff9b::a00:1", false, false}, {"2002:a00:1::", false, false}, {"2001::1", false, false}, {"::a00:1", false, false}, {"fec0::1", false, false},
		{"8.8.4.4", false, false}, {"::ffff:8.8.4.4", false, false}, {"2a02:1234:5:6::10", false, false}, {"168.63.129.16", false, false},
		// Next to this server, and further away.
		{"2a02:1234:5:6::1", false, true}, {"8.8.4.1", false, true}, {"2a02:1234:5:7::1", true, true}, {"8.8.8.8", true, true},
	} {
		for private, want := range map[bool]bool{false: x.public, true: x.all} {
			g := gate{private: private, ours: func() []netip.Prefix { return mine }}
			if got := g.open(netip.MustParseAddr(x.address)); got != want {
				t.Errorf("%s, private %v: %v", x.address, private, got)
			}
		}
	}
	if len(ours()) == 0 {
		t.Error("this computer has no address")
	}
}

func TestPage(t *testing.T) {
	for address, want := range map[string]bool{
		"https://example.com/a?b": true, "http://example.com:80": true, "https://example.com:443/": true,
		"https://example.com:8443/": false, "http://example.com:22/": false, "ftp://example.com/": false, "https://a:b@example.com/": false,
		"https://boardie.example.org/b/HOME": false, "https://BOARDIE.example.org./": false,
		"https://boardie。example。org/": false, "https://ｂｏａｒｄｉｅ.example.org。/": false, "https://boar%C2%ADdie.example.org/": false,
		"https://grüße.example.org/": true, "https://a_b.example.org/": true,
	} {
		u, err := url.Parse(address)
		if err != nil {
			t.Fatal(err)
		}
		if got := (gate{own: "boardie.example.org"}).page(u) == nil; got != want {
			t.Errorf("%s: %v", address, got)
		}
	}
	u, _ := url.Parse("http://nas:5000/")
	if (gate{private: true}).page(u) != nil || (gate{off: true, private: true}).page(u) == nil {
		t.Error("the setting isn't followed")
	}
}

// web answers for every name on the internet. names says which address each of them has.
func web(t *testing.T, names map[string]string, pages http.HandlerFunc) *Service {
	srv := httptest.NewServer(pages)
	t.Cleanup(srv.Close)
	g := gate{ours: none, own: "boardie.example.org"}
	s := with(g)
	s.http.Transport.(*http.Transport).DialContext = func(ctx context.Context, network, address string) (net.Conn, error) {
		host, port, _ := net.SplitHostPort(address)
		if is, ok := names[host]; ok {
			host = is
		} else if _, err := netip.ParseAddr(host); err != nil {
			host = "93.184.215.14"
		}
		if err := g.control(network, net.JoinHostPort(host, port), nil); err != nil {
			return nil, err
		}
		return (&net.Dialer{}).DialContext(ctx, network, srv.Listener.Addr().String())
	}
	return s
}

func TestTitle(t *testing.T) {
	var secret, referer string
	s := web(t, map[string]string{"inside.example.com": "10.0.0.5", "own.example.com": "127.0.0.1"}, func(w http.ResponseWriter, r *http.Request) {
		if strings.HasPrefix(r.Host, "inside.") || strings.HasPrefix(r.Host, "own.") || strings.HasPrefix(r.Host, "169.") || strings.HasPrefix(r.Host, "boardie.") {
			secret = r.Host
		}
		if c := r.Header.Get("Cookie"); c != "" {
			t.Errorf("sent the cookie %s", c)
		}
		page := func(title string) {
			w.Header().Set("Content-Type", "text/html; charset=utf-8")
			fmt.Fprintf(w, "<!doctype html><html><head><script>'<title>no</title>'</script><title>%s</title></head><body><svg><title>Icon</title></svg>", title)
		}
		to, _ := url.QueryUnescape(r.URL.RawQuery)
		switch r.URL.Path {
		case "/to":
			http.SetCookie(w, &http.Cookie{Name: "a", Value: "b"})
			http.Redirect(w, r, to, http.StatusFound)
		case "/loop":
			http.Redirect(w, r, "/loop", http.StatusFound)
		case "/end":
			referer = r.Header.Get("Referer")
			page("The end")
		case "/missing":
			w.WriteHeader(http.StatusNotFound)
			page("Not found")
		case "/broken":
			w.WriteHeader(http.StatusBadGateway)
			page("Broken")
		case "/text":
			w.Header().Set("Content-Type", "text/plain")
			io.WriteString(w, "<title>Text</title>")
		case "/latin":
			w.Header().Set("Content-Type", "text/html; charset=iso-8859-1")
			w.Write([]byte("<title>Gr\xfc\xdfe</title>"))
		case "/untitled":
			w.Header().Set("Content-Type", "text/html")
			io.WriteString(w, "<body><svg><title>Icon</title></svg>")
		case "/empty":
			page("")
		case "/late":
			w.Header().Set("Content-Type", "text/html")
			io.WriteString(w, "<head><script>"+strings.Repeat("x", 700<<10)+"</script><title>Late</title>")
		case "/long":
			w.Header().Set("Content-Type", "text/html")
			io.WriteString(w, "<head><script>"+strings.Repeat("x", 2<<20)+"</script><title>Too late</title>")
		case "/a/b/pull/1":
			page("Swipes pass by lists by sam · Pull Request #1 · a/b · GitHub")
		default:
			page("  Say &amp; do\n  &lt;b&gt; ")
		}
	})
	for address, want := range map[string]string{
		"https://example.org":           "", // the test has no certificate
		"http://example.com/":           "Say & do <b>",
		"http://example.com/missing":    "",
		"http://example.com/broken":     "",
		"http://example.com/text":       "",
		"http://example.com/latin":      "Grüße",
		"http://example.com/untitled":   "",
		"http://example.com/empty":      "",
		"http://example.com/late":       "Late",
		"http://example.com/long":       "",
		"http://github.com/a/b/pull/1":  "Swipes pass by lists",
		"http://example.com/a/b/pull/1": "Swipes pass by lists by sam · Pull Request #1 · a/b · GitHub",
		"http://example.com/to?" + url.QueryEscape("http://example.org/end"):      "The end",
		"http://example.com/to?" + url.QueryEscape("/to?/to?/end"):                "The end",
		"http://example.com/to?" + url.QueryEscape("/loop"):                       "",
		"http://example.com/to?" + url.QueryEscape("http://inside.example.com/"):  "",
		"http://example.com/to?" + url.QueryEscape("http://169.254.169.254/"):     "",
		"http://example.com/to?" + url.QueryEscape("http://boardie.example.org/"): "",
		"http://example.com/to?" + url.QueryEscape("http://example.com:8080/"):    "",
		"http://example.com/to?" + url.QueryEscape("file:///etc/passwd"):          "",
		"http://inside.example.com/":                                              "",
		"http://own.example.com/":                                                 "",
		"http://boardie.example.org/":                                             "",
		"codex://threads/1":                                                       "",
		"%":                                                                       "",
	} {
		if got := s.Title(t.Context(), address); got != want {
			t.Errorf("%s: %q, want %q", address, got, want)
		}
	}
	if secret != "" {
		t.Errorf("asked %s", secret)
	}
	if referer != "" {
		t.Errorf("told where it came from: %s", referer)
	}
}

// The real way to connect goes through the same check.
func TestOwnComputer(t *testing.T) {
	asked := false
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, _ *http.Request) { asked = true }))
	defer srv.Close()
	_, port, _ := net.SplitHostPort(srv.Listener.Addr().String())
	for _, which := range []string{Off, Public, All} {
		for _, host := range []string{"127.0.0.1", "localhost", "[::1]", "0.0.0.0", "2130706433"} {
			if got := New(which, "example.com").Title(t.Context(), "http://"+host+":"+port); got != "" || asked {
				t.Fatalf("%s got to %s", which, host)
			}
		}
	}
	t.Setenv("HTTP_PROXY", srv.URL)
	if New(Public, "example.com").Title(t.Context(), "http://192.0.2.1/"); asked {
		t.Fatal("it went through a proxy")
	}
}

func TestSlowPage(t *testing.T) {
	s := web(t, nil, func(w http.ResponseWriter, r *http.Request) {
		w.Header().Set("Content-Type", "text/html")
		for r.Context().Err() == nil {
			io.WriteString(w, "<meta>")
			http.NewResponseController(w).Flush()
			time.Sleep(20 * time.Millisecond)
		}
	})
	s.http.Timeout = 200 * time.Millisecond
	start := time.Now()
	if got := s.Title(t.Context(), "http://example.com/"); got != "" || time.Since(start) > 2*time.Second {
		t.Fatalf("%q after %v", got, time.Since(start))
	}
}
