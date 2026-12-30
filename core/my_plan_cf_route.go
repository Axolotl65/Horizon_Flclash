package core

import (
	"context"
	"crypto/tls"
	"errors"
	"fmt"
	"net"
	"net/http"
	"net/netip"
	"net/url"
	"runtime"
	"strconv"
	"strings"
	"time"

	"github.com/metacubex/mihomo/adapter"
	"github.com/metacubex/mihomo/adapter/outbound"
	"github.com/metacubex/mihomo/component/dialer"
	"github.com/metacubex/mihomo/config"
	C "github.com/metacubex/mihomo/constant"
	"github.com/metacubex/mihomo/tunnel"
)

type cfEndpoint struct {
	address     string
	cf          bool
	quic        bool
	auto        bool
	sameAddress bool
}

// Keep the subscription's direction contract even when the two transports
// share an adapter. An unrelated direct transport retains its ordinary dialer.
func cfEndpoints(m map[string]any) []cfEndpoint {
	// The preceding hop owns the network path of a chained outbound.
	if cfText(m, "dialer-proxy") != "" {
		return nil
	}
	meta, _ := m["x-horizon-cf"].(map[string]any)
	opts, _ := m["xhttp-opts"].(map[string]any)
	up, uok := meta["upload"].(bool)
	down, dok := meta["download"].(bool)
	split, sok := meta["split"].(bool)
	dl, hasDownload := opts["download-settings"].(map[string]any)
	revision, _ := meta["revision"].(int)
	same := meta["same_address"] == true
	if m["type"] != "vless" || m["network"] != "xhttp" || meta["version"] != 1 || cfText(meta, "plan") == "" || revision <= 0 || !uok || !dok || !sok || split != hasDownload {
		return nil
	}
	if !split && (up != down || (meta["auto_upload"] == true) != (meta["auto_download"] == true)) {
		return nil
	}
	modeOK := opts["mode"] == "packet-up" || opts["mode"] == "stream-up"
	if same && (!split || !modeOK || up != down || cfText(m, "server") == "" ||
		cfText(m, "servername") != cfText(dl, "servername") || cfText(opts, "host") != cfText(dl, "host") || cfText(opts, "path") != cfText(dl, "path")) {
		return nil
	}
	legacy := meta["transport"] == "auto" && meta["auto_upload"] == nil && meta["auto_download"] == nil
	targets := make([]cfEndpoint, 0, 2)
	for i, raw := range []map[string]any{m, dl} {
		cf, flag, host := up, "auto_upload", cfText(opts, "host")
		var inherited any
		if i == 1 {
			if !split {
				break
			}
			cf, flag, host, inherited = down, "auto_download", cfText(dl, "host"), m["reality-opts"]
		}
		tls := cfTLSEndpoint(raw, host, inherited)
		if (cf || same) && !tls {
			return nil
		}
		alpn, ok := raw["alpn"]
		if !ok {
			alpn = m["alpn"]
		}
		protocols, _ := alpn.([]any)
		port, _ := raw["port"].(int)
		server := cfText(raw, "server")
		eligible := modeOK && tls && port == 443 && server != "" && len(protocols) == 1 && protocols[0] == "h2" && m["skip-cert-verify"] != true && raw["skip-cert-verify"] != true
		for _, key := range []string{"shadow-tls-opts", "restls-opts", "jls-opts"} {
			if m[key] != nil || raw[key] != nil {
				eligible = false
			}
		}
		auto := eligible && (meta[flag] == true || legacy && cf)
		// Older subscriptions advertise the capability for all CF legs together.
		if legacy && cf && !eligible {
			legacy = false
			for j := range targets {
				targets[j].auto = false
			}
		}
		targets = append(targets, cfEndpoint{address: net.JoinHostPort(server, strconv.Itoa(port)), cf: cf, auto: auto, quic: len(protocols) == 1 && protocols[0] == "h3", sameAddress: same})
	}
	if same && targets[0].address != targets[1].address {
		return nil
	}
	if !up && !down && !same && !targets[0].auto && !targets[len(targets)-1].auto {
		return nil
	}
	for i := range targets {
		targets[i].quic = targets[i].quic || targets[i].auto
	}
	return targets
}

