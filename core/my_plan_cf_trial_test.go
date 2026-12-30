package core

import (
	"bytes"
	"context"
	"crypto/x509"
	"encoding/json"
	"encoding/pem"
	"errors"
	"fmt"
	"io"
	"net"
	"net/http"
	"net/http/httptest"
	"net/netip"
	"strconv"
	"testing"
	"time"

	"github.com/metacubex/mihomo/adapter"
	"github.com/metacubex/mihomo/component/ca"
	C "github.com/metacubex/mihomo/constant"
	"github.com/metacubex/mihomo/listener/inbound"
)

// This listener has exactly one destination, the local TLS fixture.
type cfLoopbackTunnel struct {
	C.Tunnel
	target string
}

func (tun cfLoopbackTunnel) HandleTCPConn(conn net.Conn, metadata *C.Metadata) {
	defer conn.Close()
	if metadata.RemoteAddress() != tun.target {
		return
	}
	dst, err := net.DialTimeout("tcp", tun.target, time.Second)
	if err != nil {
		return
	}
	defer dst.Close()
	go io.Copy(dst, conn)
	io.Copy(conn, dst)
}

func TestCfTrialXHTTPRoundTrip(t *testing.T) {
	request := bytes.Repeat([]byte("u"), 64<<10)
	response := bytes.Repeat([]byte("d"), 128<<10)
	server := httptest.NewTLSServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if r.URL.Path == "/__down" {
			if r.Method != http.MethodGet || r.URL.Query().Get("nonce") == "" || r.URL.Query().Get("bytes") != "4096" && r.URL.Query().Get("bytes") != "36864" || r.Header.Get("Accept-Encoding") != "identity" {
				t.Error("unexpected download request")
			}
			n, _ := strconv.Atoi(r.URL.Query().Get("bytes"))
			w.Header().Set("Content-Length", strconv.Itoa(n))
			w.Write(response[:n])
			return
		}
		if r.URL.Path == "/ping" {
			if r.Method != http.MethodGet {
				t.Error("unexpected upload")
			}
			w.WriteHeader(http.StatusNoContent)
			return
		}
		body, err := io.ReadAll(r.Body)
		if r.Method != http.MethodPost || err != nil || !bytes.Equal(body, request) {
			w.WriteHeader(http.StatusBadRequest)
			return
		}
		w.Header().Set("Content-Length", strconv.Itoa(len(response)))
		if r.URL.Path == "/echo" {
			w.Header().Set("X-Received-Bytes", strconv.Itoa(len(body)))
		}
		w.Write(response)
	}))
	defer server.Close()
	key, err := x509.MarshalPKCS8PrivateKey(server.TLS.Certificates[0].PrivateKey)
	if err != nil {
		t.Fatal(err)
	}
	const id = "00000000-0000-4000-8000-000000000001"
	in, err := inbound.NewVless(&inbound.VlessOption{
		BaseOption:  inbound.BaseOption{NameStr: "trial", Listen: "127.0.0.1", Port: "0"},
		Certificate: string(pem.EncodeToMemory(&pem.Block{Type: "CERTIFICATE", Bytes: server.Certificate().Raw})),
		PrivateKey:  string(pem.EncodeToMemory(&pem.Block{Type: "PRIVATE KEY", Bytes: key})),
		XHTTPConfig: inbound.XHTTPConfig{Path: "/trial", Mode: "packet-up", Host: "edge.example"},
		Users:       []inbound.VlessUser{{Username: "trial", UUID: id}},
	})
	if err != nil {
		t.Fatal(err)
	}
	if err = in.Listen(cfLoopbackTunnel{target: server.Listener.Addr().String()}); err != nil {
		t.Fatal(err)
	}
	defer in.Close()
	address := netip.MustParseAddrPort(in.Address())
	proxy, err := adapter.ParseProxy(map[string]any{
		"name": "trial", "type": "vless", "network": "xhttp", "tls": true, "uuid": id,
		"server": address.Addr().String(), "port": int(address.Port()), "servername": "edge.example",
		"fingerprint": ca.CalculateFingerprint(server.Certificate().Raw), "alpn": []string{"h2"},
		"xhttp-opts": map[string]any{"mode": "packet-up", "host": "edge.example", "path": "/trial",
			"download-settings": map[string]any{"server": address.Addr().String(), "port": int(address.Port())}},
	})
	if err != nil {
		t.Fatal(err)
	}
	defer proxy.Close()
	ctx, cancel := context.WithTimeout(t.Context(), 5*time.Second)
	defer cancel()
	measure := func(target cfTrialTarget) cfTrialSample {
		tr := cfRouteTransport(ctx, proxy)
		tr.TLSClientConfig = server.Client().Transport.(*http.Transport).TLSClientConfig.Clone()
		if target.url == cfTrialDownloadURL {
			// Resolve the fixed probe to the only destination accepted by the local tunnel.
			dial := tr.DialContext
			tr.DialContext = func(c context.Context, network, _ string) (net.Conn, error) {
				return dial(c, network, server.Listener.Addr().String())
			}
			tr.TLSClientConfig.ServerName = "127.0.0.1"
		}
		return target.measure(ctx, tr)
	}
	s := measure(cfTrialTarget{url: server.URL + "/echo", upload: request, expected: response})
	if s.err != nil || !s.payloadVerified || s.uploaded != 64<<10 || s.downloaded != 128<<10 {
		t.Fatalf("payload round trip: %+v, %v", s, s.err)
	}
	s = measure(cfTrialTarget{url: server.URL + "/no-ack", upload: request, expected: response})
	if s.err == nil || s.payloadVerified {
		t.Fatal("missing upload acknowledgement accepted")
	}
	s = measure(cfTrialTarget{url: cfTrialDownloadURL})
	if s.err != nil || !s.downloadVerified || s.payloadVerified || s.downloaded != 4096 || s.first <= 0 {
		t.Fatalf("bounded download: %+v", s)
	}
	s = measure(cfTrialTarget{url: cfTrialDownloadURL, downloadBytes: cfConfirmationBytes("android")})
	if s.err != nil || !s.downloadVerified || s.downloaded != 36<<10 || s.bodyMbps <= 0 {
		t.Fatalf("confirmation through tunnel: %+v", s)
	}
	s = measure(cfTrialTarget{url: server.URL + "/ping"})
	if s.err != nil || s.payloadVerified || s.downloaded != 0 {
		t.Fatalf("connectivity test: %+v", s)
	}
}

