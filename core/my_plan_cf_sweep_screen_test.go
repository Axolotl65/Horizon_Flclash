package core

import (
	"context"
	"fmt"
	"net"
	"net/netip"
	"slices"
	"testing"
	"time"

	"github.com/metacubex/http"
	"github.com/metacubex/http/httptest"
	"github.com/metacubex/quic-go/http3"
	"github.com/metacubex/tls"
)

func TestCfSweepTraceProtocols(t *testing.T) {
	const host = "edge.example.org"
	handler := http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if r.Host == "timeout.example.org" {
			<-r.Context().Done()
			return
		}
		if r.Host != host || r.URL.Path != "/cdn-cgi/trace" || r.Method != "GET" {
			w.WriteHeader(http.StatusForbidden)
			return
		}
		fmt.Fprintf(w, "colo=NRT\nhttp=http/%d.0\n", r.ProtoMajor)
	})
	server := httptest.NewUnstartedServer(handler)
	server.EnableHTTP2 = true
	server.StartTLS()
	defer server.Close()
	ctx, cancel := context.WithTimeout(t.Context(), 5*time.Second)
	defer cancel()
	url := server.URL + "/cdn-cgi/trace"
	if got := cfTraceGetOnce(ctx, server.Client(), url, host, "h2"); !got.ok || got.actualProtocol != "h2" || got.colo != "NRT" {
		t.Fatalf("H2: %+v", got)
	}
	if got := cfTraceGetOnce(ctx, server.Client(), url, host, "h3"); got.ok || got.failure != "protocol" || got.actualProtocol != "h2" {
		t.Fatalf("downgrade: %+v", got)
	}

	pc, err := net.ListenPacket("udp4", "127.0.0.1:0")
	if err != nil {
		t.Fatal(err)
	}
	defer pc.Close()
	h3 := http3.Server{TLSConfig: &tls.Config{Certificates: server.TLS.Certificates}, Handler: handler}
	defer h3.Close()
	go h3.Serve(pc)
	port := pc.LocalAddr().(*net.UDPAddr).Port
	tc := server.Client().Transport.(*http.Transport).TLSClientConfig.Clone()
	tc.ServerName = "127.0.0.1"
	trace := func(ctx context.Context, host string) cfTraceSample {
		return cfSweepTrace(ctx, &cfSweepDialer{}, "127.0.0.1", "h3", host, port, tc)
	}
	if got := trace(ctx, host); !got.ok || got.actualProtocol != "h3" || got.colo != "NRT" {
		t.Fatalf("H3: %+v", got)
	}
	if got := trace(ctx, "blocked.example.org"); got.ok || got.failure != "http-403" {
		t.Fatalf("HTTP failure: %+v", got)
	}
	short, stop := context.WithTimeout(ctx, 200*time.Millisecond)
	defer stop()
	if got := trace(short, "timeout.example.org"); got.ok || got.failure != "timeout" {
		t.Fatalf("timeout: %+v", got)
	}
}