func hasCFEndpoint(targets []cfEndpoint) bool {
	for _, target := range targets {
		if target.cf {
			return true
		}
	}
	return false
}

func parseCfConfig(raw *config.RawConfig) (*config.Config, error) {
	records := make(map[string]*cfRuntime)
	for _, m := range raw.Proxy {
		if len(cfEndpoints(m)) != 0 {
			r := new(cfRuntime)
			records[cfText(m, "name")] = r
			m["x-horizon-runtime"] = r
		}
	}
	defer func() {
		for _, m := range raw.Proxy {
			delete(m, "x-horizon-runtime")
		}
	}()
	cfg, err := config.ParseRawConfig(raw)
	if err != nil {
		return cfg, err
	}
	for _, m := range raw.Proxy {
		targets := cfEndpoints(m)
		if !hasCFEndpoint(targets) || runtime.GOOS != "darwin" {
			continue
		}
		name, _ := m["name"].(string)
		original, ok := cfg.Proxies[name].(*adapter.Proxy)
		if !ok {
			return nil, errors.New("managed CF adapter unavailable")
		}
		replacement, err := cfMacProxy(m, targets, original)
		if err != nil {
			return nil, err
		}
		// Groups and the built-in provider already reference this proxy.
		_ = original.Close()
		original.ProxyAdapter = replacement.Adapter()
	}
	for name, r := range records {
		r.proxy = cfg.Proxies[name]
	}
	cfRuntimes.Store(&records)
	return cfg, nil
}

func cfMacProxy(m map[string]any, targets []cfEndpoint, original C.Proxy) (C.Proxy, error) {
	base, ok := original.Adapter().(outbound.ProxyAdapter)
	if !ok {
		return nil, errors.New("managed CF adapter lacks dial options")
	}
	return adapter.ParseProxy(m, adapter.WithTunnelForAPI(tunnel.Tunnel), adapter.WithDialerForAPI(cfMacDialer{targets: targets, ordinary: dialer.NewDialer(base.DialOptions()...)}))
}

var cfBenchmark = netip.MustParsePrefix("198.18.0.0/15")

func cfPublicIP(ip netip.Addr) bool {
	ip = ip.Unmap()
	return ip.IsGlobalUnicast() && !ip.IsPrivate() && !cfBenchmark.Contains(ip)
}

var errCFUnverifiedQUICRoute = errors.New("no verified physical route for QUIC address")

type cfQUICEndpointKey struct{}

type cfMacDialer struct {
	targets  []cfEndpoint
	ordinary C.Dialer
}

func (d cfMacDialer) DialContext(ctx context.Context, network, address string) (net.Conn, error) {
	if endpoint, ok := ctx.Value(cfQUICEndpointKey{}).(cfEndpoint); ok {
		if !endpoint.cf {
			return d.ordinary.DialContext(ctx, network, address)
		}
		return cfPhysicalDial(ctx, network, address)
	}
	for _, e := range d.targets {
		if e.cf && e.address == address {
			return cfPhysicalDial(ctx, network, address)
		}
	}
	return d.ordinary.DialContext(ctx, network, address)
}

