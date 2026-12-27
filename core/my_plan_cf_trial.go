package core

import (
	"bytes"
	"cmp"
	"context"
	"crypto/rand"
	"errors"
	"fmt"
	"io"
	"maps"
	"net/http"
	"net/netip"
	"net/url"
	"path/filepath"
	"reflect"
	"runtime"
	"slices"
	"strconv"
	"sync"
	"time"

	"github.com/metacubex/mihomo/adapter"
	C "github.com/metacubex/mihomo/constant"
	"github.com/metacubex/mihomo/tunnel"
)

type cfCandidateParams struct {
	Name, Plan                                        string
	ProfileID                                         int64
	Revision                                          int
	Upload, Download, URL                             string
	UploadCandidates, DownloadCandidates, CustomCidrs []string
	Timeout                                           int
}

type cfTrialObservation struct {
	Upload      string `json:"upload"`
	Download    string `json:"download"`
	Original    bool   `json:"original"`
	Previous    bool   `json:"previous"`
	FinalPair   bool   `json:"finalPair"`
	Outcome     string `json:"outcome"`
	Bytes       int64  `json:"bytes"`
	ElapsedMs   int64  `json:"elapsedMs"`
	FirstByteMs *int64 `json:"firstByteMs,omitempty"`
	MaxGapMs    *int64 `json:"maxGapMs,omitempty"`
}

type cfCandidateCheck struct {
	PreviousFailed    bool                 `json:"previousFailed"`
	Samples           []cfTrialObservation `json:"samples"`
	DownloadVerified  bool                 `json:"downloadVerified"`
	Accepted          bool                 `json:"accepted"`
	PreviousHealthy   bool                 `json:"previousHealthy"`
	OriginalHealthy   bool                 `json:"originalHealthy"`
	Upload            string               `json:"upload,omitempty"`
	Download          string               `json:"download,omitempty"`
	Requests          int                  `json:"requests"`
	Bytes             int64                `json:"bytes"`
	UploadBytes       int64                `json:"uploadBytes"`
	OriginalMs        int64                `json:"originalMs"`
	PreviousMs        int64                `json:"previousMs"`
	CandidateMs       int64                `json:"candidateMs"`
	ProtocolVerified  bool                 `json:"protocolVerified"`
	ProcessorVerified bool                 `json:"processorVerified"`
	PayloadVerified   bool                 `json:"payloadVerified"`
}

// Empty fields always mean the unmodified subscription address.
type cfTrialPair struct{ up, down string }

func (pair cfTrialPair) definition(base map[string]any) map[string]any {
	m := maps.Clone(base)
	if pair.up != "" {
		m["server"] = pair.up
	}
	opts, _ := base["xhttp-opts"].(map[string]any)
	if dl, ok := opts["download-settings"].(map[string]any); ok && pair.down != "" {
		opts, dl = maps.Clone(opts), maps.Clone(dl)
		dl["server"] = pair.down
		opts["download-settings"] = dl
		m["xhttp-opts"] = opts
	}
	return m
}

type cfTrialPlan struct {
	current            cfTrialPair
	split, partial     bool
	uploads, downloads []string
}

var errCfTrialPlan = errors.New("candidate does not match running plan")

func prepareCfTrial(p cfCandidateParams, base, running map[string]any) (cfTrialPlan, error) {
	var plan cfTrialPlan
	meta, _ := base["x-horizon-cf"].(map[string]any)
	endpoints := cfEndpoints(base)
	if len(endpoints) == 0 || meta["plan"] != p.Plan || meta["revision"] != p.Revision ||
		len(cfEndpoints(running)) != len(endpoints) {
		return plan, errCfTrialPlan
	}
	plan.split = len(endpoints) == 2
	opts := base["xhttp-opts"].(map[string]any)
	if _, hasDownload := opts["download-settings"]; hasDownload != plan.split || base["skip-cert-verify"] == true ||
		plan.split && opts["mode"] != "packet-up" && opts["mode"] != "stream-up" {
		return plan, errCfTrialPlan
	}
	for i, endpoint := range endpoints {
		raw, live, current := base, running, &plan.current.up
		if i == 1 {
			raw = opts["download-settings"].(map[string]any)
			live = running["xhttp-opts"].(map[string]any)["download-settings"].(map[string]any)
			current = &plan.current.down
		}
		original := cfText(raw, "server")
		if original == "" || cfText(live, "server") == "" {
			return plan, errCfTrialPlan
		}
		if !endpoint.cf {
			continue
		}
		if _, err := netip.ParseAddr(original); err == nil || raw["skip-cert-verify"] == true {
			return plan, errCfTrialPlan
		}
		if active := cfText(live, "server"); active != original {
			ip, err := netip.ParseAddr(active)
			if err != nil || !cfPublicIP(ip) {
				return plan, errCfTrialPlan
			}
			*current = active
		}
	}
	// The local address-family setting is independent of the subscription.
	expected := plan.current.definition(base)
	if v, ok := running["ip-version"]; ok {
		expected["ip-version"] = v
	}
	if !reflect.DeepEqual(expected, running) {
		return plan, errCfTrialPlan
	}
	if !plan.split {
		plan.current.down = plan.current.up
	}
	return plan.withCandidates(p, meta)
}

