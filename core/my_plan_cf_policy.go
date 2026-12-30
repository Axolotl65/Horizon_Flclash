package core

import (
	"sync"
	"sync/atomic"
	"time"
)

var cfNetworkGeneration atomic.Uint64

type cfPolicySnapshot struct {
	Protocol, Reason, Colo string
	Failures               int
	RetryAt, ConnectedAt   time.Time
	Generation             uint64
	BBR                    bool
}

// Each adapter owns one policy per managed leg, even when Mihomo creates
// a fresh transport for every tunnel or pools transports across tunnels.
type cfTransportPolicy struct {
	mu                  sync.Mutex
	runtime             *cfRuntime
	pin                 *xhttpAddress
	target              *xhttpTarget
	auto                bool
	initial             string
	network, next, last uint64
	state               cfPolicySnapshot
	backoff             int
	probing             bool
}

func newCFPolicy(auto bool, protocol string) *cfTransportPolicy {
	return &cfTransportPolicy{auto: auto, initial: protocol, network: cfNetworkGeneration.Load(),
		state: cfPolicySnapshot{Protocol: protocol, Generation: 1}}
}

func (p *cfTransportPolicy) lock() {
	p.mu.Lock()
	var target *xhttpTarget
	if p.pin != nil {
		target = p.pin.current.Load()
	}
	if network := cfNetworkGeneration.Load(); network != p.network || target != p.target {
		p.network, p.target = network, target
		p.reset("")
	}
}

func (p *cfTransportPolicy) reset(reason string) {
	p.state = cfPolicySnapshot{Protocol: p.initial, Reason: reason, Generation: p.state.Generation + 1}
	p.backoff, p.probing = 0, false
}

func (p *cfTransportPolicy) snapshot() cfPolicySnapshot {
	p.lock()
	defer p.mu.Unlock()
	return p.state
}

func (p *cfTransportPolicy) rebuildH3(generation uint64) bool {
	p.lock()
	defer p.mu.Unlock()
	if !p.auto || generation != p.state.Generation || p.state.Protocol != "h3" {
		return false
	}
	p.reset("rebuild-h3")
	return true
}

func (p *cfTransportPolicy) degradeQoS(generation uint64) bool {
	p.lock()
	defer p.mu.Unlock()
	if !p.auto || generation != p.state.Generation || p.state.Protocol != "h3" {
		return false
	}
	p.fallback("severe-qos", time.Now())
	return true
}

func (p *cfTransportPolicy) fallback(reason string, now time.Time) {
	waits := [...]time.Duration{5, 15, 30, 60}
	p.state = cfPolicySnapshot{Protocol: "h2", Reason: reason, Generation: p.state.Generation + 1,
		Failures: p.state.Failures, RetryAt: now.Add(waits[p.backoff] * time.Minute)}
	p.backoff = min(p.backoff+1, len(waits)-1)
	p.probing = false
}

type cfAttempt struct {
	generation, sequence uint64
	protocol             string
	probe                bool
}

func (p *cfTransportPolicy) begin(now time.Time, target *xhttpTarget) cfAttempt {
	p.lock()
	defer p.mu.Unlock()
	// A late leg of an old session uses a private pool and cannot report
	// results against the new target.
	if target != p.target {
		return cfAttempt{protocol: p.initial}
	}
	p.next++
	a := cfAttempt{generation: p.state.Generation, sequence: p.next, protocol: p.state.Protocol}
	if !p.probing && !p.state.RetryAt.IsZero() && !now.Before(p.state.RetryAt) {
		p.probing, a.probe, a.protocol = true, true, "h3"
	}
	return a
}

// The caller may retry only a pre-connection QUIC failure. In-flight
// connections from an older network or policy cannot roll the state back.
func (p *cfTransportPolicy) failed(a cfAttempt, reason string, now time.Time) (retry, fallback bool) {
	p.lock()
	defer p.mu.Unlock()
	if !p.auto || a.generation != p.state.Generation || !a.probe && a.sequence <= p.last {
		return false, false
	}
	if a.probe {
		p.probing = false
	}
	if reason == "" {
		if !a.probe {
			p.last, p.state.Failures = a.sequence, 0
		}
		return false, false
	}
	p.last = a.sequence
	p.state.Failures++
	if !a.probe && reason == "handshake-timeout" && p.state.Failures < 3 {
		return true, false
	}
	p.fallback(reason, now)
	return false, true
}

func (p *cfTransportPolicy) connected(a cfAttempt, now time.Time) uint64 {
	p.lock()
	defer p.mu.Unlock()
	if a.generation != p.state.Generation || !a.probe && a.sequence <= p.last {
		return a.generation
	}
	if a.probe {
		p.reset("")
	}
	p.last = a.sequence
	if a.protocol == "h3" {
		p.state.Failures = 0
	}
	p.state.ConnectedAt, p.state.BBR = now, a.protocol == "h3"
	return p.state.Generation
}

func (p *cfTransportPolicy) response(a cfAttempt, colo string) {
	p.lock()
	defer p.mu.Unlock()
	if colo != "" && a.generation == p.state.Generation && a.sequence == p.last {
		p.state.Colo = colo
	}
}
