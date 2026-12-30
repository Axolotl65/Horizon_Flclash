package core

import (
	"bytes"
	"context"
	"io"
	"net"
	"net/netip"
	"strings"
	"sync/atomic"
	"syscall"
	"testing"
	"time"

	"github.com/metacubex/http"
	"github.com/metacubex/http/httptest"
	"github.com/metacubex/mihomo/adapter"
	"github.com/metacubex/mihomo/component/ca"
	"github.com/metacubex/mihomo/component/resolver"
	"github.com/metacubex/mihomo/component/trie"
	C "github.com/metacubex/mihomo/constant"
	"github.com/metacubex/quic-go"
	"github.com/metacubex/quic-go/http3"
)

func cfTransportFixture(port int) map[string]any {
	meta := map[string]any{"version": 1, "plan": "test", "revision": 7, "upload": true, "download": true, "split": true}
	dl := map[string]any{"server": "127.0.0.1", "host": "down.example", "servername": "down.example", "tls": true, "path": "/down", "port": port}
	opts := map[string]any{"host": "up.example", "path": "/up", "mode": "packet-up", "download-settings": dl}
	return map[string]any{"name": "test", "type": "vless", "network": "xhttp", "uuid": "00000000-0000-4000-8000-000000000001",
		"server": "127.0.0.1", "servername": "up.example", "tls": true, "port": port, "alpn": []any{"h2"}, "xhttp-opts": opts, "x-horizon-cf": meta}
}

func TestCfTransportBoundaries(t *testing.T) {
	m := cfTransportFixture(443)
	meta := m["x-horizon-cf"].(map[string]any)
	meta["transport"] = "auto"
	dl := m["xhttp-opts"].(map[string]any)["download-settings"].(map[string]any)
	dl["port"] = 8443
	if targets := cfEndpoints(m); targets[0].auto || targets[1].auto {
		t.Fatal("wrong CF port enabled automatic transport")
	}
	dl["port"], meta["upload"] = 443, false
	targets := cfEndpoints(m)
	if len(targets) != 2 || targets[0].quic || !targets[1].auto || !targets[1].quic {
		t.Fatal("automatic transport escaped the CF leg")
	}
	delete(m["xhttp-opts"].(map[string]any), "download-settings")
	meta["upload"], meta["split"] = true, false
	if targets := cfEndpoints(m); len(targets) != 1 || !targets[0].auto {
		t.Fatal("missing shared endpoint")
	}
	m["dialer-proxy"] = "another"
	if len(cfEndpoints(m)) != 0 {
		t.Fatal("unexpected chained endpoint")
	}
}

// Redirect only test sockets. The subscription continues to declare port 443.
type cfLocalDialer struct {
	addr       *net.TCPAddr
	unverified bool
}

func (d cfLocalDialer) DialContext(ctx context.Context, network, address string) (net.Conn, error) {
	if address != "127.0.0.1:443" {
		return nil, net.InvalidAddrError("unexpected TCP endpoint")
	}
	return (&net.Dialer{}).DialContext(ctx, network, d.addr.String())
}

func (d cfLocalDialer) ListenPacket(ctx context.Context, network, address string, remote netip.AddrPort) (net.PacketConn, error) {
	if d.unverified {
		// A synthetic address cannot be confirmed on the physical path.
		remote = netip.MustParseAddrPort("198.18.0.1:443")
		mac := cfMacDialer{targets: []cfEndpoint{{address: remote.String()}}, ordinary: cfLocalDialer{addr: d.addr}}
		return mac.ListenPacket(ctx, network, address, remote)
	}
	if remote.String() != "127.0.0.1:443" && remote.String() != "192.0.2.10:443" {
		return nil, net.InvalidAddrError("unexpected UDP endpoint")
	}
	pc, err := net.ListenPacket("udp4", "127.0.0.1:0")
	return cfLocalPacket{pc, &net.UDPAddr{IP: d.addr.IP, Port: d.addr.Port}, net.UDPAddrFromAddrPort(remote)}, err
}

type cfLocalPacket struct {
	net.PacketConn
	server, remote *net.UDPAddr
}

func (p cfLocalPacket) WriteTo(b []byte, _ net.Addr) (int, error) {
	return p.PacketConn.WriteTo(b, p.server)
}

func (p cfLocalPacket) ReadFrom(b []byte) (int, net.Addr, error) {
	n, _, err := p.PacketConn.ReadFrom(b)
	return n, p.remote, err
}