func (plan cfTrialPlan) withCandidates(p cfCandidateParams, meta map[string]any) (cfTrialPlan, error) {
	plan.uploads, plan.downloads = p.UploadCandidates, p.DownloadCandidates
	if len(plan.uploads)+len(plan.downloads) == 0 {
		if p.Upload != "" {
			plan.uploads = []string{p.Upload}
		}
		if p.Download != "" {
			plan.downloads = []string{p.Download}
		}
	}
	if len(plan.uploads)+len(plan.downloads) == 0 || len(plan.uploads) > 5 || len(plan.downloads) > 5 ||
		len(plan.uploads) > 0 && meta["upload"] != true || len(plan.downloads) > 0 && meta["download"] != true {
		return plan, errCfTrialPlan
	}
	if plan.split {
		// When both legs can change, a one-leg result is a screening sample only.
		plan.partial = meta["upload"] == true && meta["download"] == true &&
			(len(plan.uploads) == 0 || len(plan.downloads) == 0)
	} else {
		if len(plan.uploads) == 0 {
			plan.uploads = plan.downloads
		}
		if len(plan.downloads) > 0 && !slices.Equal(plan.uploads, plan.downloads) {
			return plan, errCfTrialPlan
		}
		plan.downloads = nil
	}
	for _, list := range [][]string{plan.uploads, plan.downloads} {
		for _, addr := range list {
			ip, err := netip.ParseAddr(addr)
			if err != nil || !cfSweepAllowedIP(ip, p.CustomCidrs) {
				return plan, errors.New("CF candidate outside allowed address ranges")
			}
		}
	}
	return plan, nil
}

func handleCfCandidate(p cfCandidateParams) (cfCandidateCheck, error) {
	current := lookupProxy(p.Name)
	if current == nil {
		return cfCandidateCheck{}, errors.New("running proxy unavailable")
	}
	running, err := handleGetProxyDefinition(NameParams{Name: p.Name})
	if err != nil {
		return cfCandidateCheck{}, err
	}
	base := running
	var candidates *cfCandidateSet
	if p.ProfileID != 0 {
		raw, err := handleReadConfig(PathParams{Path: filepath.Join(C.Path.HomeDir(), "profiles", strconv.FormatInt(p.ProfileID, 10)+".yaml")})
		if err != nil {
			return cfCandidateCheck{}, errors.New("original CF profile unavailable")
		}
		candidates = raw.Candidates
		base = nil
		for _, m := range raw.Proxy {
			if m["name"] == p.Name {
				if base != nil {
					return cfCandidateCheck{}, errCfTrialPlan
				}
				base = m
			}
		}
	}
	plan, err := prepareCfTrial(p, base, running)
	if err != nil {
		return cfCandidateCheck{}, err
	}
	ctx, cancel := context.WithTimeout(context.Background(), min(30*time.Second, timeoutFromMillis(int64(p.Timeout), defaultDelayTestTimeout)))
	defer cancel()
	target := cfTrialTarget{url: p.URL}
	result := plan.run(ctx, func(pair cfTrialPair) cfTrialSample {
		now := time.Now()
		if lookupProxy(p.Name) != current || pair != plan.current && (!candidates.allows(pair.up, now) || !candidates.allows(pair.down, now)) {
			cancel()
			return cfTrialSample{err: errCfTrialPlan}
		}
		if pair == plan.current {
			return target.measure(ctx, cfRouteTransport(ctx, current))
		}
		m := pair.definition(base)
		if v, ok := running["ip-version"]; ok {
			m["ip-version"] = v
		}
		var proxy C.Proxy
		var err error
		if runtime.GOOS == "darwin" {
			proxy, err = cfMacProxy(m, cfEndpoints(m), current)
		} else {
			proxy, err = adapter.ParseProxy(m, adapter.WithTunnelForAPI(tunnel.Tunnel))
		}
		if err != nil {
			cancel()
			return cfTrialSample{err: err}
		}
		defer proxy.Close()
		return target.measure(ctx, cfRouteTransport(ctx, proxy))
	})
	now := time.Now()
	if lookupProxy(p.Name) != current || !candidates.allows(result.Upload, now) || !candidates.allows(result.Download, now) {
		return cfCandidateCheck{}, errCfTrialPlan
	}
	return result, nil
}

