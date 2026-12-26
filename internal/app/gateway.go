package app

import (
	"encoding/hex"
	"net/netip"
	"os"
	"slices"
	"strings"
)

// gateways finds the default gateways on Linux, for IPv4 and IPv6. In a
// container, connections that seem to come from one may come from anywhere.
func gateways() []netip.Addr {
	// A file is missing when the system doesn't have that kind of network.
	v4, _ := os.ReadFile("/proc/net/route")
	v6, _ := os.ReadFile("/proc/net/ipv6_route")
	return slices.Concat(gateways4(string(v4)), gateways6(string(v6)))
}

// gateways4 reads lines with an interface, a destination, and a gateway. The
// bytes of an address are in reverse order.
func gateways4(routes string) (all []netip.Addr) {
	for line := range strings.Lines(routes) {
		f := strings.Fields(line)
		if len(f) < 3 || f[1] != "00000000" {
			continue
		}
		if ip, err := hex.DecodeString(f[2]); err == nil && len(ip) == 4 {
			slices.Reverse(ip)
			all = append(all, netip.AddrFrom4([4]byte(ip)))
		}
	}
	return known(all)
}

// gateways6 reads lines with a destination and the length of its prefix, a source
// and the length of its prefix, and a gateway.
func gateways6(routes string) (all []netip.Addr) {
	for line := range strings.Lines(routes) {
		f := strings.Fields(line)
		if len(f) < 5 || strings.Trim(f[0], "0") != "" || f[1] != "00" {
			continue
		}
		if ip, err := hex.DecodeString(f[4]); err == nil && len(ip) == 16 {
			all = append(all, netip.AddrFrom16([16]byte(ip)))
		}
	}
	return known(all)
}

// known leaves out routes without a gateway, which have only zeros there.
func known(all []netip.Addr) []netip.Addr {
	return slices.DeleteFunc(all, netip.Addr.IsUnspecified)
}
