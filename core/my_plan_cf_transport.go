package core

import (
	"context"
	"errors"
	"io"
	"strconv"
	"sync/atomic"
	"syscall"
	"time"

	"github.com/metacubex/http"
	"github.com/metacubex/http/httptrace"
	"github.com/metacubex/mihomo/common/httputils"
	"github.com/metacubex/mihomo/transport/tuic/common"
	"github.com/metacubex/mihomo/transport/xhttp"
	"github.com/metacubex/quic-go"
)

type cfTransportEvent struct {
	Method, Protocol, Colo  string
	Status                  int
	Download, BBR, Fallback bool
}

type cfTraceKey struct{}

func withCFTransportTrace(ctx context.Context, observe func(cfTransportEvent)) context.Context {
	return context.WithValue(ctx, cfTraceKey{}, observe)
}

func cfRequestContext(parent, dial context.Context) context.Context {
	if observe, ok := dial.Value(cfTraceKey{}).(func(cfTransportEvent)); ok {
		return withCFTransportTrace(parent, observe)
	}
	return parent
}

type cfTransportFactory = func(xhttp.DialRawFunc, xhttp.WrapTLSFunc, xhttp.DialQUICFunc, []string, time.Duration) http.RoundTripper

func cfTransports(mapping map[string]any) [2]cfTransportFactory {
	factories := [2]cfTransportFactory{xhttp.NewTransport, xhttp.NewTransport}
	endpoints := cfEndpoints(mapping)
	for i, endpoint := range endpoints {
		if !endpoint.cf {
			continue
		}
		factories[i] = func(raw xhttp.DialRawFunc, tls xhttp.WrapTLSFunc, dial xhttp.DialQUICFunc, alpn []string, keep time.Duration) http.RoundTripper {
			t := &cfTransport{download: i == 1, shared: len(endpoints) == 1}
			if endpoint.auto {
				t.h2 = xhttp.NewTransport(raw, tls, nil, []string{"h2"}, keep)
				alpn = []string{"h3"}
			}
			t.primary = xhttp.NewTransport(raw, tls, func(ctx context.Context, cfg *quic.Config) (*quic.Conn, error) {
				if endpoint.auto {
					var cancel context.CancelFunc
					ctx = context.WithValue(ctx, cfQUICEndpointKey{}, endpoint)
					ctx, cancel = context.WithTimeout(ctx, 1500*time.Millisecond)
					defer cancel()
				}
				conn, err := dial(ctx, cfg)
				// Mihomo uses DialEarly. A resumed connection can return before
				// handshake confirmation, when no application data may be sent yet.
				if endpoint.auto && err == nil {
					select {
					case <-conn.HandshakeComplete():
					case <-conn.Context().Done():
						err = context.Cause(conn.Context())
					case <-ctx.Done():
						err = ctx.Err()
						_ = conn.CloseWithError(0, "")
					}
				}
				if err != nil {
					if endpoint.auto && cfQUICUnreachable(err) {
						return nil, errors.Join(errQUICUnavailable, err)
					}
					return nil, err
				}
				common.SetCongestionController(conn, "bbr", 32, "standard")
				if observe, ok := ctx.Value(cfTraceKey{}).(func(cfTransportEvent)); ok {
					observe(cfTransportEvent{Download: t.download, BBR: true, Protocol: "h3"})
				}
				return conn, nil
			}, alpn, keep)
			return t
		}
	}
	return factories
}

var errQUICUnavailable = errors.New("CF QUIC dial unavailable")

func cfQUICUnreachable(err error) bool {
	var timeout *quic.HandshakeTimeoutError
	return errors.Is(err, errCFUnverifiedQUICRoute) || errors.As(err, &timeout) ||
		errors.Is(err, context.DeadlineExceeded) || errors.Is(err, syscall.ECONNREFUSED) ||
		errors.Is(err, syscall.ENETUNREACH) || errors.Is(err, syscall.EHOSTUNREACH) ||
		errors.Is(err, syscall.ETIMEDOUT) || errors.Is(err, syscall.EACCES) ||
		errors.Is(err, syscall.EPROTONOSUPPORT) || errors.Is(err, syscall.EAFNOSUPPORT)
}

type cfTransport struct {
	primary, h2      http.RoundTripper
	download, shared bool
	useH2            atomic.Bool
}

func (t *cfTransport) Close() error {
	httputils.CloseTransport(t.primary)
	httputils.CloseTransport(t.h2)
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
	var res *http.Response
	var err error
	fallback := t.useH2.Load()
	if t.h2 == nil {
		res, err = t.primary.RoundTrip(req)
	} else if !fallback {
		body := &cfPendingBody{ReadCloser: req.Body}
		attempt := req.WithContext(httptrace.WithClientTrace(req.Context(), &httptrace.ClientTrace{
			GotConn: func(httptrace.GotConnInfo) { body.connected.Store(true) },
		}))
		if req.Body != nil {
			attempt.Body = body
		}
		res, err = t.primary.RoundTrip(attempt)
		if err != nil && !body.connected.Load() {
			if errors.Is(err, errQUICUnavailable) && req.Context().Err() == nil {
				fallback = true
				t.useH2.Store(true)
			} else if req.Body != nil {
				_ = req.Body.Close()
			}
		}
	}
	if fallback {
		res, err = t.h2.RoundTrip(req)
	}
	if observe, ok := req.Context().Value(cfTraceKey{}).(func(cfTransportEvent)); ok && res != nil {
		observe(cfTransportEvent{Method: req.Method, Status: res.StatusCode,
			Protocol: "h" + strconv.Itoa(res.ProtoMajor), Colo: parseCfRayColo(res.Header.Get("CF-Ray")),
			Download: t.download || t.shared && req.Method == http.MethodGet, Fallback: fallback})
	}
	return res, err
}
