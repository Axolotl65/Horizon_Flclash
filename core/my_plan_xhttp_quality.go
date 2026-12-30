package core

import (
	"context"
	"strings"
	"time"
)

const xhttpReviewBytes int64 = 36 << 10

// Only in-process trial adapters can pin automatic transports.
type cfQoSTrial string

type xhttpReviewPath struct {
	split  bool
	upload string // empty for an unmanaged upload
}

func (path xhttpReviewPath) trial(kind cfQoSTrial) cfQoSTrial {
	if path.split && path.upload != "" {
		return cfQoSTrial(path.upload + "/" + string(kind))
	}
	return kind
}

func (trial cfQoSTrial) protocol(i int) string {
	up, down, split := strings.Cut(string(trial), "/")
	if split && i == 1 {
		return down
	}
	return up
}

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

// A failed request has no speed. Only a confirmed QUIC dial failure can
// stand in for an unavailable H3 path during a protocol comparison.
type xhttpReading struct {
	mbps                float64
	elapsed             time.Duration
	severe, unavailable bool
}

func readXHTTPTrial(s cfTrialSample, path xhttpReviewPath, protocol string, size int64, baseline float64) xhttpReading {
	if path.split && s.uploadUnavailable {
		return xhttpReading{}
	}
	if protocol == "h3" && s.err != nil && s.downloaded == 0 && (s.downloadUnavailable || !path.split && s.uploadUnavailable) {
		return xhttpReading{severe: true, unavailable: true}
	}
	valid := func(e cfTransportEvent, want string) bool {
		return e.Protocol == want && e.Status >= 200 && e.Status < 300
	}
	upload := protocol
	if path.split {
		upload = path.upload
	}
	if upload != "" && !valid(s.uploadTransport, upload) || !valid(s.downloadTransport, protocol) || s.downloadTransport.Fallback {
		return xhttpReading{}
	}
	r := xhttpReading{elapsed: s.delay, severe: s.gap >= cfBodyStall}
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

func runXHTTPReview(ctx context.Context, path xhttpReviewPath, size, remaining int64, baseline float64, measure func(cfQoSTrial) cfTrialSample) (result cfQoSCheck) {
	result.Action = "keep"
	take := func(kind cfQoSTrial) xhttpReading {
		if ctx.Err() != nil || remaining-result.Bytes < size {
			result.BudgetExhausted = true
			return xhttpReading{}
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
		r := readXHTTPTrial(s, path, protocol, size, baseline)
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
			return xhttpReading{}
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
