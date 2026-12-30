package core

import (
	"context"
	"crypto/x509"
	"errors"
	"net"
	"syscall"
	"testing"
	"time"

	"github.com/metacubex/http"
	"github.com/metacubex/http/httptest"
	"github.com/metacubex/quic-go"
	"github.com/metacubex/quic-go/http3"
)

func TestCfPolicyAttribution(t *testing.T) {
	for _, err := range []error{context.Canceled, context.DeadlineExceeded, errCFUnverifiedQUICRoute,
		&net.DNSError{Err: "timeout", IsTimeout: true}, errors.Join(errCFHandshakeTimeout, x509.UnknownAuthorityError{}),
		errors.Join(errCFUnverifiedQUICRoute, syscall.ECONNREFUSED)} {
		if cfQUICFailureReason(err) != "" {
			t.Errorf("misclassified %v", err)
		}
	}
	if cfQUICFailureReason(&quic.HandshakeTimeoutError{}) != "handshake-timeout" ||
		cfQUICFailureReason(&net.OpError{Net: "udp", Err: syscall.EPROTONOSUPPORT}) != "udp-unavailable" {
		t.Fatal("missing attributable dial errors")
	}
}

func TestCfPolicyRecovery(t *testing.T) {
	p := newCFPolicy(true, "h3")
	now := time.Now()
	for i := 1; i <= 3; i++ {
		retry, fallback := p.failed(p.begin(now, nil), "handshake-timeout", now)
		if retry != (i < 3) || fallback != (i == 3) {
			t.Fatalf("failure %d: retry %v, fallback %v", i, retry, fallback)
		}
	}
	for i, wait := range []time.Duration{5, 15, 30, 60, 60} {
		now = now.Add(wait * time.Minute)
		if p.snapshot().RetryAt != now || p.begin(now.Add(-time.Second), nil).protocol != "h2" {
			t.Fatal("wrong deadline")
		}
		probe := p.begin(now, nil)
		other := p.begin(now, nil)
		if !probe.probe || probe.protocol != "h3" || other.protocol != "h2" {
			t.Fatal("must allow a single passive probe")
		}
		p.connected(other, now)
		if i < 4 {
			p.failed(probe, "handshake-timeout", now)
			continue
		}
		probe.generation = p.connected(probe, now)
		p.response(probe, "XYZ")
		p.response(other, "OLD")
	}
	if s := p.snapshot(); s.Protocol != "h3" || s.Failures != 0 || !s.RetryAt.IsZero() || !s.BBR || s.Colo != "XYZ" {
		t.Fatalf("failed recovery: %+v", s)
	}
}

func TestCfPolicyStaleResults(t *testing.T) {
	p := newCFPolicy(true, "h3")
	now := time.Now()
	late := p.begin(now, nil)
	p.connected(p.begin(now, nil), now)
	if _, fallback := p.failed(late, "udp-unavailable", now); fallback {
		t.Fatal("late failure replaced newer success")
	}
	if !p.rebuildH3(late.generation) || p.degradeQoS(late.generation) {
		t.Fatal("stale QoS result accepted")
	}
	fresh := p.begin(now, nil)
	if !p.degradeQoS(fresh.generation) || p.begin(now, nil).protocol != "h2" {
		t.Fatal("QoS did not trigger temporary H2")
	}
	p.connected(fresh, now)
	if p.snapshot().Protocol != "h2" {
		t.Fatal("late completion overwrote H2")
	}
	cfNetworkGeneration.Add(1)
	if s := p.snapshot(); s.Protocol != "h3" || !s.RetryAt.IsZero() || !s.ConnectedAt.IsZero() {
		t.Fatal("network retained fallback")
	}
	for _, protocol := range []string{"h2", "h3"} {
		fixed := newCFPolicy(false, protocol)
		if fixed.degradeQoS(1) || fixed.rebuildH3(1) || fixed.begin(now, nil).protocol != protocol {
			t.Fatal("explicit protocol overridden")
		}
	}
}

// A packet-up writer keeps issuing POSTs after its first request completes.
// Rebuilding the pool must leave this writer on its original QUIC connection.
func TestCfPolicyRebuildLiveSession(t *testing.T) {
	server := httptest.NewTLSServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		w.Header().Set("X-Peer", r.RemoteAddr)
		w.WriteHeader(http.StatusNoContent)
	}))
	defer server.Close()
	udp, err := net.ListenPacket("udp4", server.Listener.Addr().String())
	if err != nil {
		t.Fatal(err)
	}
	defer udp.Close()
	h3 := http3.Server{TLSConfig: server.TLS.Clone(), Handler: server.Config.Handler}
	h3.TLSConfig.NextProtos = []string{"h3"}
	defer h3.Close()
	go h3.Serve(udp)
	tls := server.Client().Transport.(*http.Transport).TLSClientConfig.Clone()
	tls.NextProtos = []string{"h3"}
	tls.ServerName = "127.0.0.1"
	m := cfTransportFixture(443)
	m["x-horizon-cf"].(map[string]any)["transport"] = "auto"
	tr := cfTransports(m)[0](nil, nil, func(ctx context.Context, cfg *quic.Config) (*quic.Conn, error) {
		return quic.DialAddr(ctx, udp.LocalAddr().String(), tls, cfg)
	}, []string{"h2"}, time.Second).(*cfTransport)
	defer tr.Close()
	post := func(ctx context.Context) string {
		req, err := http.NewRequestWithContext(ctx, http.MethodPost, server.URL, nil)
		if err != nil {
			t.Fatal(err)
		}
		res, err := tr.RoundTrip(req)
		if err != nil {
			t.Fatal(err)
		}
		defer res.Body.Close()
		return res.Header.Get("X-Peer")
	}
	ctx, cancel := context.WithTimeout(t.Context(), 5*time.Second)
	defer cancel()
	old := cfRequestContext(ctx, ctx)
	first := post(old)
	if first == "" || !tr.policy.rebuildH3(tr.policy.snapshot().Generation) {
		t.Fatal("could not rebuild")
	}
	if post(cfRequestContext(ctx, ctx)) == first || post(old) != first {
		t.Fatal("pool change affected wrong session")
	}
}
