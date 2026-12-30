package core

import (
	"context"
	"errors"
	"maps"
	"time"

	C "github.com/metacubex/mihomo/constant"
)

// Only in-process trial adapters can pin the protocol on automatic CF legs.
type cfQoSTrial string

type cfQoSObservation struct {
	cfTrialObservation
	Kind cfQoSTrial `json:"kind"`
	Mbps float64    `json:"mbps,omitempty"`
}

type cfQoSCheck struct {
	Action          string             `json:"action"`
	Requests        int                `json:"requests"`
	Bytes           int64              `json:"bytes"`
	BudgetExhausted bool               `json:"budgetExhausted,omitempty"`
	Samples         []cfQoSObservation `json:"samples"`
}

func checkCfQoS(ctx context.Context, p cfCandidateParams, current C.Proxy, baselineMbps float64) (cfQoSCheck, error) {
	if !cfTimingEnabled || current == nil || lookupProxy(p.Name) != current || p.URL != "" && p.URL != cfTrialDownloadURL {
		return cfQoSCheck{}, errCfTrialPlan
	}
	running, err := handleGetProxyDefinition(NameParams{Name: p.Name})
	if err != nil {
		return cfQoSCheck{}, errCfTrialPlan
	}
	meta, _ := running["x-horizon-cf"].(map[string]any)
	endpoints := cfEndpoints(running)
	if meta["plan"] != p.Plan || meta["revision"] != p.Revision || len(endpoints) == 0 || !endpoints[0].auto && !endpoints[len(endpoints)-1].auto {
		return cfQoSCheck{}, errCfTrialPlan
	}
	if p.BodyBudget == nil {
		return cfQoSCheck{Action: "keep", BudgetExhausted: true}, nil
	}
	const size int64 = 36 << 10
	budget := min(30*time.Second, timeoutFromMillis(int64(p.Timeout), defaultDelayTestTimeout))
	ctx, cancel := context.WithTimeout(ctx, budget)
	defer cancel()
	network := cfNetworkGeneration.Load()
	target := cfTrialTarget{url: cfTrialDownloadURL, downloadBytes: size}
	result := runCfQoS(ctx, endpoints, size, *p.BodyBudget, baselineMbps, func(kind cfQoSTrial) cfTrialSample {
		if cfNetworkGeneration.Load() != network || lookupProxy(p.Name) != current {
			cancel()
			return cfTrialSample{err: errCfTrialPlan}
		}
		probe, stop := context.WithTimeout(ctx, budget/3)
		defer stop()
		if kind == "live" {
			return target.measureProxy(probe, current)
		}
		m := maps.Clone(running)
		delete(m, "x-horizon-runtime")
		m["x-horizon-cf-trial"] = kind
		proxy, err := cfTrialProxy(m, current)
		if err != nil {
			return cfTrialSample{err: err}
		}
		defer proxy.Close()
		return target.measureProxy(probe, proxy)
	})
	if cfNetworkGeneration.Load() != network || lookupProxy(p.Name) != current {
		result.Action = "keep"
		return result, errCfTrialPlan
	}
	return result, nil
}

// A failed request has no speed. Only a confirmed QUIC dial failure can
// stand in for an unavailable H3 path during a protocol comparison.
type cfQoSReading struct {
	mbps                float64
	elapsed             time.Duration
	severe, unavailable bool
}

func cfQoSRead(s cfTrialSample, endpoints []cfEndpoint, protocol string, size int64, baseline float64) cfQoSReading {
	if s.err != nil && s.downloaded == 0 && (s.quicUnavailable || errors.Is(s.err, errQUICUnavailable)) {
		return cfQoSReading{severe: true, unavailable: true}
	}
	valid := func(e cfTransportEvent) bool {
		return e.Protocol == protocol && !e.Fallback && e.Status >= 200 && e.Status < 300
	}
	if endpoints[0].auto && !valid(s.uploadTransport) || endpoints[len(endpoints)-1].auto && !valid(s.downloadTransport) {
		return cfQoSReading{}
	}
	r := cfQoSReading{elapsed: s.delay, severe: s.gap >= cfBodyStall}
	// A complete but stalled H3 body is still measurable as the slow side
	// of a comparison. It must not become a baseline or a winning sample.
	if s.downloaded != size || s.bodyMbps <= 0 ||
		!(s.outcome == "stalled" || s.downloadVerified && s.err == nil) {
		return r
	}
	r.mbps = s.bodyMbps
	r.severe = r.severe || protocol == "h3" && r.mbps < baseline/5
	return r
}

func runCfQoS(ctx context.Context, endpoints []cfEndpoint, size, remaining int64, baseline float64, measure func(cfQoSTrial) cfTrialSample) (result cfQoSCheck) {
	result.Action = "keep"
	take := func(kind cfQoSTrial) cfQoSReading {
		if ctx.Err() != nil || remaining-result.Bytes < size {
			result.BudgetExhausted = true
			return cfQoSReading{}
		}
		started := time.Now().UTC()
		s := measure(kind)
		s.startedAt = started
		o := cfQoSObservation{Kind: kind, cfTrialObservation: s.observation(ctx, cfTrialPair{})}
		o.TargetBytes, o.Original, o.Previous = size, false, kind == "live"
		protocol := "h3"
		if kind == "h2" {
			protocol = "h2"
		}
		r := cfQoSRead(s, endpoints, protocol, size, baseline)
		if s.downloadVerified {
			o.Mbps = r.mbps
		}
		if r.unavailable {
			o.Outcome = "quic_unavailable"
		}
		result.Samples = append(result.Samples, o)
		result.Requests++
		result.Bytes += s.downloaded
		if ctx.Err() != nil {
			result.BudgetExhausted = true
			return cfQoSReading{}
		}
		return r
	}
	live := take("live")
	if !live.severe {
		return
	}
	h3 := take("h3")
	if !h3.severe {
		if h3.mbps > 0 && (live.mbps == 0 || h3.mbps >= 2*live.mbps && h3.elapsed < live.elapsed) {
			result.Action = "rebuild_h3"
		}
		return
	}
	// Keep both pairs independent. Stop as soon as either one cannot
	// justify a downgrade, including partial bodies or unknown protocols.
	for round := range 2 {
		if round == 1 {
			repeat := take("h3")
			if h3.unavailable != repeat.unavailable {
				return
			}
			h3 = repeat
		}
		if !h3.severe || !h3.unavailable && h3.mbps == 0 {
			return
		}
		h2 := take("h2")
		if h2.mbps == 0 || h2.severe || !h3.unavailable &&
			(h2.elapsed >= h3.elapsed || h2.mbps < 2*h3.mbps || h2.mbps < h3.mbps+5) {
			return
		}
	}
	result.Action = "temporary_h2"
	return
}
