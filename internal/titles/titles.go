// Package titles asks the page behind a link what it is called. Whoever can change a card
// chooses the address, so the server never goes where only it can get. See PDR-027.
package titles

import (
	"context"
	"errors"
	"io"
	"mime"
	"net"
	"net/http"
	"net/netip"
	"net/url"
	"regexp"
	"slices"
	"strings"
	"syscall"
	"time"
	"unicode"

	"golang.org/x/net/html"
	"golang.org/x/net/html/atom"
	"golang.org/x/net/html/charset"
	"golang.org/x/net/idna"
)

// Which pages the server asks.
const (
	Off    = "off"
	Public = "public"
	All    = "all" // also those on a private network
)

const (
	patience  = 5 * time.Second // for everything together
	largest   = 1 << 20         // bytes of a page to read, because a title can come late
	redirects = 5
)

type Service struct {
	http *http.Client
	gate gate
}

// New takes which pages to ask, and the host name of this server.
func New(which, own string) *Service {
	name, err := plain(own)
	if err != nil {
		name = own // no address leads to it
	}
	return with(gate{off: which == Off, private: which == All, own: name, ours: ours})
}

func with(g gate) *Service {
	d := &net.Dialer{Timeout: patience, Control: g.control}
	return &Service{gate: g, http: &http.Client{
		Timeout: patience,
		// No proxy from the environment: it would connect to places that weren't checked.
		Transport: &http.Transport{DialContext: d.DialContext, DisableKeepAlives: true, ForceAttemptHTTP2: true, MaxResponseHeaderBytes: 64 << 10},
		CheckRedirect: func(req *http.Request, via []*http.Request) error {
			req.Header.Del("Referer") // the address can be a secret
			if len(via) > redirects {
				return errors.New("redirected too often")
			}
			return g.page(req.URL)
		},
	}}
}

// Title returns what a page says it is called, or nothing. It never says why, because that
// would tell what the server can reach.
func (s *Service) Title(ctx context.Context, address string) string {
	u, err := url.Parse(address)
	if err != nil || s.gate.page(u) != nil {
		return ""
	}
	req, err := http.NewRequestWithContext(ctx, http.MethodGet, address, nil)
	if err != nil {
		return ""
	}
	req.Header.Set("User-Agent", "Mozilla/5.0 (compatible; boardie)")
	req.Header.Set("Accept", "text/html, application/xhtml+xml")
	res, err := s.http.Do(req)
	if err != nil {
		return ""
	}
	defer res.Body.Close()
	kind := res.Header.Get("Content-Type")
	if t, _, _ := mime.ParseMediaType(kind); res.StatusCode >= 400 || t != "text/html" && t != "application/xhtml+xml" {
		return ""
	}
	page, err := charset.NewReader(io.LimitReader(res.Body, largest), kind)
	if err != nil {
		return ""
	}
	return short(res.Request.URL, find(page))
}

// find returns the text of the first title before the page itself starts.
func find(page io.Reader) string {
	z := html.NewTokenizer(page)
	z.SetMaxBuf(largest)
	for {
		switch z.Next() {
		case html.ErrorToken:
			return ""
		case html.StartTagToken:
			name, _ := z.TagName()
			switch atom.Lookup(name) {
			case atom.Title:
				if z.Next() != html.TextToken {
					return ""
				}
				return strings.Join(strings.Fields(string(z.Text())), " ")
			case atom.Body:
				return ""
			}
		}
	}
}

// onGitHub is all that GitHub puts around the title of a pull request or issue.
var onGitHub = regexp.MustCompile(`^(.+?)(?: by \S+)? · (?:Pull Request|Issue) #\d+ · [\w.-]+/[\w.-]+(?: · GitHub)?$`)

func short(u *url.URL, title string) string {
	if m := onGitHub.FindStringSubmatch(title); m != nil && u.Hostname() == "github.com" {
		return m[1]
	}
	return title
}

// gate says where a request may go.
type gate struct {
	off, private bool
	own          string
	ours         func() []netip.Prefix // addresses of this server, each with the size of its network
}

var errClosed = errors.New("not a place to ask")

// page checks an address before it is looked up.
func (g gate) page(u *url.URL) error {
	if g.off || u.Scheme != "http" && u.Scheme != "https" || u.User != nil {
		return errClosed
	}
	// A request from the server itself can count as one from the local network, and see more
	// than others do.
	if host, err := plain(u.Hostname()); err != nil || host == g.own {
		return errClosed
	}
	if p := u.Port(); !g.private && p != "" && p != "80" && p != "443" {
		return errClosed
	}
	return nil
}

// plain is how a host name is looked up. "BOARDIE。example.org" leads to boardie.example.org too.
func plain(host string) (string, error) {
	if strings.ContainsFunc(host, func(r rune) bool { return r > unicode.MaxASCII }) {
		var err error
		if host, err = idna.Lookup.ToASCII(host); err != nil {
			return "", err
		}
	}
	return strings.TrimSuffix(strings.ToLower(host), "."), nil
}

// control checks the address that a name turned out to have, right before connecting to it.
// So a name that has another one a moment later doesn't get past.
func (g gate) control(_, address string, _ syscall.RawConn) error {
	at, err := netip.ParseAddrPort(address)
	if err != nil {
		return err
	}
	if !g.open(at.Addr()) {
		return errClosed
	}
	return nil
}

// near are networks that a setting opens: at home, in an office, or over a VPN such as Tailscale.
var near = prefixes("10.0.0.0/8", "172.16.0.0/12", "192.168.0.0/16", "100.64.0.0/10", "fc00::/7")

// closed are addresses that look public and aren't: they are for one network, for tests, or
// have another address in them.
var closed = prefixes("0.0.0.0/8", "10.0.0.0/8", "100.64.0.0/10", "127.0.0.0/8", "169.254.0.0/16", "172.16.0.0/12", "192.0.0.0/24", "192.0.2.0/24",
	"192.88.99.0/24", "192.168.0.0/16", "198.18.0.0/15", "198.51.100.0/24", "203.0.113.0/24", "224.0.0.0/3",
	"2001::/23", "2001:db8::/32", "2002::/16", "3fff::/20")

// public has every IPv6 address that is given out. The rest is for something else.
var public = netip.MustParsePrefix("2000::/3")

// platform are addresses that clouds answer on with the secrets of a server, inside the networks that a setting opens or on one that
// looks public.
var platform = prefixes("100.100.100.200/32", "168.63.129.16/32", "fd00:ec2::/32", "fd20:ce::/32")

func prefixes(all ...string) (out []netip.Prefix) {
	for _, s := range all {
		out = append(out, netip.MustParsePrefix(s))
	}
	return out
}

func in(all []netip.Prefix, a netip.Addr) bool {
	return slices.ContainsFunc(all, func(p netip.Prefix) bool { return p.Contains(a) })
}

func (g gate) open(a netip.Addr) bool {
	a = a.Unmap().WithZone("")
	if in(platform, a) {
		return false
	}
	for _, p := range g.ours() {
		// With IPv6, everything at home has an address that looks public.
		if p.Addr() == a || !g.private && p.Contains(a) {
			return false
		}
	}
	if in(near, a) {
		return g.private
	}
	return !in(closed, a) && (a.Is4() || public.Contains(a))
}

func ours() (out []netip.Prefix) {
	all, _ := net.InterfaceAddrs()
	for _, x := range all {
		if p, err := netip.ParsePrefix(x.String()); err == nil {
			out = append(out, p)
		}
	}
	return out
}
