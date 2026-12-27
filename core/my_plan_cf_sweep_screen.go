package core

import (
	"context"
	"errors"
	"net"
	"net/netip"
	"net/url"
	"runtime"
	"slices"
	"sort"
	"strconv"
	"strings"
	"sync"
	"time"

	"github.com/metacubex/http"
	"github.com/metacubex/quic-go"
	"github.com/metacubex/quic-go/http3"
	"github.com/metacubex/tls"
)

// Each trace has its own transport. A failed TCP dial must never suppress QUIC.
func cfSweepTrace(ctx context.Context, d *cfSweepDialer, ip, protocol, host string, port int, tc *tls.Config) cfTraceSample {
	ctx, cancel := context.WithTimeout(ctx, 3200*time.Millisecond)
	defer cancel()
	portText := strconv.Itoa(port)
	probeURL := (&url.URL{Scheme: "https", Host: net.JoinHostPort(tc.ServerName, portText), Path: "/cdn-cgi/trace"}).String()
	client := &http.Client{CheckRedirect: func(*http.Request, []*http.Request) error { return http.ErrUseLastResponse }}
	if protocol == "h3" {
		addr := netip.MustParseAddr(ip)
		pc, err := d.listenPacket(ctx, addr, port)
		if err != nil {
			return cfTraceSample{failure: "bind"}
		}
		defer pc.Close()
		tr := &http3.Transport{
			TLSClientConfig: tc,
			Dial: func(c context.Context, _ string, conf *tls.Config, q *quic.Config) (*quic.Conn, error) {
				remote := net.UDPAddrFromAddrPort(netip.AddrPortFrom(addr, uint16(port)))
				return quic.Dial(c, pc, remote, conf, q)
			},
		}
		defer tr.Close()
		client.Transport = tr
	} else {
		tr := &http.Transport{
			ForceAttemptHTTP2: true,
			TLSClientConfig:   tc,
			DialContext: func(c context.Context, _, _ string) (net.Conn, error) {
				return d.dialTCP(c, net.JoinHostPort(ip, portText))
			},
		}
		defer tr.CloseIdleConnections()
		client.Transport = tr
	}
	return cfTraceGetOnce(ctx, client, probeURL, host, protocol)
}

var cfNonPublicPrefixes = []netip.Prefix{
	netip.MustParsePrefix("0.0.0.0/8"), netip.MustParsePrefix("100.64.0.0/10"),
	netip.MustParsePrefix("192.0.0.0/24"), netip.MustParsePrefix("192.0.2.0/24"),
	netip.MustParsePrefix("198.51.100.0/24"), netip.MustParsePrefix("203.0.113.0/24"),
	netip.MustParsePrefix("240.0.0.0/4"), netip.MustParsePrefix("2001:db8::/32"),
	netip.MustParsePrefix("2001:2::/48"), netip.MustParsePrefix("3fff::/20"),
}

func cfSweepAllowedIP(ip netip.Addr, customCidrs []string) bool {
	ip = ip.Unmap()
	if !cfPublicIP(ip) || ip.Zone() != "" || ip.Is6() && ip.As16()[0]>>5 != 1 {
		return false
	}
	for _, p := range cfNonPublicPrefixes {
		if p.Contains(ip) {
			return false
		}
	}
	official := cfOfficialIPv4CIDRs
	if ip.Is6() {
		official = cfOfficialIPv6CIDRs
	}
	for _, group := range [][]string{official, customCidrs} {
		for _, raw := range group {
			if prefix, err := netip.ParsePrefix(strings.TrimSpace(raw)); err == nil && prefix.Contains(ip) {
				return true
			}
		}
	}
	return false
}

func cfScreenAddresses(p cfSweepParams) []string {
	seen := map[netip.Addr]bool{}
	for _, raw := range p.ExcludeIPs {
		if ip, err := netip.ParseAddr(strings.TrimSpace(raw)); err == nil {
			seen[ip.Unmap()] = true
		}
	}
	var v4, v6 []string
	for _, raw := range p.CandidateIPs {
		ip, err := netip.ParseAddr(strings.TrimSpace(raw))
		if err != nil {
			continue
		}
		ip = ip.Unmap()
		if seen[ip] || (!p.DualStack && p.IPv6 != ip.Is6()) || !cfSweepAllowedIP(ip, p.CustomCidrs) {
			continue
		}
		seen[ip] = true
		if ip.Is6() {
			v6 = append(v6, ip.String())
		} else {
			v4 = append(v4, ip.String())
		}
	}
	// Preserve source order within each family and give both a turn before truncation.
	out := make([]string, 0, len(v4)+len(v6))
	for i := range max(len(v4), len(v6)) {
		if i < len(v4) {
			out = append(out, v4[i])
		}
		if i < len(v6) {
			out = append(out, v6[i])
		}
	}
	return out
}