func TestCfTrialControlsAndPairing(t *testing.T) {
	ips := []string{"192.0.2.1", "2001:db8::1", "192.0.2.2", "192.0.2.3", "192.0.2.4"}
	plan := cfTrialPlan{current: cfTrialPair{"192.0.2.5", "192.0.2.6"}, split: true, uploads: ips, downloads: ips}
	sample := func(_ context.Context, p cfTrialPair, _ int64) cfTrialSample {
		s := cfTrialSample{downloaded: 4096, delay: 900 * time.Millisecond, payloadVerified: true}
		switch p {
		case cfTrialPair{}, plan.current:
			s.delay = time.Second
		case cfTrialPair{ips[0], ""}, cfTrialPair{"", ips[0]}:
			s.delay = 10 * time.Millisecond
		case cfTrialPair{ips[1], ""}, cfTrialPair{"", ips[1]}:
			s.delay = 20 * time.Millisecond
		case cfTrialPair{ips[0], ips[0]}:
			s.err = errors.New("split session failed")
		case cfTrialPair{ips[0], ips[1]}:
			s.delay = 100 * time.Millisecond
		}
		return s
	}
	got := plan.run(t.Context(), 0, sample)
	if !got.Accepted || got.Upload != ips[0] || got.Download != ips[1] || !got.OriginalHealthy || !got.PreviousHealthy ||
		got.Requests != 9 || got.Bytes != 9*4096 || got.ProcessorVerified || got.ProtocolVerified {
		t.Fatalf("pair selection: %+v", got)
	}
	for _, failure := range []error{context.DeadlineExceeded, errors.New("connection refused")} {
		got = plan.run(t.Context(), 0, func(_ context.Context, pair cfTrialPair, _ int64) cfTrialSample {
			if pair == plan.current {
				return cfTrialSample{err: failure}
			}
			return cfTrialSample{}
		})
		if got.Accepted || got.OriginalHealthy != (failure != context.DeadlineExceeded) || got.PreviousHealthy {
			t.Fatalf("invalid recovery on %v: %+v", failure, got)
		}
		got = plan.run(t.Context(), 0, func(_ context.Context, pair cfTrialPair, _ int64) cfTrialSample {
			if pair == plan.current || pair == (cfTrialPair{}) {
				return cfTrialSample{err: failure}
			}
			return cfTrialSample{}
		})
		if got.Accepted != (failure != context.DeadlineExceeded) || got.PayloadVerified {
			t.Fatalf("invalid recovery on %v: %+v", failure, got)
		}
	}
	shared := cfTrialPlan{uploads: ips[:1]}
	got = shared.run(t.Context(), 0, func(_ context.Context, p cfTrialPair, _ int64) cfTrialSample {
		if p.up != p.down {
			t.Error("shared endpoint split")
		}
		return cfTrialSample{delay: 900 * time.Millisecond}
	})
	if got.Accepted || got.Requests != 2 || got.PayloadVerified {
		t.Fatalf("connectivity replaced a healthy route: %+v", got)
	}
}

