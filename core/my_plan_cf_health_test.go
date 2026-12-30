package core

import (
	"testing"
	"time"

	"github.com/metacubex/mihomo/config"
	"github.com/metacubex/mihomo/tunnel"
)

func TestCfRuntimeRegistration(t *testing.T) {
	if !cfTimingEnabled {
		t.Skip("requires dialoverlay")
	}
	defer cfRuntimes.Store(cfRuntimes.Load())
	defer tunnel.UpdateProxies(tunnel.Proxies(), tunnel.Providers())
	raw := config.DefaultRawConfig()
	m := cfTransportFixture(443)
	m["x-horizon-cf"].(map[string]any)["transport"] = "auto"
	raw.Proxy = []map[string]any{m}
	cfg, err := parseCfConfig(raw)
	if err != nil {
		t.Fatal(err)
	}
	defer cfg.Proxies["test"].Close()
	tunnel.UpdateProxies(cfg.Proxies, cfg.Providers)
	r := runningCF("test")
	if r == nil || r.legs[0] == nil || r.legs[1] == nil || m["x-horizon-runtime"] != nil {
		t.Fatal("lost adapter policy or leaked runtime pointer")
	}
	now := time.Now()
	for _, leg := range r.legs {
		a := leg.begin(now, nil)
		if !leg.auto || a.protocol != "h3" || leg.runtime != r {
			t.Fatal("missing automatic policy")
		}
		leg.connected(a, now)
		leg.response(a, "HKG")
	}
	status, err := handleCfTransportStatus(NameParams{Name: "test"})
	if err != nil || len(status) != 2 || status["download"].(map[string]any)["colo"] != "HKG" {
		t.Fatal("missing runtime status")
	}
	r.pending = cfQoSDecision{ID: 7, download: 1, network: cfNetworkGeneration.Load(), Action: "temporary_h2", generation: [2]uint64{1, 1}, until: now.Add(time.Minute)}
	if _, err = r.confirm(7, now); err != nil || r.legs[1].snapshot().Protocol != "h2" || r.legs[0].snapshot().Protocol != "h3" {
		t.Fatal("confirmed action ignored")
	}
	if _, err = r.confirm(7, now); err == nil {
		t.Fatal("replayed decision")
	}
	r.pending = cfQoSDecision{ID: 8, download: 1, network: cfNetworkGeneration.Load(), Action: "temporary_h2", generation: [2]uint64{1, 2}, until: now.Add(time.Minute)}
	cfNetworkGeneration.Add(1)
	if _, err = r.confirm(8, now); err == nil || r.legs[0].snapshot().Protocol != "h3" {
		t.Fatal("applied stale decision on new network")
	}
}

func TestCfFlowAlarm(t *testing.T) {
	for _, stalls := range []bool{true, false} {
		r := new(cfRuntime)
		b := cfFlowReader{runtime: r, policy: newCFPolicy(true, "h3"), generation: 1, network: cfNetworkGeneration.Load()}
		now := time.Now()
		for range 4 {
			now = now.Add(4 * time.Second)
			b.observe(now, now, 1<<20)
		}
		if r.degraded(now) {
			t.Fatal("application pause counted as a stall")
		}
		step := func(size int, delay time.Duration) {
			start := now
			now = now.Add(delay)
			b.observe(start, now, size)
		}
		for range 5 {
			step(1<<20, time.Second)
		}
		if stalls {
			for range 2 {
				step(96<<10, 3*time.Second)
			}
		} else {
			for range 15 {
				step(32<<10, time.Second)
			}
		}
		if r.degraded(now) {
			t.Fatal("premature alarm")
		}
		step(96<<10, 5*time.Second)
		if !r.degraded(now) || r.degraded(now.Add(time.Minute)) {
			t.Fatal("missing or stale alarm")
		}
	}
}

func TestXHTTPReviewParity(t *testing.T) {
	if !cfTimingEnabled {
		t.Skip("requires dialoverlay")
	}
	defer cfRuntimes.Store(cfRuntimes.Load())
	defer tunnel.UpdateProxies(tunnel.Proxies(), tunnel.Providers())
	raw := config.DefaultRawConfig()
	for _, name := range []string{"direct", "edge"} {
		m := cfTransportFixture(443)
		m["name"] = name
		meta := m["x-horizon-cf"].(map[string]any)
		meta["upload"], meta["download"] = name == "edge", name == "edge"
		meta["auto_upload"], meta["auto_download"] = true, true
		raw.Proxy = append(raw.Proxy, m)
	}
	cfg, err := parseCfConfig(raw)
	if err != nil {
		t.Fatal(err)
	}
	tunnel.UpdateProxies(cfg.Proxies, cfg.Providers)
	for _, name := range []string{"direct", "edge"} {
		defer cfg.Proxies[name].Close()
		r := runningCF(name)
		if r == nil || r.legs[0] == nil || r.legs[1] == nil {
			t.Fatalf("%s missing runtime", name)
		}
		now := time.Now()
		r.alarm, r.alarmGeneration, r.network, r.baseline = now, 1, cfNetworkGeneration.Load(), 16
		budget := 5 * xhttpReviewBytes
		p := cfReviewParams{Name: name, Plan: "test", Revision: 7, BodyBudget: &budget}
		d, err := r.review(p, func(_ cfReviewParams, path xhttpReviewPath, baseline float64) (cfQoSCheck, error) {
			return runXHTTPReview(t.Context(), path, xhttpReviewBytes, budget, baseline, func(kind cfQoSTrial) cfTrialSample {
				proto, rate := "h3", 2.0
				if kind == "h2" {
					proto, rate = "h2", 10
				}
				if kind != "live" && (path.trial(kind).protocol(0) != "h3" || path.trial(kind).protocol(1) != proto) {
					t.Fatal("trial changed upload")
				}
				return cfTrialSample{uploadTransport: cfTransportEvent{Protocol: "h3", Status: 200}, downloadTransport: cfTransportEvent{Protocol: proto, Status: 200}, downloadVerified: true, downloaded: xhttpReviewBytes, bodyMbps: rate, delay: time.Second / time.Duration(rate)}
			}), nil
		})
		if err != nil || d.ID == 0 || d.Action != "temporary_h2" || d.Bytes != budget {
			t.Fatalf("%s decision: %+v %v", name, d, err)
		}
		if _, err = r.confirm(d.ID, time.Now()); err != nil {
			t.Fatal(err)
		}
		s := r.legs[1].snapshot()
		if s.Protocol != "h2" || s.Reason != "severe-qos" || s.RetryAt.Before(now.Add(5*time.Minute)) || s.RetryAt.After(time.Now().Add(5*time.Minute)) || r.legs[0].snapshot().Protocol != "h3" {
			t.Fatalf("%s policy: %+v", name, s)
		}
	}
}