func cfScreenProtocols(p cfSweepParams) ([]string, error) {
	protocols := p.Protocols
	if protocols == nil {
		protocols = []string{"h2", "h3"}
	}
	var out []string
	for _, raw := range protocols {
		protocol := strings.ToLower(strings.TrimSpace(raw))
		if protocol != "h2" && protocol != "h3" {
			return nil, errors.New("unsupported sweep protocol")
		}
		if protocol == "h3" && p.EnableH3Probe != nil && !*p.EnableH3Probe {
			continue
		}
		if !slices.Contains(out, protocol) {
			out = append(out, protocol)
		}
	}
	return out, nil
}

type cfScreenBudget struct {
	addresses, requests, bytes, timeoutMs int
}

func cfScreenLimits(p cfSweepParams) cfScreenBudget {
	addresses, timeout := 72, 35000
	if p.Metered {
		addresses, timeout = 12, 12000
	}
	capAt := func(value *int, limit int) int {
		if value == nil {
			return limit
		}
		return min(limit, max(0, *value))
	}
	return cfScreenBudget{addresses, capAt(p.MaxRequests, addresses*4), capAt(p.MaxTotalBytes, addresses*4*cfTraceLimit), capAt(p.TimeoutMs, timeout)}
}

func cfSweepScreen(p cfSweepParams) (cfSweepResult, error) {
	start := time.Now()
	result := cfSweepResult{Results: []cfSweepEntry{}, Observations: []cfSweepEntry{}, RegionCounts: map[string]int{}, MissingRegions: slices.Clone(cfScreenRegions)}
	protocols, err := cfScreenProtocols(p)
	if err != nil {
		return result, err
	}
	budget := cfScreenLimits(p)
	if len(protocols) == 0 || p.CandidateIPs != nil && len(p.CandidateIPs) == 0 {
		return result, nil
	}
	if budget.timeoutMs == 0 || budget.requests == 0 || budget.bytes < cfTraceLimit {
		result.BudgetExhausted = true
		return result, nil
	}
	sni, host := strings.TrimSpace(p.SNI), strings.TrimSpace(p.Host)
	if sni == "" || host == "" || p.Port < 1 || p.Port > 65535 {
		return result, errors.New("invalid sweep target")
	}
	ctx, cancel := context.WithTimeout(context.Background(), time.Duration(budget.timeoutMs)*time.Millisecond)
	defer cancel()
	d := newCfSweepDialer(ctx)
	if runtime.GOOS == "darwin" && d.path == nil {
		return result, errors.New("physical sweep path unavailable")
	}
	if p.CandidateIPs == nil {
		sources := append([]string{sni}, p.PreferredCnames...)
		sources = sources[:min(len(sources), budget.addresses)]
		for _, c := range cfSweepLookupCnames(ctx, d, sources, p.IPv6, p.DualStack, nil) {
			p.CandidateIPs = append(p.CandidateIPs, c.IP)
		}
	}
	ips := cfScreenAddresses(p)
	// Leave capacity for confirmation before extending the discovery set.
	size := min(len(ips), budget.addresses, max(1, budget.requests/(2*len(protocols))))
	for _, ip := range ips[:size] {
		for _, protocol := range protocols {
			result.Observations = append(result.Observations, cfSweepEntry{IP: ip, Protocol: protocol})
		}
	}
	concurrency := p.Concurrency
	if concurrency < 1 {
		concurrency = 6
	}
	cfScreenMeasure(ctx, &result, budget, min(6, concurrency), func(ctx context.Context, ip, proto string) cfTraceSample {
		return cfSweepTrace(ctx, d, ip, proto, host, p.Port, &tls.Config{ServerName: sni})
	})
	result.ScannedSubnets = size
	result.ElapsedMs = time.Since(start).Milliseconds()
	cfScreenShortlist(&result, strings.ToUpper(strings.TrimSpace(p.OriginRegion)))
	return result, nil
}

// A batch reserves the worst-case response body for each in-flight request.
// GETs have no upload body. The counters exclude TLS, headers and retransmits.
func cfScreenMeasure(ctx context.Context, result *cfSweepResult, budget cfScreenBudget, concurrency int, probe func(context.Context, string, string) cfTraceSample) {
	for round := range 2 {
		pending := make([]int, 0, len(result.Observations))
		for i, e := range result.Observations {
			if e.Failure == "" {
				pending = append(pending, i)
			}
		}
		for len(pending) > 0 {
			n := min(len(pending), concurrency, budget.requests-result.Requests, (budget.bytes-result.DownloadBytes)/cfTraceLimit)
			if n <= 0 || ctx.Err() != nil {
				result.BudgetExhausted = true
				for _, i := range pending {
					result.Observations[i].Failure = "budget"
				}
				break
			}
			samples := make([]cfTraceSample, n)
			var wg sync.WaitGroup
			for j, i := range pending[:n] {
				e := result.Observations[i]
				wg.Go(func() { samples[j] = probe(ctx, e.IP, e.Protocol) })
			}
			wg.Wait()
			result.Requests += n
			for j, i := range pending[:n] {
				s := samples[j]
				result.DownloadBytes += s.bytes
				e := &result.Observations[i]
				e.DownloadBytes += int64(s.bytes)
				e.ProbeCount++
				e.ActualProtocol = s.actualProtocol
				if round == 0 && e.Protocol == "h2" && s.actualProtocol != "" {
					result.AliveTCP++
				}
				if !s.ok {
					e.Failure = s.failure
				} else {
					e.SuccessCount++
					if round == 1 && e.Colo != s.colo {
						e.Failure = "colo-changed"
					}
					if round == 1 {
						e.JitterMs = max(e.TTFBMs, s.ttfbMs) - min(e.TTFBMs, s.ttfbMs)
					}
					e.Colo = s.colo
					e.Region = cfSweepRegionForColo(s.colo)
					if e.Region == "UNKNOWN" {
						e.Failure = "unknown-colo"
					}
					e.TCPMs, e.TLSMs = s.tcpMs, s.tlsMs
					e.TTFBMs = max(e.TTFBMs, s.ttfbMs)
					e.HTTPSMs, e.TTFBP95Ms = e.TTFBMs, e.TTFBMs
					if e.Protocol == "h3" {
						e.H3OK = round == 1 && e.Failure == ""
						e.H3Ms = e.TTFBMs
					}
				}
				e.LossRate = float64(e.ProbeCount-e.SuccessCount) / float64(e.ProbeCount)
			}
			pending = pending[n:]
		}
	}
	if ctx.Err() != nil {
		result.BudgetExhausted = true
	}
}

