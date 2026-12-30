package core

import (
	"context"
	"maps"
	"time"
)

func (r *cfRuntime) checkQoS(p cfReviewParams, path xhttpReviewPath, baselineMbps float64) (cfQoSCheck, error) {
	if !cfTimingEnabled {
		return cfQoSCheck{}, errCfTrialPlan
	}
	current := r.proxy
	const size = xhttpReviewBytes
	budget := min(30*time.Second, timeoutFromMillis(int64(p.Timeout), defaultDelayTestTimeout))
	ctx, cancel := context.WithTimeout(context.Background(), budget)
	defer cancel()
	network := cfNetworkGeneration.Load()
	target := cfTrialTarget{url: cfTrialDownloadURL, downloadBytes: size}
	result := runXHTTPReview(ctx, path, size, 5*size, baselineMbps, func(kind cfQoSTrial) cfTrialSample {
		if cfNetworkGeneration.Load() != network || lookupProxy(p.Name) != current {
			cancel()
			return cfTrialSample{err: errCfTrialPlan}
		}
		probe, stop := context.WithTimeout(ctx, budget/3)
		defer stop()
		if kind == "live" {
			return target.measureProxy(probe, current)
		}
		m := maps.Clone(r.definition)
		if r.address != nil {
			m["x-horizon-address"] = r.address
		}
		m["x-horizon-cf-trial"] = path.trial(kind)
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
