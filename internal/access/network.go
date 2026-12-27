package access

import (
	"net"
	"net/http"
	"net/netip"
	"net/url"
	"slices"
	"strings"
)

// Network tells where a request comes from. It decides which connections count
// as local, and when in doubt they don't.
type Network struct {
	Base    *url.URL       // the address people open
	Proxies []netip.Prefix // reverse proxies that are believed
	// Gateways are the container's, for IPv4 and IPv6. Docker can hide visitors
	// behind them.
	Gateways []netip.Addr
}

func peer(r *http.Request) netip.Addr {
	ap, err := netip.ParseAddrPort(r.RemoteAddr)
	if err != nil {
		return netip.Addr{}
	}
	return ap.Addr().Unmap().WithZone("")
}

func (n Network) trusted(a netip.Addr) bool {
	for _, p := range n.Proxies {
		if p.Contains(a) {
			return true
		}
	}
	return false
}

// Client returns the visitor's address. known is false when it could be that
// of something in between.
func (n Network) Client(r *http.Request) (addr netip.Addr, known bool) {
	p := peer(r)
	if !n.trusted(p) {
		return p, !forwarded(r)
	}
	// Each proxy adds the address it saw at the end, so the last one that is
	// not a proxy of ours is the visitor. Anything before it could be made up.
	hops := strings.Split(strings.Join(r.Header.Values("X-Forwarded-For"), ","), ",")
	for i := len(hops) - 1; i >= 0; i-- {
		a, err := netip.ParseAddr(strings.TrimSpace(hops[i]))
		if err != nil {
			return p, false
		}
		if a = a.Unmap().WithZone(""); !n.trusted(a) {
			return a, true
		}
	}
	return p, false
}

// UnknownProxy returns the address of a proxy that isn't listed, or that doesn't say who
// its visitors are. They all look the same then.
func (n Network) UnknownProxy(r *http.Request) (addr netip.Addr, unknown bool) {
	p := peer(r)
	if n.trusted(p) {
		_, known := n.Client(r)
		return p, !known
	}
	return p, forwarded(r) || n.Base.Scheme == "https" && r.TLS == nil
}

func forwarded(r *http.Request) bool {
	for _, h := range []string{"X-Forwarded-For", "X-Real-Ip", "Forwarded", "X-Forwarded-Host", "X-Forwarded-Proto", "Cf-Connecting-Ip", "Via"} {
		if r.Header.Get(h) != "" {
			return true
		}
	}
	return false
}

// Docker's own networks, whose first address stands for every visitor that it hides from the
// proxy. The proxy can be on another one than this container, so Gateways doesn't have it.
var dockers = []netip.Prefix{netip.MustParsePrefix("172.17.0.0/16"), netip.MustParsePrefix("172.18.0.0/15"), netip.MustParsePrefix("172.20.0.0/14"), netip.MustParsePrefix("172.24.0.0/13")}

// hides says whether an address from a proxy is one that Docker puts in place of others. Docker
// Desktop has 192.168.65.1.
func hides(a netip.Addr) bool {
	if a == netip.AddrFrom4([4]byte{192, 168, 65, 1}) {
		return true
	}
	return slices.ContainsFunc(dockers, func(p netip.Prefix) bool {
		b := a.AsSlice()
		return p.Contains(a) && b[2] == 0 && b[3] == 1
	})
}

// Reasons a connection doesn't count as local.
const (
	Outside       = "outside"
	UnlistedProxy = "proxy"
	HiddenAddress = "hidden"
	OtherAddress  = "address"
)

// Local says whether a request comes from the local network, and if not, why.
func (n Network) Local(r *http.Request) (local bool, reason string) {
	if _, unknown := n.UnknownProxy(r); unknown {
		return false, UnlistedProxy
	}
	a, _ := n.Client(r)
	if !a.IsPrivate() && !a.IsLoopback() && !a.IsLinkLocalUnicast() {
		return false, Outside
	}
	// A page elsewhere can point its own name at this server. The name in the
	// request gives that away.
	if !n.ownHost(r.Host) {
		return false, OtherAddress
	}
	// Last, because the owner can choose to count these as local. Nothing else
	// may be wrong with them then.
	if slices.Contains(n.Gateways, a) || len(n.Gateways) > 0 && n.trusted(peer(r)) && hides(a) {
		return false, HiddenAddress
	}
	return true, ""
}

func (n Network) ownHost(host string) bool {
	if strings.EqualFold(host, n.Base.Host) {
		return true
	}
	name := host
	if h, _, err := net.SplitHostPort(host); err == nil {
		name = h
	}
	if strings.EqualFold(name, n.Base.Hostname()) || strings.EqualFold(name, "localhost") {
		return true
	}
	_, err := netip.ParseAddr(strings.Trim(name, "[]"))
	return err == nil
}
