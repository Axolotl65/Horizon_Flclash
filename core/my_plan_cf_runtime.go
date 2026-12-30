package core

import (
	"maps"
	"sync"
	"sync/atomic"
	"time"

	C "github.com/metacubex/mihomo/constant"
)

// A typed, process-local marker ties only the applied adapter to its policies.
// Parsed subscriptions and temporary candidate adapters cannot register here.
type cfRuntime struct {
	proxy           C.Proxy
	address         *xhttpAddress
	definition      map[string]any
	alarmGeneration uint64
	reviewing       bool
	legs            [2]*cfTransportPolicy
	mu              sync.Mutex
	alarm           time.Time
	baseline        float64
	network         uint64
	pending         cfQoSDecision
}

var cfRuntimes atomic.Pointer[map[string]*cfRuntime]

func registerCFPolicy(m map[string]any, index int, policy *cfTransportPolicy) {
	if r, ok := m["x-horizon-runtime"].(*cfRuntime); ok {
		if r.definition == nil {
			// Keep the applied definition. The profile file can already contain
			// the next revision while this adapter is still serving connections.
			r.definition = maps.Clone(m)
			delete(r.definition, "x-horizon-runtime")
		}
		r.legs[index] = policy
		policy.runtime = r
	}
}

func runningCF(name string) *cfRuntime {
	if v := cfRuntimes.Load(); v != nil {
		if r := (*v)[name]; r != nil && r.proxy != nil && lookupProxy(name) == r.proxy {
			return r
		}
	}
	return nil
}

func handleCfTransportStatus(p NameParams) (map[string]any, error) {
	out := map[string]any{}
	if r := runningCF(p.Name); r != nil {
		for i, l := range r.legs {
			if l == nil {
				continue
			}
			s := l.snapshot()
			d := map[string]any{"reason": s.Reason}
			if !s.ConnectedAt.IsZero() {
				d["protocol"] = s.Protocol
				d["ageSeconds"] = max(0, int(time.Since(s.ConnectedAt).Seconds()))
				d["colo"] = s.Colo
				d["bbr"] = s.BBR
			}
			if !s.RetryAt.IsZero() {
				d["retrySeconds"] = max(0, int(time.Until(s.RetryAt).Seconds()))
			}
			out[[2]string{"upload", "download"}[i]] = d
		}
	}
	return out, nil
}