func TestCfTrialDirectionMatrix(t *testing.T) {
	meta := map[string]any{"version": 1, "plan": "test", "revision": 7, "upload": true, "download": true, "split": true}
	dl := map[string]any{"server": "down.example", "host": "down.example", "servername": "down.example", "port": 443, "tls": true, "path": "/down"}
	opts := map[string]any{"host": "up.example", "path": "/up", "mode": "packet-up", "download-settings": dl}
	base := map[string]any{"name": "test", "type": "vless", "network": "xhttp", "uuid": "00000000-0000-4000-8000-000000000001",
		"server": "up.example", "servername": "up.example", "port": 443, "tls": true, "xhttp-opts": opts, "x-horizon-cf": meta}
	// Resolve the two test inputs from the allowed list, without making any network calls.
	v4 := netip.MustParsePrefix(cfOfficialIPv4CIDRs[0]).Addr().Next().String()
	v6 := netip.MustParsePrefix(cfOfficialIPv6CIDRs[0]).Addr().Next().String()
	combinations := []struct{ ip, proto string }{{v4, "h2"}, {v4, "h3"}, {v6, "h2"}, {v6, "h3"}}
	for _, up := range combinations {
		for _, down := range combinations {
			base["alpn"], dl["alpn"] = []any{up.proto}, []any{down.proto}
			p := cfCandidateParams{Plan: "test", Revision: 7, Upload: up.ip, Download: down.ip}
			plan, err := prepareCfTrial(p, base, base)
			if err != nil {
				t.Fatal(err)
			}
			pair := cfTrialPair{plan.uploads[0], plan.downloads[0]}
			def := pair.definition(base)
			targets := cfEndpoints(def)
			if len(targets) != 2 || targets[0].quic != (up.proto == "h3") || targets[1].quic != (down.proto == "h3") ||
				targets[0].address != net.JoinHostPort(up.ip, "443") || targets[1].address != net.JoinHostPort(down.ip, "443") {
				t.Fatal("trial changed a declared transport")
			}
			proxy, err := adapter.ParseProxy(def)
			if err != nil {
				t.Fatal(err)
			}
			proxy.Close()
			meta["download"] = false
			if _, err = prepareCfTrial(p, base, base); err == nil {
				t.Fatal("replaced an unauthorized download")
			}
			p.Download = ""
			if _, err = prepareCfTrial(p, base, base); err != nil {
				t.Fatal(err)
			}
			if cfEndpoints((cfTrialPair{up: p.Upload}).definition(base))[1].address != "down.example:443" {
				t.Fatal("single trial changed the fixed leg")
			}
			meta["download"] = true
		}
	}
	p := cfCandidateParams{Plan: "test", Revision: 7, Upload: v4}
	running := (cfTrialPair{up: v4, down: v6}).definition(base)
	plan, err := prepareCfTrial(p, base, running)
	if err != nil || plan.current != (cfTrialPair{v4, v6}) || dl["server"] != "down.example" || base["server"] != "up.example" {
		t.Fatal("lost domain baseline")
	}
	if !plan.partial {
		t.Fatal("single-leg screening could be committed without pairing")
	}
	running["servername"] = "other.example"
	if _, err = prepareCfTrial(p, base, running); err == nil {
		t.Fatal("accepted a changed TLS target")
	}
	opts["mode"] = "stream-one"
	if _, err = prepareCfTrial(p, base, base); err == nil {
		t.Fatal("split stream-one accepted")
	}
	delete(opts, "download-settings")
	meta["split"] = false
	if _, err = prepareCfTrial(p, base, base); err != nil {
		t.Fatal(err)
	}
	p.Download = v6
	if _, err = prepareCfTrial(p, base, base); err == nil {
		t.Fatal("inconsistent shared addresses accepted")
	}
}

