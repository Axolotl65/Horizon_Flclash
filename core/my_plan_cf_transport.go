package core

import (
	"context"
	"errors"
	"io"
	"net"
	"strconv"
	"sync"
	"sync/atomic"
	"syscall"
	"time"

	"github.com/metacubex/http"
	"github.com/metacubex/http/httptrace"
	"github.com/metacubex/mihomo/common/httputils"
	"github.com/metacubex/mihomo/transport/tuic/common"
	"github.com/metacubex/mihomo/transport/xhttp"
	"github.com/metacubex/quic-go"
	"github.com/metacubex/quic-go/qlogwriter"
)

type cfTransportEvent struct {
	Method, Protocol, Colo               string
	Status                               int
	Download, BBR, Fallback, Unavailable bool
}

type cfTraceKey struct{}
type cfSessionKey struct{}
type cfSession struct {
	network uint64
	target  *xhttpTarget // guarded by the adapter address mutex
	legs    [2]atomic.Pointer[cfSessionLeg]
}

func withCFTransportTrace(ctx context.Context, observe func(cfTransportEvent)) context.Context {
	return context.WithValue(ctx, cfTraceKey{}, observe)
}

func cfRequestContext(parent, dial context.Context) context.Context {
	if observe, ok := dial.Value(cfTraceKey{}).(func(cfTransportEvent)); ok {
		parent = withCFTransportTrace(parent, observe)
	}
	return context.WithValue(parent, cfSessionKey{}, &cfSession{network: cfNetworkGeneration.Load()})
}

type cfTransportFactory = func(xhttp.DialRawFunc, xhttp.WrapTLSFunc, xhttp.DialQUICFunc, []string, time.Duration) http.RoundTripper

func cfTransports(mapping map[string]any) [2]cfTransportFactory {
	factories := [2]cfTransportFactory{xhttp.NewTransport, xhttp.NewTransport}
	endpoints := cfEndpoints(mapping)
	trial, _ := mapping["x-horizon-cf-trial"].(cfQoSTrial)
	var pin *xhttpAddress
	if len(endpoints) > 0 && endpoints[0].sameAddress {
		pin, _ = mapping["x-horizon-address"].(*xhttpAddress)
		if pin == nil {
			pin = new(xhttpAddress)
		}
		if r, ok := mapping["x-horizon-runtime"].(*cfRuntime); ok {
			r.address = pin
		}
	}
	family := cfText(mapping, "ip-version")
	for i, endpoint := range endpoints {
		if !endpoint.cf && !endpoint.auto && !endpoint.sameAddress {
			continue
		}
		protocol := "h2"
		if endpoint.quic {
			protocol = "h3"
		}
		if endpoint.auto && trial != "" {
			protocol = trial.protocol(i)
		}
		policy := newCFPolicy(endpoint.auto && trial == "", protocol)
		policy.pin = pin
		if trial == "" {
			registerCFPolicy(mapping, i, policy)
		}
		factories[i] = func(raw xhttp.DialRawFunc, tls xhttp.WrapTLSFunc, dial xhttp.DialQUICFunc, alpn []string, keep time.Duration) http.RoundTripper {
			t := &cfTransport{index: i, shared: len(endpoints) == 1, policy: policy, endpoint: endpoint, family: family}
			t.makeTransport = func(protocol string, target *xhttpTarget) http.RoundTripper {
				dialContext := func(ctx context.Context) context.Context {
					ctx = context.WithValue(ctx, cfQUICEndpointKey{}, endpoint)
					if target != nil {
						ctx = context.WithValue(ctx, xhttpAddressKey{}, target)
					}
					return ctx
				}
				protocols := alpn
				if endpoint.auto {
					protocols = []string{protocol}
				}
				return xhttp.NewTransport(func(ctx context.Context) (net.Conn, error) {
					conn, err := raw(dialContext(ctx))
					if err != nil && target != nil && trial == "" && protocol == "h2" && ctx.Err() == nil {
						pin.tcpFailed(target, err)
					}
					return conn, err
				}, tls, func(ctx context.Context, cfg *quic.Config) (*quic.Conn, error) {
					ctx = dialContext(ctx)
					var err error
					var conn *quic.Conn
					if endpoint.auto {
						conn, err = dialCFQUIC(ctx, cfg, dial)
					} else {
						conn, err = dial(ctx, cfg)
					}
					if err != nil {
						return nil, err
					}
					common.SetCongestionController(conn, "bbr", 32, "standard")
					if observe, ok := ctx.Value(cfTraceKey{}).(func(cfTransportEvent)); ok {
						observe(cfTransportEvent{Download: i == 1, BBR: true, Protocol: "h3"})
					}
					return conn, nil
				}, protocols, keep)
			}
			return t
		}
	}
	return factories
}