// Exercise the production adapter including both request factories. The TCP
// and UDP listeners share an address. Leaving UDP unread simulates a blackhole.
func TestCfTransportLoopback(t *testing.T) {
	if !cfTimingEnabled {
		t.Skip("build with dialoverlay")
	}
	for _, tc := range []struct {
		name, alpn, want   string
		auto, drop, reject bool
	}{
		{"auto", "h2", "h3", true, false, false},
		{"cf-same", "h2", "h3", true, false, false},
		{"direct-same", "h2", "h3", true, false, false},
		{"direct-same-h2", "h2", "h2", false, false, false},
		{"direct-shared", "h2", "h3", true, false, false},
		{"direct-unreachable", "h2", "h2", true, true, false},
		{"trial-h3", "h2", "h3", true, false, false},
		{"trial-h2", "h2", "h2", true, false, false},
		{"unreachable", "h2", "h2", true, true, false},
		{"unverified-route", "h2", "", true, false, false},
		{"legacy", "h2", "h2", false, false, false},
		{"explicit", "h3", "h3", false, false, false},
		{"http-failure", "h2", "h3", true, false, true},
	} {
		t.Run(tc.name, func(t *testing.T) {
			direct := strings.HasPrefix(tc.name, "direct-")
			shared := tc.name == "direct-shared"
			singleTarget := direct || tc.name == "cf-same"
			const downloadSize = 2 << 20
			uploaded := make(chan struct{}, 1)
			type request struct{ peer, session string }
			requests := make(chan request, 4)
			var calls atomic.Int32
			handler := http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
				calls.Add(1)
				w.Header().Set("CF-Ray", "example-XYZ")
				if singleTarget {
					session, _, _ := strings.Cut(strings.TrimPrefix(r.URL.Path, "/up/"), "/")
					if r.Host != "up.example" || r.TLS.ServerName != "up.example" || !strings.HasPrefix(r.URL.Path, "/up/") || session == "" || r.ProtoMajor != int(tc.want[1]-'0') {
						t.Error("request authority, protocol or session changed")
					}
					requests <- request{r.RemoteAddr, session}
				}
				if r.Method == http.MethodGet && (singleTarget || r.Host == "down.example") {
					_, _ = w.Write([]byte{0, 0, 42})
					if singleTarget && !tc.drop {
						w.(http.Flusher).Flush()
						select {
						case <-uploaded:
						case <-r.Context().Done():
							return
						}
						block := bytes.Repeat([]byte{42}, 32<<10)
						for n := 0; n < downloadSize; n += len(block) {
							if _, err := w.Write(block); err != nil {
								return
							}
						}
					}
					return
				}
				data, err := io.ReadAll(r.Body)
				if err != nil || r.Method != http.MethodPost || r.Host != "up.example" || !bytes.HasSuffix(data, []byte("payload")) {
					t.Error("unexpected upload")
				}
				if singleTarget {
					select {
					case uploaded <- struct{}{}:
					default:
					}
				}
				if tc.reject {
					w.WriteHeader(503)
				}
			})
			tcp := httptest.NewUnstartedServer(handler)
			tcp.EnableHTTP2 = true
			tcp.StartTLS()
			defer tcp.Close()
			udp, err := net.ListenPacket("udp4", tcp.Listener.Addr().String())
			if err != nil {
				t.Fatal(err)
			}
			defer udp.Close()
			if !tc.drop {
				s := http3.Server{TLSConfig: tcp.TLS.Clone(), Handler: handler}
				s.TLSConfig.NextProtos = []string{"h3"}
				defer s.Close()
				go s.Serve(udp)
			}
			m := cfTransportFixture(443)
			m["fingerprint"], m["alpn"] = ca.CalculateFingerprint(tcp.Certificate().Raw), []any{tc.alpn}
			if tc.auto {
				m["x-horizon-cf"].(map[string]any)["transport"] = "auto"
			}
			if singleTarget {
				meta := m["x-horizon-cf"].(map[string]any)
				delete(meta, "transport")
				meta["upload"], meta["download"] = !direct, !direct
				meta["auto_upload"], meta["auto_download"] = tc.auto, tc.auto
				opts := m["xhttp-opts"].(map[string]any)
				if shared {
					delete(opts, "download-settings")
					meta["split"] = false
				} else {
					meta["same_address"] = true
					dl := opts["download-settings"].(map[string]any)
					dl["host"], dl["servername"], dl["path"] = opts["host"], m["servername"], opts["path"]
					if !direct {
						m["server"], dl["server"] = "192.0.2.10", "192.0.2.10"
					} else {
						previous := resolver.DefaultHosts
						defer func() { resolver.DefaultHosts = previous }()
						resolver.DefaultHosts = resolver.NewHosts(trie.New[resolver.HostValue]())
						if err := resolver.DefaultHosts.Insert("edge.example", resolver.HostValue{IPs: []netip.Addr{netip.MustParseAddr("127.0.0.1"), netip.MustParseAddr("127.0.0.2")}}); err != nil {
							t.Fatal(err)
						}
						m["server"], dl["server"] = "edge.example", "edge.example"
					}
				}
			}
			trial, fixed := strings.CutPrefix(tc.name, "trial-")
			if fixed {
				m["x-horizon-cf-trial"] = cfQoSTrial(trial)
			}
			proxy, err := adapter.ParseProxy(m, adapter.WithDialerForAPI(cfLocalDialer{tcp.Listener.Addr().(*net.TCPAddr), tc.name == "unverified-route"}))
			if err != nil {
				t.Fatal(err)
			}
			defer proxy.Close()
			events := make(chan cfTransportEvent, 10)
			budget := 6 * time.Second
			if tc.drop {
				// Each direction requires three real handshake failures.
				budget += 6 * cfHandshakeTimeout
			}
			ctx, cancel := context.WithTimeout(t.Context(), budget)
			defer cancel()
			ctx = withCFTransportTrace(ctx, func(e cfTransportEvent) { events <- e })
			conn, err := proxy.DialContext(ctx, &C.Metadata{Host: "target.example", DstPort: 443})
			if tc.name == "unverified-route" {
				if err == nil || !strings.Contains(err.Error(), errCFUnverifiedQUICRoute.Error()) || calls.Load() != 0 {
					t.Fatalf("unverified route retried: err=%v, requests=%d", err, calls.Load())
				}
				return
			}
			if err != nil {
				t.Fatal(err)
			}
			defer conn.Close()
			if _, err := conn.Write([]byte("payload")); err != nil {
				t.Fatal(err)
			}
			var bbr, responses [2]bool
			var failures [2]int
			for !responses[0] || !responses[1] {
				select {
				case e := <-events:
					i := 0
					if e.Download {
						i = 1
					}
					if e.Unavailable {
						failures[i]++
						continue
					}
					if e.Protocol != tc.want {
						t.Fatalf("wrong protocol: %+v", e)
					}
					if e.BBR {
						bbr[i] = true
						continue
					}
					status := 200
					if tc.reject && !e.Download {
						status = 503
					}
					if e.Status != status || e.Fallback != (tc.auto && !fixed && tc.want == "h2") || e.Colo != "XYZ" || e.Download != (e.Method == "GET") {
						t.Fatalf("wrong response: %+v", e)
					}
					responses[i] = true
				case <-ctx.Done():
					t.Fatalf("incomplete requests: %v, calls=%d", responses, calls.Load())
				}
			}
			if singleTarget {
				if !tc.drop {
					_ = conn.SetReadDeadline(time.Now().Add(4 * time.Second))
					if n, err := io.CopyN(io.Discard, conn, downloadSize+1); err != nil {
						t.Fatalf("download interrupted after %d bytes: %v", n, err)
					}
					_ = conn.SetReadDeadline(time.Time{})
				}
				a, b := <-requests, <-requests
				if a.session != b.session || (a.peer == b.peer) != shared {
					t.Fatalf("unexpected connection pair %+v %+v", a, b)
				}
				t.Logf("session=%s peers=%s,%s protocol=%s bbr=%v", a.session, a.peer, b.peer, tc.want, bbr)
			}
			if tc.drop && failures != [2]int{3, 3} {
				t.Fatalf("expected three failures per direction, got %v", failures)
			}
			if bbr[0] != (tc.want == "h3") || (!shared && bbr[0] != bbr[1]) || calls.Load() != 2 || m["alpn"].([]any)[0] != tc.alpn {
				t.Fatalf("unexpected BBR or replay: %v, calls=%d", bbr, calls.Load())
			}
		})
	}
}