// Only an in-process test harness can supply a payload. The URL in a delay
// test RPC is authorized for GET only and cannot enable uploads.
type cfTrialTarget struct {
	url              string
	upload, expected []byte
}

type cfTrialSample struct {
	pair                 cfTrialPair
	delay                time.Duration
	downloaded, uploaded int64
	payloadVerified      bool
	downloadVerified     bool
	outcome              string
	first, gap           time.Duration
	err                  error
}

func (target cfTrialTarget) measure(ctx context.Context, transport *http.Transport) (sample cfTrialSample) {
	defer transport.CloseIdleConnections()
	u, err := url.Parse(target.url)
	if err != nil || u.Scheme != "https" || u.Hostname() == "" || u.User != nil {
		sample.err = errors.New("HTTPS verification target required")
		return
	}
	method := http.MethodGet
	var body io.Reader
	limit := int64(4096)
	if len(target.upload) > 0 {
		ip, err := netip.ParseAddr(u.Hostname())
		if err != nil || !ip.IsLoopback() || len(target.upload) > 64<<10 || len(target.expected) == 0 || len(target.expected) > 128<<10 {
			sample.err = errors.New("invalid CF verification payload")
			return
		}
		method, body = http.MethodPost, bytes.NewReader(target.upload)
		limit = int64(len(target.expected))
	}
	req, err := http.NewRequestWithContext(ctx, method, target.url, body)
	if err != nil {
		sample.err = err
		return
	}
	download := method == http.MethodGet && target.url == cfTrialDownloadURL
	if download {
		req.URL.RawQuery += "&nonce=" + rand.Text()
		req.Header.Set("Accept-Encoding", "identity")
		req.Header.Set("Cache-Control", "no-cache, no-store")
	}
	start := time.Now()
	defer func() { sample.delay = time.Since(start) }()
	res, err := transport.RoundTrip(req)
	if err != nil {
		sample.err = err
		return
	}
	defer res.Body.Close()
	if res.StatusCode < 200 || res.StatusCode >= 300 || download && res.StatusCode != http.StatusOK {
		sample.outcome = "http_error"
		sample.err = fmt.Errorf("HTTP %d", res.StatusCode)
		return
	}
	if download {
		d := readCfDownload(res.Body, res.Header, res.ContentLength, start, limit)
		sample.downloaded, sample.first, sample.gap, sample.outcome, sample.err = d.bytes, d.first, d.gap, d.outcome, d.err
		if d.outcome == "complete" && d.bytes != limit {
			sample.outcome = "truncated"
		}
		sample.downloadVerified = sample.outcome == "complete"
		if !sample.downloadVerified && sample.err == nil {
			sample.err = errors.New("invalid CF download: " + sample.outcome)
		}
		return
	}
	if method == http.MethodGet {
		sample.downloaded, sample.err = io.Copy(io.Discard, io.LimitReader(res.Body, limit))
		return
	}
	data, err := io.ReadAll(io.LimitReader(res.Body, limit))
	sample.downloaded = int64(len(data))
	if err != nil || res.ContentLength != limit || !bytes.Equal(data, target.expected) ||
		res.Header.Get("X-Received-Bytes") != strconv.Itoa(len(target.upload)) {
		sample.err = errors.New("CF payload acknowledgement failed")
		return
	}
	sample.uploaded = int64(len(target.upload))
	sample.payloadVerified = true
	return
}

func (s *cfTrialSample) observation(ctx context.Context, current cfTrialPair) cfTrialObservation {
	if s.outcome == "" {
		s.outcome = "connectivity"
		if s.err != nil {
			s.outcome = cfTrialFailure(s.err)
		}
	}
	if errors.Is(s.err, context.DeadlineExceeded) && ctx.Err() == context.DeadlineExceeded {
		s.outcome = "budget"
	}
	o := cfTrialObservation{
		Upload: s.pair.up, Download: s.pair.down,
		Original: s.pair == (cfTrialPair{}), Previous: s.pair == current,
		Outcome: s.outcome, Bytes: s.downloaded, ElapsedMs: s.delay.Milliseconds(),
	}
	if s.first > 0 {
		first, gap := s.first.Milliseconds(), s.gap.Milliseconds()
		o.FirstByteMs, o.MaxGapMs = &first, &gap
	}
	return o
}