func TestCfTrialProfileMetadataAndExpiry(t *testing.T) {
	const profile = `x-horizon-cf-candidates:
  revision: "test-r1"
  addresses:
    - {ip: "192.0.2.1", expires_at: "2000-01-01T00:00:00Z"}
    - {ip: "192.0.2.2", expires_at: "2100-01-01T00:00:00Z"}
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
  - name: other
    reality-opts: {short-id: 0123}
`
	path := writeBaseProfile(t, profile)
	read, err := handleReadConfig(PathParams{Path: path})
	if err != nil {
		t.Fatal(err)
	}
	data, err := json.Marshal(read)
	if err != nil || !bytes.Contains(data, []byte(`"x-horizon-cf-candidates":{"revision":"test-r1","addresses":[{"ip":"192.0.2.1","expires_at":"2000-01-01T00:00:00Z"}`)) ||
		!bytes.Contains(data, []byte(`"short-id":"0123"`)) || !bytes.Contains(data, []byte(`"proxies":[`)) {
		t.Fatal("lost candidate metadata or ordinary profile data")
	}
	base, err := handleGetProfileBase(PathParams{Path: path})
	if err != nil || len(base.Config.Plans) != 1 || base.Config.Plans[0] != (cfPlanHint{"demo", 1, true, true}) || base.Config.Candidates == nil || base.Config.Proxy != nil {
		t.Fatal("missing compact CF plan, snapshot or unexpected full proxies", err)
	}
	for _, tc := range []struct{ mode, ip, want string }{
		{"auto", "192.0.2.1", "up.example"}, {"auto", "192.0.2.2", "192.0.2.2"}, {"auto", "192.0.2.3", "up.example"}, {"fixed", "192.0.2.1", "192.0.2.1"},
	} {
		overlay := fmt.Sprintf(`{"cf-proxy-server-overrides":[{"mode":"%s","plan":"demo","revision":1,"upload":"%s","download":"%s"}]}`, tc.mode, tc.ip, tc.ip)
		doc, err := mergeProfileBase(&SetupBase{Path: path, Overlay: overlay})
		if err != nil {
			t.Fatal(err)
		}
		proxy := mappingValue(doc.Content[0], "proxies").Content[0]
		if mappingValue(proxy, "server").Value != tc.want {
			t.Fatalf("wrong %s selection for %s", tc.mode, tc.ip)
		}
	}
}

func TestCfDownloadEvidence(t *testing.T) {
	for _, tc := range []struct {
		name    string
		length  int64
		size    int
		headers http.Header
		want    string
	}{
		{"cached", 4096, 4096, http.Header{"Cf-Cache-Status": {"HIT"}}, "cached"},
		{"compressed", 4096, 4096, http.Header{"Content-Encoding": {"gzip"}}, "encoded"},
		{"cut", 4096, 3100, nil, "truncated"},
		{"unknown", -1, 4200, nil, "limited"},
		{"large", 10000, 10000, nil, "limited"},
		{"empty", 0, 0, nil, "empty"},
	} {
		body := bytes.NewReader(make([]byte, tc.size))
		d := readCfDownload(body, tc.headers, tc.length, time.Now(), 4096)
		if d.outcome != tc.want || tc.size-body.Len() > 4096 {
			t.Errorf("%s: %+v", tc.name, d)
		}
	}
	r, w := io.Pipe()
	defer r.Close()
	go func() {
		defer w.Close()
		w.Write([]byte{1})
		time.Sleep(cfBodyStall)
		w.Write(make([]byte, 4095))
	}()
	d := readCfDownload(r, nil, 4096, time.Now(), 4096)
	if d.outcome != "stalled" || !d.complete || d.gap < cfBodyStall || d.first >= d.gap ||
		d.firstBytes != 1 || d.bodyDuration != d.gap {
		t.Fatalf("body stall lost: %+v", d)
	}
}