func TestXHTTPAddressNetwork(t *testing.T) {
	previous := resolver.DefaultHosts
	defer func() { resolver.DefaultHosts = previous }()
	resolver.DefaultHosts = resolver.NewHosts(trie.New[resolver.HostValue]())
	first, next := netip.MustParseAddr("192.0.2.10"), netip.MustParseAddr("2001:db8::10")
	set := func(ips ...netip.Addr) {
		if err := resolver.DefaultHosts.Insert("edge.example", resolver.HostValue{IPs: ips}); err != nil {
			t.Fatal(err)
		}
	}
	set(first, next)
	endpoint := cfEndpoint{address: "edge.example:443", sameAddress: true}
	pin := new(xhttpAddress)
	old := cfRequestContext(t.Context(), t.Context())
	verify := func(ctx context.Context, want netip.Addr) {
		target, err := pin.bind(ctx, endpoint, "ipv6-prefer")
		if err != nil || target.addresses[target.index] != netip.AddrPortFrom(want, 443).String() {
			t.Fatalf("wrong pinned address, want %s: %v", want, err)
		}
	}
	verify(old, next)
	set(first)
	verify(old, next)
	cfNetworkGeneration.Add(1)
	if _, err := pin.bind(old, endpoint, "ipv6-prefer"); err == nil {
		t.Fatal("stale session selected a new address")
	}
	verify(cfRequestContext(t.Context(), t.Context()), first)
}

