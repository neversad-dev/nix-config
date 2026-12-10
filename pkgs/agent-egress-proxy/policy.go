package main

import (
	"context"
	"errors"
	"net"
	"net/netip"
	"strings"
)

// Restrict v1 to public IPv4 HTTPS. IsGlobalUnicast alone also admits
// private and special-use addresses.
var excluded = []netip.Prefix{
	netip.MustParsePrefix("0.0.0.0/8"),
	netip.MustParsePrefix("100.64.0.0/10"),
	netip.MustParsePrefix("192.0.0.0/24"),
	netip.MustParsePrefix("192.0.2.0/24"),
	netip.MustParsePrefix("192.88.99.0/24"),
	netip.MustParsePrefix("198.18.0.0/15"),
	netip.MustParsePrefix("198.51.100.0/24"),
	netip.MustParsePrefix("203.0.113.0/24"),
	netip.MustParsePrefix("240.0.0.0/4"),
}

func publicIPv4(ip netip.Addr) bool {
	if !ip.Is4() || !ip.IsGlobalUnicast() || ip.IsPrivate() {
		return false
	}
	for _, prefix := range excluded {
		if prefix.Contains(ip) {
			return false
		}
	}
	return true
}

type resolver interface {
	LookupNetIP(context.Context, string, string) ([]netip.Addr, error)
}

// destination returns a numeric endpoint. Callers must dial that endpoint,
// never the original authority, to avoid a second DNS lookup after validation.
func destination(ctx context.Context, authority string, allowed map[string]bool, dns resolver) (string, error) {
	host, port, err := net.SplitHostPort(authority)
	if err != nil || port != "443" || strings.ContainsAny(authority, "[]") {
		return "", errors.New("expected DNS name and port 443")
	}
	host = strings.ToLower(host)
	if _, err := netip.ParseAddr(host); err == nil || !allowed[host] {
		return "", errors.New("destination not allowed")
	}
	// A trailing dot prevents resolver search-list expansion.
	ips, err := dns.LookupNetIP(ctx, "ip4", host+".")
	if err != nil || len(ips) == 0 {
		return "", errors.New("destination lookup failed")
	}
	for _, ip := range ips {
		if !publicIPv4(ip) {
			return "", errors.New("destination resolved to a non-public IPv4 address")
		}
	}
	return net.JoinHostPort(ips[0].String(), port), nil
}