func TestCfDownloadDecision(t *testing.T) {
	plan := cfTrialPlan{current: cfTrialPair{"192.0.2.1", "192.0.2.1"}, uploads: []string{"192.0.2.2", "192.0.2.3"}}
	for _, tc := range []struct {
		previous       string
		delay          time.Duration
		accept, failed bool
	}{
		{"complete", 810 * time.Millisecond, false, false},
		{"complete", 790 * time.Millisecond, true, false},
		{"stalled", 790 * time.Millisecond, true, true},
		{"truncated", 810 * time.Millisecond, false, true},
		{"cached", 790 * time.Millisecond, false, false},
		{"budget", 790 * time.Millisecond, false, false},
	} {
		result := plan.run(t.Context(), cfConfirmationBytes("android"), func(_ context.Context, p cfTrialPair, size int64) cfTrialSample {
			s := cfTrialSample{downloadVerified: true, downloaded: size, delay: time.Second, first: time.Millisecond, outcome: "complete"}
			if p == plan.current && tc.previous != "complete" {
				s.downloadVerified, s.outcome, s.err = false, tc.previous, errors.New("failed control")
			} else if p.up == plan.uploads[0] {
				s.downloadVerified, s.outcome, s.err, s.delay = false, "truncated", io.ErrUnexpectedEOF, time.Millisecond
			} else if p.up == plan.uploads[1] {
				s.delay = tc.delay
			}
			return s
		})
		if result.Accepted != tc.accept || result.PreviousFailed != tc.failed || len(result.Samples) != result.Requests ||
			result.Accepted && (result.Download != plan.uploads[1] || !result.DownloadVerified || result.PayloadVerified || !result.Samples[3].FinalPair) {
			t.Errorf("case %+v: %+v", tc, result)
		}
	}
}

func TestCfConfirmedPairBudget(t *testing.T) {
	ips := []string{"192.0.2.1", "2001:db8::1", "192.0.2.3", "192.0.2.4", "192.0.2.5"}
	plan := cfTrialPlan{split: true, uploads: ips, downloads: ips, current: cfTrialPair{"192.0.2.9", "192.0.2.9"}}
	for _, tc := range []struct {
		platform string
		budget   int64
	}{{"android", 256 << 10}, {"darwin", 1 << 20}} {
		size := cfConfirmationBytes(tc.platform)
		got := plan.run(t.Context(), size, func(_ context.Context, p cfTrialPair, n int64) cfTrialSample {
			s := cfTrialSample{downloadVerified: true, downloaded: n, first: 100 * time.Millisecond, delay: time.Second, outcome: "complete"}
			if p == (cfTrialPair{}) || p == plan.current {
				return cfTrialSample{outcome: "truncated", err: io.ErrUnexpectedEOF}
			}
			if p.up == "" || p.down == "" {
				t.Error("probe used broken domain")
			}
			switch p {
			case cfTrialPair{ips[0], ips[0]}:
				if n == size {
					return cfTrialSample{outcome: "stalled", err: errors.New("stalled")}
				}
				s.delay = 120 * time.Millisecond
			case cfTrialPair{ips[2], ips[2]}:
				// Faster short probe, but the first finalist already covers IPv4.
				s.delay = 200 * time.Millisecond
			case cfTrialPair{ips[1], ips[1]}:
				s.delay = 600 * time.Millisecond
			}
			return s
		})
		if !got.Accepted || got.Upload != ips[1] || got.Download != ips[1] || !got.PreviousFailed || got.Requests != 13 || 9*4096+6*size > tc.budget || got.Bytes > tc.budget {
			t.Errorf("%s pair result: %+v", tc.platform, got)
		}
	}
}

func TestCfConfirmationPreservesControl(t *testing.T) {
	plan := cfTrialPlan{uploads: []string{"192.0.2.1"}}
	for _, reason := range []string{"slow-first-byte", "control-timeout", "lost-control", "one-off-win", "canceled"} {
		ctx, cancel := context.WithCancel(t.Context())
		interrupted := false
		got := plan.run(ctx, cfConfirmationBytes("android"), func(_ context.Context, p cfTrialPair, n int64) cfTrialSample {
			s := cfTrialSample{downloadVerified: true, downloaded: n, first: time.Millisecond * 100, delay: time.Second, outcome: "complete"}
			if p.up != "" {
				s.delay = time.Millisecond * 700
			}
			if n > 4096 {
				switch reason {
				case "slow-first-byte":
					if p.up != "" {
						s.first = 500 * time.Millisecond
					}
				case "control-timeout":
					if p.up == "" {
						if !interrupted {
							interrupted = true
							return cfTrialSample{err: context.DeadlineExceeded}
						}
						s.delay = 500 * time.Millisecond
					}
				case "lost-control":
					if p.up == "" && !interrupted {
						interrupted = true
						return cfTrialSample{err: io.ErrUnexpectedEOF, outcome: "truncated"}
					}
				case "one-off-win":
					s.delay = time.Second
				case "canceled":
					cancel()
				}
			}
			return s
		})
		cancel()
		if got.Accepted || got.PreviousFailed || reason == "lost-control" && got.Requests != 5 {
			t.Errorf("%s: %+v", reason, got)
		}
	}
}