func (d cfMacDialer) ListenPacket(ctx context.Context, network, address string, remote netip.AddrPort) (net.PacketConn, error) {
	// Mihomo's QUIC path resolves before calling ListenPacket. Confirm the
	// result against scoped DNS before binding a UDP socket for a CF leg.
	if endpoint, ok := ctx.Value(cfQUICEndpointKey{}).(cfEndpoint); ok {
		// Only this leg can verify the address. The other leg may be a
		// non-CF endpoint sharing the same IP and port.
		if !endpoint.cf {
			return d.ordinary.ListenPacket(ctx, network, address, remote)
		}
		if !cfPublicIP(remote.Addr()) {
			return nil, errCFUnverifiedQUICRoute
		}
		d.targets = []cfEndpoint{endpoint}
	}
	verifyCF := false
	for _, e := range d.targets {
		if e.cf && e.quic {
			verifyCF = true
			break
		}
	}
	if !verifyCF {
		return d.ordinary.ListenPacket(ctx, network, address, remote)
	}
	path, err := cfPhysicalPath(ctx)
	if err != nil {
		return nil, err
	}
	for _, e := range d.targets {
		host, port, _ := net.SplitHostPort(e.address)
		if !e.cf || !e.quic || port != strconv.Itoa(int(remote.Port())) {
			continue
		}
		ips, err := path.lookup(ctx, host)
		if err != nil {
			return nil, err
		}
		for _, ip := range ips {
			if ip.Unmap() == remote.Addr().Unmap() && cfPublicIP(ip) {
				family := "udp6"
				if ip.Unmap().Is4() {
					family = "udp4"
				}
				return dialer.ListenPacket(ctx, family, address, remote, dialer.WithInterface(path.name))
			}
		}
	}
	for _, e := range d.targets {
		if !e.cf && e.address == remote.String() {
			return d.ordinary.ListenPacket(ctx, network, address, remote)
		}
	}
	return nil, errCFUnverifiedQUICRoute
}

func cfPhysicalDial(ctx context.Context, network, address string) (net.Conn, error) {
	path, err := cfPhysicalPath(ctx)
	if err != nil {
		return nil, err
	}
	host, port, err := net.SplitHostPort(address)
	if err != nil {
		return nil, err
	}
	ips, err := path.lookup(ctx, host)
	if err != nil {
		return nil, err
	}
	err = errors.New("no public address on physical interface")
	for _, ip := range ips {
		if !cfPublicIP(ip) {
			continue
		}
		var conn net.Conn
		conn, err = dialer.DialContext(ctx, network, net.JoinHostPort(ip.String(), port), dialer.WithInterface(path.name))
		if err == nil {
			return conn, nil
		}
	}
	return nil, err
}

type cfNetworkPath struct {
	name string
	dns  []string
}

func (p cfNetworkPath) lookup(ctx context.Context, host string) ([]netip.Addr, error) {
	if ip, err := netip.ParseAddr(host); err == nil {
		return []netip.Addr{ip}, nil
	}
	var err error = errors.New("no DNS resolver for physical interface")
	for _, server := range p.dns {
		r := net.Resolver{PreferGo: true, Dial: func(ctx context.Context, network, _ string) (net.Conn, error) {
			return dialer.DialContext(ctx, network, net.JoinHostPort(server, "53"), dialer.WithInterface(p.name))
		}}
		var ips []netip.Addr
		ips, err = r.LookupNetIP(ctx, "ip", strings.TrimSuffix(host, ".")+".")
		if err == nil {
			return ips, nil
		}
	}
	return nil, err
}

type cfProbeParams struct {
	IP, SNI, Host, Path  string
	Port, Timeout, Bytes int
}
type cfProbeMetrics struct {
	DownloadMaxGapMs int64  `json:"downloadMaxGapMs,omitempty"`
	TCP              int64  `json:"tcp"`
	HTTPS            int64  `json:"https"`
	Bytes            int64  `json:"bytes"`
	Transfer         int64  `json:"transfer"`
	Colo             string `json:"colo,omitempty"`
}

func parseCfRayColo(cfRay string) string {
	idx := strings.LastIndexByte(strings.TrimSpace(cfRay), '-')
	if idx < 0 || idx+1 >= len(cfRay) {
		return ""
	}
	colo := strings.ToUpper(strings.TrimSpace(cfRay[idx+1:]))
	if len(colo) < 3 || len(colo) > 5 {
		return ""
	}
	for i := 0; i < len(colo); i++ {
		if colo[i] < 'A' || colo[i] > 'Z' {
			return ""
		}
	}
	return colo
}