// At most two controls, five addresses per direction and four complete pairs.
// A failed single direction cannot qualify a pair, and a failed pair cannot
// inherit either of its individual measurements.
func (plan cfTrialPlan) run(ctx context.Context, measure func(cfTrialPair) cfTrialSample) (result cfCandidateCheck) {
	seen := make(map[cfTrialPair]cfTrialSample)
	batch := func(pairs []cfTrialPair) []cfTrialSample {
		var wg sync.WaitGroup
		slots := make(slots, 4)
		var samples []*cfTrialSample
		for _, pair := range pairs {
			if _, ok := seen[pair]; ok {
				continue
			}
			if result.Requests >= 16 || !slots.acquire(ctx) {
				break
			}
			result.Requests++
			seen[pair] = cfTrialSample{}
			sample := new(cfTrialSample)
			samples = append(samples, sample)
			wg.Go(func() {
				defer slots.release()
				*sample = measure(pair)
				sample.pair = pair
			})
		}
		wg.Wait()
		for _, sample := range samples {
			result.Samples = append(result.Samples, sample.observation(ctx, plan.current))
			seen[sample.pair] = *sample
			result.Bytes += sample.downloaded
			result.UploadBytes += sample.uploaded
		}
		var healthy []cfTrialSample
		for _, pair := range pairs {
			if s, ok := seen[pair]; ok && s.err == nil && !slices.ContainsFunc(healthy, func(prev cfTrialSample) bool { return prev.pair == pair }) {
				healthy = append(healthy, s)
			}
		}
		slices.SortStableFunc(healthy, func(a, b cfTrialSample) int { return cmp.Compare(a.delay, b.delay) })
		return healthy
	}
	batch([]cfTrialPair{{}, plan.current})
	original, ok := seen[cfTrialPair{}]
	previous, checked := seen[plan.current]
	if !ok || !checked || ctx.Err() != nil {
		return result
	}
	for _, control := range []cfTrialSample{original, previous} {
		switch control.outcome {
		case "canceled", "timeout", "budget", "cached", "limited", "http_error", "empty", "encoded":
			return result
		}
	}
	result.OriginalHealthy = original.err == nil
	result.PreviousHealthy = previous.err == nil
	result.OriginalMs = original.delay.Milliseconds()
	result.PreviousMs = previous.delay.Milliseconds()
	final := plan.finalPairs(batch)
	candidates := batch(final)
	for i := range result.Samples {
		o := &result.Samples[i]
		o.FinalPair = !plan.partial && slices.Contains(final, cfTrialPair{o.Upload, o.Download})
	}
	if ctx.Err() != nil {
		result.OriginalHealthy, result.PreviousHealthy = false, false
		return result
	}
	result.PreviousFailed = previous.err != nil
	if len(candidates) == 0 {
		return result
	}
	best := candidates[0]
	result.CandidateMs = best.delay.Milliseconds()
	result.PayloadVerified = best.payloadVerified
	result.DownloadVerified = best.downloadVerified
	if plan.partial || best.pair == plan.current {
		return result
	}
	// A connectivity-only GET cannot replace a healthy control. The bounded
	// download verifies completion, not sustained throughput or the outer ALPN.
	for _, control := range []cfTrialSample{original, previous} {
		comparable := best.payloadVerified && control.payloadVerified || best.downloadVerified && control.downloadVerified
		if control.err == nil && (!comparable || control.delay-best.delay < control.delay/5) {
			return result
		}
	}
	result.Accepted = true
	result.Upload, result.Download = best.pair.up, best.pair.down
	return result
}

func (plan cfTrialPlan) finalPairs(batch func([]cfTrialPair) []cfTrialSample) []cfTrialPair {
	var up, down []cfTrialPair
	for _, ip := range plan.uploads {
		pair := cfTrialPair{up: ip}
		if !plan.split {
			pair.down = ip
		}
		up = append(up, pair)
	}
	for _, ip := range plan.downloads {
		down = append(down, cfTrialPair{down: ip})
	}
	final := append(up, down...)
	if len(up) > 0 && len(down) > 0 {
		uploads, downloads := batch(up), batch(down)
		final = nil
		for _, u := range uploads[:min(2, len(uploads))] {
			for _, d := range downloads[:min(2, len(downloads))] {
				final = append(final, cfTrialPair{up: u.pair.up, down: d.pair.down})
			}
		}
	}
	return final
}