func TestCfRepeatedLargeTruncation(t *testing.T) {
	plan := cfTrialPlan{current: cfTrialPair{"192.0.2.1", "192.0.2.1"}, uploads: []string{"192.0.2.2"}}
	got := plan.run(t.Context(), cfConfirmationBytes("darwin"), func(_ context.Context, p cfTrialPair, n int64) cfTrialSample {
		if n > 4096 && p == plan.current {
			return cfTrialSample{err: io.ErrUnexpectedEOF, outcome: "truncated", downloaded: 8192}
		}
		s := cfTrialSample{downloadVerified: true, downloaded: n, delay: time.Second, outcome: "complete"}
		if p.up == plan.uploads[0] {
			s.delay = 500 * time.Millisecond
		}
		return s
	})
	if !got.Accepted || !got.PreviousFailed || !got.OriginalHealthy || got.Requests != 8 {
		t.Fatalf("large transfer failure missed: %+v", got)
	}
}

func TestCfTimeoutRecoveryBudget(t *testing.T) {
	const size int64 = 4_000_000
	for _, scenario := range []string{"complete", "incomplete", "budget", "protocol", "stalled", "single-control"} {
		plan := cfTrialPlan{uploads: []string{"192.0.2.2"}, current: cfTrialPair{"192.0.2.1", "192.0.2.1"}, bodyBudget: 25_000_000 - 900_000}
		if scenario == "budget" {
			plan.bodyBudget = 16_000_000
		}
		tries := 0
		got := plan.run(t.Context(), size, func(ctx context.Context, p cfTrialPair, n int64) cfTrialSample {
			ok := cfTrialSample{downloadVerified: true, downloaded: n, delay: time.Second, outcome: "complete", downloadTransport: cfTransportEvent{Protocol: "h2", Fallback: true, Colo: "ABC"}}
			if p.up != plan.uploads[0] {
				if scenario == "single-control" && p == plan.current {
					return ok
				}
				return cfTrialSample{err: context.DeadlineExceeded, downloaded: n / 2}
			}
			if n == size {
				tries++
				if tries == 2 {
					switch scenario {
					case "incomplete":
						return cfTrialSample{outcome: "truncated", err: io.ErrUnexpectedEOF}
					case "protocol":
						ok.downloadTransport.Protocol = "h3"
					case "stalled":
						ok.gap = cfBodyStall
					}
				}
			}
			return ok
		})
		if got.Accepted != (scenario == "complete") || got.Bytes > plan.bodyBudget || got.BudgetExhausted != (scenario == "budget") {
			t.Fatalf("%s: %+v", scenario, got)
		}
		if got.Accepted && (!got.TimeoutRecovery || tries != 2 || got.Requests != 9 || got.Bytes != 16_008_192 || got.Samples[2].DownloadColo != "ABC" || !*got.Samples[2].DownloadFallback) {
			t.Fatalf("incomplete evidence: %+v", got)
		}
	}
}

func TestXHTTPAddressPairing(t *testing.T) {
	m := cfTransportFixture(443)
	m["server"] = "up.example"
	dl := m["xhttp-opts"].(map[string]any)["download-settings"].(map[string]any)
	dl["server"], dl["servername"], dl["host"], dl["path"] = "up.example", "up.example", "up.example", "/up"
	m["x-horizon-cf"].(map[string]any)["same_address"] = true
	ip := netip.MustParsePrefix(cfOfficialIPv4CIDRs[0]).Addr().Next()
	ips := []string{ip.String(), ip.Next().String()}
	p := cfCandidateParams{Plan: "test", Revision: 7, UploadCandidates: ips, DownloadCandidates: ips}
	plan, err := prepareCfTrial(p, m, m)
	if err != nil || len(plan.pairs()) != 2 {
		t.Fatalf("same-address screening: %v %+v", err, plan.pairs())
	}
	for _, pair := range plan.pairs() {
		legs := cfEndpoints(pair.definition(m))
		if pair.up != pair.down || len(legs) != 2 || legs[0].address != legs[1].address {
			t.Fatal("split destination")
		}
	}
	p.DownloadCandidates = ips[:1]
	if _, err := prepareCfTrial(p, m, m); err == nil {
		t.Fatal("accepted mismatched candidates")
	}
}
