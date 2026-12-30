package core

import (
	"context"
	"testing"
	"time"
)

func TestCfQoSComparison(t *testing.T) {
	const size = 36 << 10
	path := xhttpReviewPath{split: true, upload: "h3"}
	complete := func(proto string, body time.Duration) cfTrialSample {
		event := cfTransportEvent{Protocol: proto, Status: 200}
		return cfTrialSample{uploadTransport: cfTransportEvent{Protocol: "h3", Status: 200}, downloadTransport: event,
			downloadVerified: true, outcome: "complete", downloaded: size,
			bodyMbps: float64(size-4096) * 8 / 1e6 / body.Seconds(),
			first:    100 * time.Millisecond, delay: 100*time.Millisecond + body}
	}
	slow := complete("h3", 120*time.Millisecond)
	fast := complete("h3", 20*time.Millisecond)
	h2 := complete("h2", 20*time.Millisecond)
	closeSpeed := complete("h2", 50*time.Millisecond)
	failed := cfTrialSample{downloadUnavailable: true, err: context.DeadlineExceeded}
	uploadFailed := cfTrialSample{uploadUnavailable: true, err: context.DeadlineExceeded}
	partial := cfTrialSample{err: context.DeadlineExceeded, downloaded: 31}
	wrong := h2
	wrong.uploadTransport.Protocol = "h2"
	stalled := partial
	stalled.uploadTransport, stalled.downloadTransport, stalled.gap = slow.uploadTransport, slow.downloadTransport, cfBodyStall
	for _, tc := range []struct {
		name, want string
		samples    []cfTrialSample
	}{
		{"healthy", "keep", []cfTrialSample{fast}},
		{"live stalled", "rebuild_h3", []cfTrialSample{stalled, fast}},
		{"fresh recovered", "rebuild_h3", []cfTrialSample{slow, fast}},
		{"severe twice", "temporary_h2", []cfTrialSample{slow, slow, h2, slow, h2}},
		{"upload failure", "keep", []cfTrialSample{slow, uploadFailed}},
		{"unreachable twice", "temporary_h2", []cfTrialSample{slow, failed, h2, failed, h2}},
		{"inconsistent h3 failure", "keep", []cfTrialSample{slow, failed, h2, slow}},
		{"fresh timeout", "keep", []cfTrialSample{slow, partial}},
		{"incomplete h2", "keep", []cfTrialSample{slow, slow, h2, slow, partial}},
		{"different protocol", "keep", []cfTrialSample{slow, slow, h2, slow, wrong}},
		{"delta under five", "keep", []cfTrialSample{slow, slow, closeSpeed}},
		{"repeat recovered", "keep", []cfTrialSample{slow, slow, h2, fast}},
	} {
		t.Run(tc.name, func(t *testing.T) {
			i := 0
			var bytes int64
			wantKinds := []cfQoSTrial{"live", "h3", "h2", "h3", "h2"}
			r := runXHTTPReview(t.Context(), path, size, 5*size, 16, func(kind cfQoSTrial) cfTrialSample {
				if i >= len(tc.samples) || kind != wantKinds[i] {
					t.Fatalf("unexpected probe %s at %d", kind, i)
				}
				s := tc.samples[i]
				i++
				bytes += s.downloaded
				return s
			})
			if r.Action != tc.want || r.Requests != len(tc.samples) || len(r.Samples) != r.Requests || r.Bytes != bytes || r.BudgetExhausted {
				t.Fatalf("unexpected decision: %+v", r)
			}
		})
	}
}

func TestCfQoSBudget(t *testing.T) {
	const size = 4_000_000
	e := cfTransportEvent{Protocol: "h3", Status: 200}
	live := cfTrialSample{uploadTransport: e, downloadTransport: e, downloadVerified: true, outcome: "complete", downloaded: size, bodyMbps: 8, first: time.Second, delay: 5 * time.Second}
	for _, budget := range []int64{size - 1, 2*size - 1} {
		r := runXHTTPReview(t.Context(), xhttpReviewPath{}, size, budget, 50, func(kind cfQoSTrial) cfTrialSample {
			if kind != "live" {
				t.Fatal("spent beyond remaining body budget")
			}
			return live
		})
		if !r.BudgetExhausted || r.Action != "keep" || r.Bytes != budget/size*size {
			t.Fatalf("budget not enforced: %+v", r)
		}
	}
}
