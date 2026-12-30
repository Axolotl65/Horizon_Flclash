package core

import (
	"context"
	"errors"
	"net"
	"net/netip"
	"runtime"
	"slices"
	"sync"
	"sync/atomic"
	"syscall"

	"github.com/metacubex/mihomo/component/resolver"
)

// An adapter and its protocol trials share the selected socket destination.
// A session retains that immutable selection even if a subsequent dial fails.
type xhttpAddress struct {
	mu      sync.Mutex
	current atomic.Pointer[xhttpTarget]
}

type xhttpTarget struct {
	network   uint64
	addresses []string
	index     int
}

type xhttpAddressKey struct{}

func xhttpDialAddress(ctx context.Context, original string) string {
	if target, ok := ctx.Value(xhttpAddressKey{}).(*xhttpTarget); ok && target != nil {
		return target.addresses[target.index]
	}
	return original
}

func (p *xhttpAddress) bind(ctx context.Context, e cfEndpoint, family string) (*xhttpTarget, error) {
	session, _ := ctx.Value(cfSessionKey{}).(*cfSession)
	p.mu.Lock()
	defer p.mu.Unlock()
	network := cfNetworkGeneration.Load()
	if session != nil {
		if session.network != network {
			return nil, errors.New("XHTTP network changed")
		}
		if session.target != nil {
			return session.target, nil
		}
	}
	target := p.current.Load()
	if target == nil || target.network != network {
		host, port, err := net.SplitHostPort(e.address)
		if err != nil {
			return nil, err
		}
		var ips []netip.Addr
		if ip, err := netip.ParseAddr(host); err == nil {
			ips = []netip.Addr{ip}
		} else if e.cf && runtime.GOOS == "darwin" {
			path, err := cfPhysicalPath(ctx)
			if err != nil {
				return nil, err
			}
			ips, err = path.lookup(ctx, host)
			if err != nil {
				return nil, err
			}
		} else {
			ctx = resolver.WithInitiator(ctx, resolver.InitiatorProxy)
			lookup := resolver.LookupIPWithResolver
			switch family {
			case "ipv4":
				lookup = resolver.LookupIPv4WithResolver
			case "ipv6":
				lookup = resolver.LookupIPv6WithResolver
			}
			ips, err = lookup(ctx, host, resolver.ProxyServerHostResolver)
			if err != nil {
				return nil, err
			}
		}
		var preferred, other []string
		for _, ip := range ips {
			ip = ip.Unmap()
			if e.cf && runtime.GOOS == "darwin" && !cfPublicIP(ip) || family == "ipv4" && !ip.Is4() || family == "ipv6" && !ip.Is6() {
				continue
			}
			addr := net.JoinHostPort(ip.String(), port)
			if ip.Is6() == (family == "ipv6-prefer") {
				preferred = append(preferred, addr)
			} else {
				other = append(other, addr)
			}
		}
		addresses := slices.Compact(append(preferred, other...))
		if len(addresses) == 0 || cfNetworkGeneration.Load() != network {
			return nil, errors.New("no eligible XHTTP address on current network")
		}
		target = &xhttpTarget{network: network, addresses: addresses}
		p.current.Store(target)
	}
	if session != nil {
		session.target = target
	}
	return target, nil
}

// Only a failed socket connect can change the address for future sessions.
// Concurrent failures from the previous target advance the selection once.
func (p *xhttpAddress) tcpFailed(target *xhttpTarget, err error) {
	if len(target.addresses) < 2 || target.network != cfNetworkGeneration.Load() {
		return
	}
	if !errors.Is(err, syscall.ENETUNREACH) && !errors.Is(err, syscall.EHOSTUNREACH) && !errors.Is(err, syscall.ECONNREFUSED) && !errors.Is(err, syscall.ETIMEDOUT) && !errors.Is(err, syscall.EAFNOSUPPORT) {
		return
	}
	next := *target
	next.index = (next.index + 1) % len(next.addresses)
	p.current.CompareAndSwap(target, &next)
}
