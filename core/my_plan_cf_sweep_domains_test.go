package core

import (
	"fmt"
	"net/netip"
	"slices"
	"testing"
	"time"
)

func TestCfManagedDomainPool(t *testing.T) {
	now := time.Date(2026, 1, 1, 0, 0, 0, 0, time.UTC)
	const expiry = "2027-01-01T00:00:00Z"
	const later = "2028-01-01T00:00:00Z"
	set := cfCandidateSet{Domains: []cfCandidateDomain{
		{"edge.example.", expiry}, {"other.example", later},
		{"expired.example", "2000-01-01T00:00:00Z"}, {"https://example.org/", later}, {"192.0.2.30", later},
	}}
	for i := 1; i <= 72; i++ {
		set.Addresses = append(set.Addresses, cfCandidateIP{fmt.Sprintf("192.0.2.%d", i), later})
	}
	v4 := netip.MustParsePrefix(cfOfficialIPv4CIDRs[0]).Addr().Next()
	v6 := netip.MustParsePrefix(cfOfficialIPv6CIDRs[0]).Addr().Next()
	set.expandDomains(now, func(names []string) [][]netip.Addr {
		if !slices.Equal(names, []string{"edge.example", "other.example"}) {
			t.Fatal(names)
		}
		return [][]netip.Addr{{netip.MustParseAddr("198.18.0.1"), netip.MustParseAddr("192.0.2.222"), v4, v4.Next(), v6}, {v4, v4.Next().Next()}}
	})
	if len(set.Addresses) != 76 || set.Addresses[1] != (cfCandidateIP{v4.String(), later}) || set.Addresses[3].IP != v6.String() || set.Addresses[5].IP != v4.Next().Next().String() {
		t.Fatal("source/family rotation or range filter failed")
	}
	until, _ := time.Parse(time.RFC3339, expiry)
	if set.allows(v6.String(), until) || !set.allows(v4.String(), until) {
		t.Fatal("incorrect source deadline")
	}
}

func TestCfDomainOnlyProfile(t *testing.T) {
	const profile = `x-horizon-cf-candidates:
  revision: "test"
  addresses: []
  domains:
    - {name: edge.example, expires_at: "2100-01-01T00:00:00Z"}
proxies:
  - name: demo
    type: vless
    network: xhttp
    server: up.example
    servername: up.example
    port: 443
    tls: true
    xhttp-opts: {host: up.example, mode: stream-one}
    x-horizon-cf: {version: 1, plan: demo, revision: 1, upload: true, download: true, split: false}
`
	ip := netip.MustParsePrefix(cfOfficialIPv4CIDRs[0]).Addr().Next()
	cfDomainCache.Lock()
	cfDomainCache.names = []string{"edge.example"}
	cfDomainCache.answers = [][]netip.Addr{{ip}}
	cfDomainCache.until = time.Now().Add(time.Minute)
	cfDomainCache.Unlock()
	t.Cleanup(resetCfDomainCache)
	path := writeBaseProfile(t, profile)
	read, err := handleReadConfig(PathParams{Path: path})
	if err != nil || read.Candidates == nil || !read.Candidates.allows(ip.String(), time.Now()) {
		t.Fatal("domain-only config.read", err)
	}
	overlay := fmt.Sprintf(`{"cf-proxy-server-overrides":[{"mode":"auto","plan":"demo","revision":1,"upload":"%s","download":"%s"}]}`, ip, ip)
	doc, err := mergeProfileBase(&SetupBase{Path: path, Overlay: overlay})
	if err != nil || mappingValue(mappingValue(doc.Content[0], "proxies").Content[0], "server").Value != ip.String() {
		t.Fatal("domain-only overlay", err)
	}
	handleNetworkChanged()
	if len(cfDomainCache.answers) != 0 {
		t.Fatal("network change kept DNS answers")
	}
}