func TestXHTTPAutomaticDirectionBoundaries(t *testing.T) {
	m := cfTransportFixture(443)
	meta := m["x-horizon-cf"].(map[string]any)
	meta["auto_upload"], meta["auto_download"], meta["download"] = true, true, false
	rendered := cfTransportProxy(m, "h3")
	targets := cfEndpoints(rendered)
	if len(targets) != 2 || targets[0].auto || !targets[0].quic || !targets[1].auto || targets[1].cf {
		t.Fatal("CF override changed the automatic direct download")
	}
	meta["upload"] = false
	if cfTransportProxy(m, "h2") != nil {
		t.Fatal("direct proxy received CF override")
	}
	m["reality-opts"] = map[string]any{"public-key": "example"}
	if len(cfEndpoints(m)) != 0 {
		t.Fatal("REALITY accepted automatic HTTP/3")
	}
	delete(m, "reality-opts")
	meta["same_address"] = true
	if len(cfEndpoints(m)) != 0 {
		t.Fatal("distinct authorities accepted for a single target")
	}
}

func TestXHTTPDualStackConnectFailure(t *testing.T) {
	previous := resolver.DefaultHosts
	defer func() { resolver.DefaultHosts = previous }()
	resolver.DefaultHosts = resolver.NewHosts(trie.New[resolver.HostValue]())
	ips := []netip.Addr{netip.MustParseAddr("192.0.2.10"), netip.MustParseAddr("2001:db8::10")}
	if err := resolver.DefaultHosts.Insert("edge.example", resolver.HostValue{IPs: ips}); err != nil {
		t.Fatal(err)
	}
	m := cfTransportFixture(443)
	opts := m["xhttp-opts"].(map[string]any)
	dl := opts["download-settings"].(map[string]any)
	m["server"], dl["server"] = "edge.example", "edge.example"
	dl["host"], dl["servername"], dl["path"] = opts["host"], m["servername"], opts["path"]
	meta := m["x-horizon-cf"].(map[string]any)
	meta["upload"], meta["download"], meta["same_address"] = false, false, true
	meta["auto_upload"], meta["auto_download"] = true, true
	factories := cfTransports(m)
	var calls []string
	tcp := func(ctx context.Context) (net.Conn, error) {
		calls = append(calls, "tcp "+xhttpDialAddress(ctx, ""))
		return nil, syscall.EHOSTUNREACH
	}
	udp := func(ctx context.Context, _ *quic.Config) (*quic.Conn, error) {
		addr := xhttpDialAddress(ctx, "")
		calls = append(calls, "udp "+addr)
		if addr == "192.0.2.10:443" {
			return nil, syscall.ENETUNREACH
		}
		return nil, context.Canceled
	}
	up := factories[0](tcp, nil, udp, []string{"h2"}, 0).(*cfTransport)
	down := factories[1](tcp, nil, udp, []string{"h2"}, 0).(*cfTransport)
	defer up.Close()
	defer down.Close()
	attempt := func(ctx context.Context, tr *cfTransport) {
		req, err := http.NewRequestWithContext(ctx, http.MethodGet, "https://edge.example/up/", nil)
		if err != nil {
			t.Fatal(err)
		}
		if _, err := tr.RoundTrip(req); err == nil {
			t.Fatal("unexpected network success")
		}
	}
	old := cfRequestContext(t.Context(), t.Context())
	attempt(old, down)
	attempt(old, up)
	fresh := cfRequestContext(t.Context(), t.Context())
	attempt(fresh, down)
	attempt(fresh, up)
	if got := strings.Join(calls, ","); got != "udp 192.0.2.10:443,tcp 192.0.2.10:443,udp 192.0.2.10:443,udp [2001:db8::10]:443,udp [2001:db8::10]:443" {
		t.Fatalf("address drift or stale pool: %s", got)
	}
}