func buildCfProbePath(rawPath string, bytes int) (string, string) {
	if bytes <= 0 {
		return "/cdn-cgi/trace", ""
	}
	trimmed := strings.TrimSpace(rawPath)
	if trimmed == "" || trimmed == "/__down?bytes=1048576" {
		return "/__down", fmt.Sprintf("bytes=%d", bytes)
	}
	if !strings.HasPrefix(trimmed, "/") {
		trimmed = "/" + trimmed
	}
	if pathPart, rawQuery, found := strings.Cut(trimmed, "?"); found {
		return pathPart, rawQuery
	}
	return trimmed, ""
}

func handleCfProbe(p cfProbeParams) (cfProbeMetrics, error) {
	var result cfProbeMetrics
	ip, err := netip.ParseAddr(p.IP)
	if err != nil || !cfPublicIP(ip) || p.Port < 1 || p.Port > 65535 || p.Bytes < 0 || p.Bytes > 1<<20 || runtime.GOOS != "darwin" {
		return result, errors.New("invalid physical probe")
	}
	ctx, cancel := context.WithTimeout(context.Background(), timeoutFromMillis(int64(p.Timeout), 5*time.Second))
	defer cancel()
	start := time.Now()
	conn, err := cfPhysicalDial(ctx, "tcp", net.JoinHostPort(ip.String(), strconv.Itoa(p.Port)))
	if err != nil {
		return result, err
	}
	defer conn.Close()
	result.TCP = time.Since(start).Milliseconds()
	transport := http.Transport{DisableKeepAlives: true, DisableCompression: true, TLSClientConfig: &tls.Config{ServerName: p.SNI},
		DialContext: func(context.Context, string, string) (net.Conn, error) { return conn, nil }}
	defer transport.CloseIdleConnections()
	probePath, probeQuery := buildCfProbePath(p.Path, p.Bytes)
	u := url.URL{Scheme: "https", Host: net.JoinHostPort(p.SNI, strconv.Itoa(p.Port)), Path: probePath, RawQuery: probeQuery}
	req, err := http.NewRequestWithContext(ctx, http.MethodGet, u.String(), nil)
	if err != nil {
		return result, err
	}
	req.Host = p.Host
	if p.Bytes > 0 {
		req.Header.Set("Range", fmt.Sprintf("bytes=0-%d", p.Bytes-1))
	}
	res, err := transport.RoundTrip(req)
	if err != nil {
		return result, err
	}
	defer res.Body.Close()
	result.HTTPS = time.Since(start).Milliseconds()
	result.Colo = parseCfRayColo(res.Header.Get("CF-Ray"))
	if res.StatusCode < 200 || res.StatusCode >= 300 {
		return result, fmt.Errorf("HTTP %d", res.StatusCode)
	}
	if p.Bytes > 0 {
		bodyStart := time.Now()
		sample := readCfDownload(res.Body, res.Header, res.ContentLength, bodyStart, int64(p.Bytes))
		result.Bytes, result.DownloadMaxGapMs = sample.bytes, sample.gap.Milliseconds()
		result.Transfer = max(1, time.Since(bodyStart).Milliseconds())
		if sample.outcome != "complete" || result.Bytes != int64(p.Bytes) {
			return result, errors.New("incomplete bandwidth probe")
		}
	}
	return result, nil
}

func cfRouteQuality(proxy C.Proxy, target string, timeout int64) (time.Duration, error) {
	ctx, cancel := context.WithTimeout(context.Background(), timeoutFromMillis(timeout, defaultDelayTestTimeout))
	defer cancel()
	sample := cfTrialTarget{url: target}.measure(ctx, cfRouteTransport(ctx, proxy))
	return sample.delay, sample.err
}

func cfRouteTransport(ctx context.Context, proxy C.Proxy) *http.Transport {
	return &http.Transport{DialContext: func(_ context.Context, network, address string) (net.Conn, error) {
		metadata, err := probeMetadata(address)
		if err != nil {
			return nil, err
		}
		return proxy.DialContext(ctx, metadata)
	}, DisableKeepAlives: true, DisableCompression: true}
}
