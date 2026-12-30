package core

import (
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
		b.runtime.alarmGeneration = b.generation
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
	network    uint64
	download   int
	until      time.Time
}

var cfDecisionID atomic.Uint64

type cfReviewParams struct {
	Name, Plan, URL   string
	Revision, Timeout int
	BodyBudget        *int64
	Confirm           uint64
}

func handleCfReview(p cfReviewParams) (cfQoSDecision, error) {
	r := runningCF(p.Name)
	if r == nil {
		return cfQoSDecision{}, errCfTrialPlan
	}
	meta, _ := r.definition["x-horizon-cf"].(map[string]any)
	if meta["plan"] != p.Plan || meta["revision"] != p.Revision || p.URL != "" && p.URL != cfTrialDownloadURL {
		return cfQoSDecision{}, errCfTrialPlan
	}
	if p.Confirm != 0 {
		return r.confirm(p.Confirm, time.Now())
	}
	return r.review(p, r.checkQoS)
}

func (r *cfRuntime) review(p cfReviewParams, check func(cfReviewParams, xhttpReviewPath, float64) (cfQoSCheck, error)) (cfQoSDecision, error) {
	d := cfQoSDecision{Action: "keep"}
	if p.BodyBudget == nil || *p.BodyBudget < 5*xhttpReviewBytes {
		return d, nil
	}
	meta, _ := r.definition["x-horizon-cf"].(map[string]any)
	if meta["split"] == true {
		d.download = 1
	}
	target := r.legs[d.download]
	if target == nil || !target.auto {
		return d, nil
	}
	r.mu.Lock()
	if r.reviewing || r.network != cfNetworkGeneration.Load() || time.Since(r.alarm) >= time.Minute {
		r.mu.Unlock()
		return d, nil
	}
	baseline := r.baseline
	d.network = r.network
	alarmGeneration := r.alarmGeneration
	r.alarm = time.Time{}
	r.pending = cfQoSDecision{}
	r.reviewing = true
	r.mu.Unlock()
	defer func() {
		r.mu.Lock()
		r.reviewing = false
		r.mu.Unlock()
	}()

	path := xhttpReviewPath{split: d.download == 1}
	for i, l := range r.legs {
		if l == nil {
			continue
		}
		s := l.snapshot()
		d.generation[i] = s.Generation
		if i == d.download {
			if s.Protocol != "h3" || s.Generation != alarmGeneration {
				return d, nil
			}
		} else {
			path.upload = s.Protocol
		}
	}
	result, err := check(p, path, baseline)
	d.Bytes = result.Bytes
	if err != nil || result.Action == "keep" || result.BudgetExhausted || !r.current(d) || runningCF(p.Name) != r {
		return d, err
	}
	d.ID = cfDecisionID.Add(1)
	d.Action = result.Action
	d.until = time.Now().Add(15 * time.Second)
	r.mu.Lock()
	r.pending = d
	r.mu.Unlock()
	return d, nil
}

func (r *cfRuntime) current(d cfQoSDecision) bool {
	if d.network != cfNetworkGeneration.Load() {
		return false
	}
	for i, l := range r.legs {
		if l != nil && l.snapshot().Generation != d.generation[i] {
			return false
		}
	}
	return true
}

func (r *cfRuntime) confirm(id uint64, now time.Time) (cfQoSDecision, error) {
	r.mu.Lock()
	defer r.mu.Unlock()
	d := r.pending
	if id == 0 || d.ID != id {
		return cfQoSDecision{}, errCfTrialPlan
	}
	r.pending = cfQoSDecision{}
	if !now.Before(d.until) || !r.current(d) {
		return cfQoSDecision{}, errCfTrialPlan
	}
	// The GET body supplies evidence for the download pool only. A shared
	// transport has just one pool, registered at index zero.
	l := r.legs[d.download]
	generation := d.generation[d.download]
	if d.Action == "rebuild_h3" && l.rebuildH3(generation) ||
		d.Action == "temporary_h2" && l.degradeQoS(generation) {
		return d, nil
	}
	return cfQoSDecision{}, errCfTrialPlan
}
