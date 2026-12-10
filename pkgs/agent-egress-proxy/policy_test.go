package main

import (
	"context"
	"net/netip"
	"testing"
)

type lookupFunc func(context.Context, string, string) ([]netip.Addr, error)

func (f lookupFunc) LookupNetIP(ctx context.Context, network, name string) ([]netip.Addr, error) {
	return f(ctx, network, name)
}

func TestDestination(t *testing.T) {
	for _, tc := range []struct {
		authority string
		ips       []string
		want      string
	}{
		{"GITHUB.COM:443", []string{"140.82.114.4"}, "140.82.114.4:443"},
		{"github.com:443", []string{"140.82.114.4", "10.0.0.1"}, ""},
		{"github.com:443", []string{"127.0.0.1"}, ""},
		{"github.com:443", []string{"169.254.169.254"}, ""},
		{"github.com:443", []string{"100.64.0.1"}, ""},
		{"github.com:443", []string{"::ffff:140.82.114.4"}, ""},
		{"github.com:443", []string{}, ""},
		{"140.82.114.4:443", nil, ""},
		{"[::1]:443", nil, ""},
		{"github.com:80", nil, ""},
		{"github.com.example.com:443", nil, ""},
	} {
		t.Run(tc.authority, func(t *testing.T) {
			dns := lookupFunc(func(_ context.Context, network, name string) ([]netip.Addr, error) {
				if tc.ips == nil || network != "ip4" || name != "github.com." {
					t.Fatalf("unexpected lookup %s %s", network, name)
				}
				var ips []netip.Addr
				for _, s := range tc.ips {
					ips = append(ips, netip.MustParseAddr(s))
				}
				return ips, nil
			})
			got, err := destination(context.Background(), tc.authority, map[string]bool{"github.com": true, "140.82.114.4": true}, dns)
			if got != tc.want || (err == nil) != (tc.want != "") {
				t.Fatalf("got %q, %v; want %q", got, err, tc.want)
			}
		})
	}
}