func TestCfSweepScreenLimitsAndFamilies(t *testing.T) {
	for _, subnet := range cfManualSampleExclusions {
		if !cfSweepAllowedIP(subnet.Addr().Next(), nil) {
			t.Fatal("explicit CF address incorrectly excluded by sampler")
		}
	}
	const host = "192.0.2.15"
	if all := sampleCfSubnets(false, []string{host + "/32"}, 0, nil); !slices.ContainsFunc(all, func(c cfSweepCandidate) bool { return c.IP == host }) {
		t.Fatal("single address prefix changed")
	}

	result, err := handleCfSweep(cfSweepParams{CandidateIPs: []string{}, PreferredCnames: []string{"edge.example.org"}})
	if err != nil || result.Requests != 0 || result.UsedCidrSweep || len(result.MissingRegions) != 5 {
		t.Fatalf("empty list: %+v %v", result, err)
	}
	v4 := netip.MustParsePrefix(cfOfficialIPv4CIDRs[0]).Addr().Next()
	v6 := netip.MustParsePrefix(cfOfficialIPv6CIDRs[0]).Addr().Next()
	sources := []string{v4.String(), v6.String(), v4.String()}
	found := cfSweepLookupCnames(t.Context(), &cfSweepDialer{path: &cfNetworkPath{}}, sources, false, true, nil)
	if len(found) != 2 || found[0].IP != v4.String() || found[1].IP != v6.String() {
		t.Fatalf("ordered source rotation: %+v", found)
	}
	p := cfSweepParams{
		CandidateIPs: []string{v4.String(), v4.String(), v4.Next().String(), "198.18.0.12", "10.0.0.3", "2001:db8::1", v6.String()},
		CustomCidrs:  []string{"198.18.0.0/15", "10.0.0.0/8", "2001:db8::/32"},
		DualStack:    true, Metered: true,
	}
	if got := cfScreenAddresses(p); !slices.Equal(got, []string{v4.String(), v6.String(), v4.Next().String()}) {
		t.Fatalf("families: %v", got)
	}
	p.DualStack = false
	p.ExcludeIPs = []string{v4.String()}
	if got := cfScreenAddresses(p); !slices.Equal(got, []string{v4.Next().String()}) {
		t.Fatalf("single family: %v", got)
	}
	disabled := false
	p.EnableH3Probe = &disabled
	if got, err := cfScreenProtocols(p); err != nil || !slices.Equal(got, []string{"h2"}) {
		t.Fatalf("h3 disabled: %v %v", got, err)
	}
	p.EnableH3Probe = nil
	p.Protocols = []string{"h3"}
	if got, err := cfScreenProtocols(p); err != nil || !slices.Equal(got, []string{"h3"}) {
		t.Fatalf("h3 only: %v %v", got, err)
	}
	budget := cfScreenLimits(p)
	if budget.requests != 48 || budget.addresses != 12 || budget.bytes != 48*cfTraceLimit || budget.timeoutMs != 12000 {
		t.Fatalf("metered: %+v", budget)
	}
	probe := func(ctx context.Context, ip, protocol string) cfTraceSample {
		if protocol == "h2" {
			return cfTraceSample{failure: "body", bytes: 12}
		}
		return cfTraceSample{ok: true, actualProtocol: "h3", colo: "NRT", ttfbMs: 22, bytes: 128}
	}
	for _, limit := range []string{"normal", "bytes", "requests", "time"} {
		b := budget
		ctx, cancel := context.WithCancel(t.Context())
		switch limit {
		case "bytes":
			b.bytes = cfTraceLimit + 12
		case "requests":
			b.requests = 2
		case "time":
			cancel()
		}
		result := cfSweepResult{RegionCounts: map[string]int{}, Observations: []cfSweepEntry{{IP: v4.String(), Protocol: "h2"}, {IP: v4.String(), Protocol: "h3"}}}
		cfScreenMeasure(ctx, &result, b, 6, probe)
		cancel()
		cfScreenShortlist(&result, "JP")
		if limit == "normal" {
			if result.BudgetExhausted || result.Requests != 3 || result.DownloadBytes != 268 || len(result.Results) != 1 || result.Results[0].Protocol != "h3" || result.Observations[0].Failure != "body" {
				t.Fatalf("independent results: %+v", result)
			}
		} else if !result.BudgetExhausted || len(result.Results) != 0 || result.Requests > b.requests || result.DownloadBytes > b.bytes || limit == "time" && result.Requests != 0 {
			t.Fatalf("%s budget: %+v", limit, result)
		}
	}
}

func TestCfSweepScreenCoverage(t *testing.T) {
	var observations []cfSweepEntry
	add := func(ip, protocol, colo string, ms int64) {
		observations = append(observations, cfSweepEntry{IP: ip, Protocol: protocol, Colo: colo, Region: cfSweepRegionForColo(colo), TTFBMs: ms, SuccessCount: 2})
	}
	add("192.0.2.1", "h2", "HKG", 10)
	add("192.0.2.1", "h3", "NRT", 20)
	add("192.0.2.2", "h2", "HKG", 25)
	add("192.0.2.3", "h2", "LAX", 32)
	add("192.0.2.4", "h2", "FRA", 3)
	add("192.0.2.5", "h2", "TPE", 44)
	add("192.0.2.6", "h2", "ZZZ", 1)
	add("192.0.2.7", "h2", "SJC", 11)
	add("2001:db8::1", "h3", "HKG", 44)
	result := cfSweepResult{RegionCounts: map[string]int{}, Observations: observations}
	cfScreenShortlist(&result, "JP")
	if len(result.Results) != 5 || !slices.Equal(result.MissingRegions, []string{"SG"}) || result.RegionCounts["HK"] != 2 || result.RegionCounts["JP"] != 1 || result.Results[4].IP != "2001:db8::1" {
		t.Fatalf("fill: %+v", result.Results)
	}
	add("192.0.2.8", "h3", "SIN", 90)
	result = cfSweepResult{RegionCounts: map[string]int{}, Observations: observations}
	cfScreenShortlist(&result, "")
	if len(result.Results) != 5 || len(result.MissingRegions) > 0 || result.RegionCounts["OTHER"] != 1 || !slices.ContainsFunc(result.Results, func(e cfSweepEntry) bool { return e.Colo == "TPE" }) || cfSweepRegionForColo("ZZZ") != "UNKNOWN" {
		t.Fatalf("five regions: %+v", result.Results)
	}
}
