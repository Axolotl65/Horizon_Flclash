package core

import (
	"context"
	"io"
	"sync/atomic"
	"time"
)

// A tunnel is opaque: quiet periods may be application pauses. Count only
// blocked reads within a busy transfer, and require independent HTTPS trials
// before changing policy. No per-destination data leaves the stream.
type cfFlowReader struct {
	io.ReadCloser
	runtime                  *cfRuntime
	policy                   *cfTransportPolicy
	generation               uint64
	network                  uint64
	last, start, stallsSince time.Time
	bytes                    int
	stalls, slow             int
	baseline                 float64
}

func (b *cfFlowReader) Read(buf []byte) (int, error) {
	start := time.Now()
	n, err := b.ReadCloser.Read(buf)
	if n > 0 {
		b.observe(start, time.Now(), n)
	}
	return n, err
}

func (b *cfFlowReader) observe(start, now time.Time, n int) {
	if b.network != cfNetworkGeneration.Load() {
		return
	}
	elapsed := now.Sub(start)
	if b.last.IsZero() || start.Sub(b.last) > time.Second || elapsed > 30*time.Second {
		b.start = now
		b.bytes, b.slow, b.stalls = 0, 0, 0
		b.last = now
		return
	}
	b.last = now
	b.bytes += n
	if elapsed >= 3*time.Second && b.bytes >= 64<<10 {
		if now.Sub(b.stallsSince) > 30*time.Second {
			b.stallsSince = now
			b.stalls = 0
		}
		b.stalls++
	}
	if dt := now.Sub(b.start); dt >= 5*time.Second {
		rate := float64(b.bytes) * 8 / dt.Seconds() / 1e6
		if b.bytes < 64<<10 || dt > 10*time.Second {
			b.slow = 0
		} else if b.baseline > 0 && rate < b.baseline/5 {
			b.slow++
		} else {
			b.slow = 0
			if b.baseline == 0 {
				b.baseline = rate
			} else {
				b.baseline = .75*b.baseline + .25*rate
			}
		}
		b.bytes = 0
		b.start = now
	}
	if b.stalls >= 3 || b.slow >= 4 {
		if b.policy.snapshot().Generation != b.generation {
			return
		}
		b.runtime.mu.Lock()
		b.runtime.alarm = now
		b.runtime.baseline = b.baseline
		b.runtime.network = b.network
		b.runtime.mu.Unlock()
		b.stalls, b.slow = 0, 0
	}
}

func (r *cfRuntime) degraded(now time.Time) bool {
	r.mu.Lock()
	defer r.mu.Unlock()
	return r.network == cfNetworkGeneration.Load() && now.Sub(r.alarm) < time.Minute
}

// The host owns foreground, profile, cooldown and traffic-budget checks.
// Do not apply an asynchronous measurement until the host reconfirms them.
type cfQoSDecision struct {
	ID         uint64 `json:"id,omitempty"`
	Action     string `json:"action"`
	Bytes      int64  `json:"bytes"`
	generation [2]uint64
	until      time.Time
}

var cfDecisionID atomic.Uint64

type cfReviewParams struct {
	cfCandidateParams
	Confirm uint64
}

func handleCfReview(p cfReviewParams) (cfQoSDecision, error) {
	r := runningCF(p.Name)
	if r == nil {
		return cfQoSDecision{}, errCfTrialPlan
	}
	if p.Confirm != 0 {
		return r.confirm(p.Confirm, time.Now())
	}
	d := cfQoSDecision{Action: "keep"}
	if p.BodyBudget == nil || *p.BodyBudget < 180<<10 {
		return d, nil
	}
	r.mu.Lock()
	if r.network != cfNetworkGeneration.Load() || time.Since(r.alarm) >= time.Minute {
		r.mu.Unlock()
		return d, nil
	}
	baseline := r.baseline
	epoch := r.network
	r.alarm = time.Time{}
	r.mu.Unlock()
	for i, l := range r.legs {
		if l == nil {
			continue
		}
		s := l.snapshot()
		if !l.auto || s.Protocol != "h3" {
			return d, nil
		}
		d.generation[i] = s.Generation
	}
	*p.BodyBudget = 180 << 10
	result, err := checkCfQoS(context.Background(), p.cfCandidateParams, r.proxy, baseline)
	if err != nil {
		return d, err
	}
	d.Bytes = result.Bytes
	if result.Action == "keep" || result.BudgetExhausted || epoch != cfNetworkGeneration.Load() || runningCF(p.Name) != r {
		return d, nil
	}
	d.ID = cfDecisionID.Add(1)
	d.Action = result.Action
	d.until = time.Now().Add(15 * time.Second)
	r.mu.Lock()
	r.pending = d
	r.mu.Unlock()
	return d, nil
}

func (r *cfRuntime) confirm(id uint64, now time.Time) (cfQoSDecision, error) {
	r.mu.Lock()
	defer r.mu.Unlock()
	d := r.pending
	if id == 0 || d.ID != id || !now.Before(d.until) {
		return cfQoSDecision{}, errCfTrialPlan
	}
	r.pending = cfQoSDecision{}
	for i, l := range r.legs {
		if l != nil && l.snapshot().Generation != d.generation[i] {
			return cfQoSDecision{}, errCfTrialPlan
		}
	}
	for i, l := range r.legs {
		if l == nil {
			continue
		}
		switch d.Action {
		case "rebuild_h3":
			if !l.rebuildH3(d.generation[i]) {
				return cfQoSDecision{}, errCfTrialPlan
			}
		case "temporary_h2":
			if !l.degradeQoS(d.generation[i]) {
				return cfQoSDecision{}, errCfTrialPlan
			}
		}
	}
	return d, nil
}