var cfScreenRegions = []string{"HK", "JP", "SG", "US", "OTHER"}

func cfScreenShortlist(result *cfSweepResult, origin string) {
	neighbors := map[string][]string{"HK": {"JP", "SG"}, "JP": {"HK"}, "SG": {"HK"}}
	proximity := func(region string) int {
		if region == origin {
			return 0
		}
		if slices.Contains(neighbors[origin], region) {
			return 1
		}
		return 2
	}
	var valid []cfSweepEntry
	for _, e := range result.Observations {
		if e.Failure != "" || e.SuccessCount != 2 || !slices.Contains(cfScreenRegions, e.Region) {
			continue
		}
		valid = append(valid, e)
	}
	sort.SliceStable(valid, func(i, j int) bool {
		a, b := valid[i], valid[j]
		return a.TTFBMs+a.JitterMs/2 < b.TTFBMs+b.JitterMs/2
	})
	byRegion := map[string][]cfSweepEntry{}
	for _, e := range valid {
		byRegion[e.Region] = append(byRegion[e.Region], e)
	}
	other := byRegion["OTHER"]
	sort.SliceStable(other, func(i, j int) bool {
		return slices.Contains(cfOtherAPAC, other[i].Colo) && !slices.Contains(cfOtherAPAC, other[j].Colo)
	})
	// A single address may reach different colos on H2 and H3. Reassign it
	// only if the displaced region can keep a different representative.
	chosen := map[string]cfSweepEntry{}
	used := map[string]string{}
	var assign func(string, map[string]bool) bool
	assign = func(region string, visiting map[string]bool) bool {
		if visiting[region] {
			return false
		}
		visiting[region] = true
		for _, e := range byRegion[region] {
			if prev := used[e.IP]; prev == "" || assign(prev, visiting) {
				chosen[region], used[e.IP] = e, region
				return true
			}
		}
		return false
	}
	order := slices.Clone(cfScreenRegions)
	sort.SliceStable(order, func(i, j int) bool {
		return proximity(order[i]) < proximity(order[j])
	})
	for _, region := range order {
		assign(region, map[string]bool{})
	}

	result.MissingRegions = []string{}
	for _, region := range order {
		if entry, ok := chosen[region]; ok {
			result.Results = append(result.Results, entry)
		} else {
			result.MissingRegions = append(result.MissingRegions, region)
		}
	}
	sort.SliceStable(result.Results, func(i, j int) bool {
		a, b := result.Results[i], result.Results[j]
		if proximity(a.Region) != proximity(b.Region) {
			return proximity(a.Region) < proximity(b.Region)
		}
		return a.TTFBMs+a.JitterMs/2 < b.TTFBMs+b.JitterMs/2
	})
	for len(result.Results) < len(cfScreenRegions) {
		best := -1
		diversity := func(e cfSweepEntry) int {
			colo, family, protocol := true, true, true
			for _, other := range result.Results {
				if e.Colo == other.Colo {
					colo = false
				}
				if strings.Contains(e.IP, ":") == strings.Contains(other.IP, ":") {
					family = false
				}
				if e.Protocol == other.Protocol {
					protocol = false
				}
			}
			if colo {
				return 0
			}
			if family {
				return 1
			}
			if protocol {
				return 2
			}
			return 3
		}
		for i, e := range valid {
			if used[e.IP] != "" {
				continue
			}
			if best < 0 || proximity(e.Region) < proximity(valid[best].Region) || proximity(e.Region) == proximity(valid[best].Region) && diversity(e) < diversity(valid[best]) {
				best = i
			}
		}
		if best < 0 {
			break
		}
		e := valid[best]
		result.Results = append(result.Results, e)
		used[e.IP] = e.Region
	}
	for _, entry := range result.Results {
		result.RegionCounts[entry.Region]++
	}
}