const cfHandshakeTimeout = 3 * time.Second

var errQUICUnavailable = errors.New("CF QUIC dial unavailable")
var errCFHandshakeTimeout = errors.New("CF QUIC handshake timeout")

// A shared HTTP/3 dial has one outcome, regardless of how many requests waited.
type cfQUICFailure struct {
	error
	reason          string
	once            sync.Once
	retry, fallback bool
}

func (e *cfQUICFailure) Unwrap() error { return e.error }

func dialCFQUIC(parent context.Context, cfg *quic.Config, dial xhttp.DialQUICFunc) (*quic.Conn, error) {
	ctx, cancel := context.WithCancelCause(parent)
	defer cancel(nil)
	// DNS resolution and physical address verification precede the QUIC
	// transport. Only the first actual handshake starts this dial's timer.
	cfg = cfg.Clone()
	var start sync.Once
	cfg.Tracer = func(context.Context, bool, quic.ConnectionID) qlogwriter.Trace {
		start.Do(func() {
			timer := time.AfterFunc(cfHandshakeTimeout, func() { cancel(errCFHandshakeTimeout) })
			context.AfterFunc(ctx, func() { timer.Stop() })
		})
		return nil
	}
	conn, err := dial(ctx, cfg)
	if err == nil {
		// DialEarly may return before a resumed handshake is confirmed.
		select {
		case <-conn.HandshakeComplete():
			return conn, nil
		case <-conn.Context().Done():
			err = context.Cause(conn.Context())
		case <-ctx.Done():
			err = context.Cause(ctx)
			_ = conn.CloseWithError(0, "")
		}
	}
	if reason := cfQUICFailureReason(err); parent.Err() == nil && reason != "" {
		return nil, &cfQUICFailure{error: errors.Join(errQUICUnavailable, err), reason: reason}
	}
	return nil, err
}

// Mihomo joins errors from candidate addresses. A failed certificate or
// unverified route on either address vetoes a cross-protocol retry.
func cfQUICFailureReason(err error) string {
	switch e := err.(type) {
	case interface{ Unwrap() []error }:
		reason := "udp-unavailable"
		for _, cause := range e.Unwrap() {
			switch cfQUICFailureReason(cause) {
			case "":
				return ""
			case "handshake-timeout":
				reason = "handshake-timeout"
			}
		}
		return reason
	case *net.DNSError:
		return ""
	case *net.OpError:
		if e.Net != "udp" && e.Net != "udp4" && e.Net != "udp6" {
			return ""
		}
		return cfQUICFailureReason(e.Err)
	case *quic.HandshakeTimeoutError:
		return "handshake-timeout"
	case interface{ Unwrap() error }:
		return cfQUICFailureReason(e.Unwrap())
	}
	switch err {
	case errCFHandshakeTimeout:
		return "handshake-timeout"
	case syscall.ECONNREFUSED, syscall.ENETUNREACH, syscall.EHOSTUNREACH, syscall.EACCES, syscall.EPROTONOSUPPORT, syscall.EAFNOSUPPORT:
		return "udp-unavailable"
	}
	return ""
}

type cfTransport struct {
	index         int
	shared        bool
	policy        *cfTransportPolicy
	endpoint      cfEndpoint
	family        string
	makeTransport func(string, *xhttpTarget) http.RoundTripper
	mu            sync.Mutex
	pools         map[string]*cfPool
}

type cfPool struct {
	http.RoundTripper
	generation uint64
	target     *xhttpTarget
	users      int
}

type cfSessionLeg struct {
	pool    *cfPool
	attempt cfAttempt
}

// A new generation gets a fresh connection pool. The previous pool remains
// usable until its last XHTTP session releases it, including packet-up POSTs.
func (t *cfTransport) acquire(a cfAttempt, target *xhttpTarget) *cfPool {
	t.mu.Lock()
	defer t.mu.Unlock()
	if t.pools == nil {
		t.pools = make(map[string]*cfPool)
	}
	generation := a.generation
	if a.probe {
		generation++
	}
	pool := t.pools[a.protocol]
	if pool == nil || pool.generation != generation || pool.target != target {
		next := &cfPool{RoundTripper: t.makeTransport(a.protocol, target), generation: generation, target: target}
		if generation != 0 && (pool == nil || pool.generation <= generation) {
			t.pools[a.protocol] = next
			if pool != nil && pool.users == 0 {
				httputils.CloseTransport(pool.RoundTripper)
			}
		}
		pool = next
	}
	pool.users++
	return pool
}

func (t *cfTransport) release(leg *cfSessionLeg) {
	t.mu.Lock()
	leg.pool.users--
	closePool := leg.pool.users == 0 && t.pools[leg.attempt.protocol] != leg.pool
	t.mu.Unlock()
	if closePool {
		httputils.CloseTransport(leg.pool.RoundTripper)
	}
}

func (t *cfTransport) Close() error {
	t.mu.Lock()
	defer t.mu.Unlock()
	for _, pool := range t.pools {
		httputils.CloseTransport(pool.RoundTripper)
	}
	return nil
}

// HTTP/3 closes the body even on a failed dial. Hold it until GotConn,
// after which even an apparently retryable error cannot change protocols.
type cfPendingBody struct {
	io.ReadCloser
	connected atomic.Bool
}

func (b *cfPendingBody) Close() error {
	if b.connected.Load() {
		return b.ReadCloser.Close()
	}
	return nil
}

func (t *cfTransport) RoundTrip(req *http.Request) (*http.Response, error) {
	ctx := req.Context()
	observe, _ := ctx.Value(cfTraceKey{}).(func(cfTransportEvent))
	download := t.index == 1 || t.shared && req.Method == http.MethodGet
	var slot *atomic.Pointer[cfSessionLeg]
	if sessions, ok := ctx.Value(cfSessionKey{}).(*cfSession); ok {
		slot = &sessions.legs[t.index]
	}
	for {
		var leg *cfSessionLeg
		if slot != nil {
			leg = slot.Load()
		}
		var res *http.Response
		var err error
		if leg != nil {
			res, err = leg.pool.RoundTrip(req)
		} else {
			var target *xhttpTarget
			if t.policy.pin != nil {
				target, err = t.policy.pin.bind(ctx, t.endpoint, t.family)
				if err != nil {
					if req.Body != nil {
						_ = req.Body.Close()
					}
					return nil, err
				}
			}
			a := t.policy.begin(time.Now(), target)
			leg = &cfSessionLeg{pool: t.acquire(a, target), attempt: a}
			body := &cfPendingBody{ReadCloser: req.Body}
			attempt := req.WithContext(httptrace.WithClientTrace(ctx, &httptrace.ClientTrace{
				GotConn: func(httptrace.GotConnInfo) {
					if !body.connected.CompareAndSwap(false, true) {
						return
					}
					leg.attempt.generation = t.policy.connected(a, time.Now())
					if slot != nil {
						slot.Store(leg)
						context.AfterFunc(ctx, func() { t.release(leg) })
					}
				},
			}))
			if req.Body != nil {
				attempt.Body = body
			}
			res, err = leg.pool.RoundTrip(attempt)
			if !body.connected.Load() || slot == nil {
				t.release(leg)
			}
			if err != nil && !body.connected.Load() {
				var failure *cfQUICFailure
				if ctx.Err() == nil && errors.As(err, &failure) {
					if observe != nil {
						observe(cfTransportEvent{Download: download, Protocol: "h3", Unavailable: true})
					}
					failure.once.Do(func() {
						failure.retry, failure.fallback = t.policy.failed(a, failure.reason, time.Now())
					})
					if failure.fallback {
						continue
					}
					if deadline, ok := ctx.Deadline(); failure.retry && (!ok || time.Until(deadline) >= cfHandshakeTimeout) {
						continue
					}
				} else if a.probe || a.protocol == "h3" && ctx.Err() == nil {
					t.policy.failed(a, "", time.Now())
				}
				if req.Body != nil {
					_ = req.Body.Close()
				}
			}
		}
		if res != nil {
			colo := parseCfRayColo(res.Header.Get("CF-Ray"))
			t.policy.response(leg.attempt, colo)
			if download && observe == nil && t.policy.auto && t.policy.runtime != nil && leg.attempt.protocol == "h3" && res.StatusCode == 200 && res.Body != nil {
				res.Body = &cfFlowReader{ReadCloser: res.Body, runtime: t.policy.runtime, policy: t.policy, generation: leg.attempt.generation, network: cfNetworkGeneration.Load()}
			}
			if observe != nil {
				observe(cfTransportEvent{Method: req.Method, Status: res.StatusCode,
					Protocol: "h" + strconv.Itoa(res.ProtoMajor), Colo: colo,
					Download: download, Fallback: t.policy.auto && leg.attempt.protocol == "h2"})
			}
		}
		return res, err
	}
}
