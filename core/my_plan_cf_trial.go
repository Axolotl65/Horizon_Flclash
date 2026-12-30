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
	"strings"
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
	BodyBudget                                        *int64
	LargeFirstTrial                                   bool
}

type cfTrialObservation struct {
	UploadColo       string    `json:"uploadColo,omitempty"`
	DownloadColo     string    `json:"downloadColo,omitempty"`
	UploadFallback   *bool     `json:"uploadFallback,omitempty"`
	DownloadFallback *bool     `json:"downloadFallback,omitempty"`
	StartedAt        time.Time `json:"startedAt,omitzero"`
	UploadProtocol   string    `json:"uploadProtocol,omitempty"`
	DownloadProtocol string    `json:"downloadProtocol,omitempty"`
	TargetBytes      int64     `json:"targetBytes,omitempty"`
	Upload           string    `json:"upload"`
	Download         string    `json:"download"`
	Original         bool      `json:"original"`
	Previous         bool      `json:"previous"`
	FinalPair        bool      `json:"finalPair"`
	Outcome          string    `json:"outcome"`
	Bytes            int64     `json:"bytes"`
	ElapsedMs        int64     `json:"elapsedMs"`
	FirstByteMs      *int64    `json:"firstByteMs,omitempty"`
	MaxGapMs         *int64    `json:"maxGapMs,omitempty"`
}

type cfCandidateCheck struct {
	BudgetExhausted   bool                 `json:"budgetExhausted,omitempty"`
	TimeoutRecovery   bool                 `json:"timeoutRecovery,omitempty"`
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

func (pair cfTrialPair) v6() bool {
	return strings.Contains(cmp.Or(pair.down, pair.up), ":")
}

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
	base               map[string]any
	current            cfTrialPair
	bodyBudget         int64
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
	plan.base = maps.Clone(base)
	if v, ok := running["ip-version"]; ok {
		plan.base["ip-version"] = v
	}
	// Only accept the exact local renderings of the subscription. Keep the
	// original domains for controls and the applied protocol for every trial.
	if !reflect.DeepEqual(plan.current.definition(plan.base), running) {
		var matched map[string]any
		for _, protocol := range []string{"h3", "h2"} {
			rendered := cfTransportProxy(plan.base, protocol)
			if rendered != nil && reflect.DeepEqual(plan.current.definition(rendered), running) {
				matched = rendered
				break
			}
		}
		if matched == nil {
			return plan, errCfTrialPlan
		}
		plan.base = matched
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
	if meta["same_address"] == true {
		if !slices.Equal(plan.uploads, plan.downloads) || plan.current.up != plan.current.down {
			return plan, errCfTrialPlan
		}
		// Both settings are written by pair.definition, but there is only one
		// address to screen. Do not cross the leaders of independent lists.
		plan.split = false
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
	budget := min(30*time.Second, timeoutFromMillis(int64(p.Timeout), defaultDelayTestTimeout))
	ctx, cancel := context.WithTimeout(context.Background(), budget)
	defer cancel()
	var confirmBytes int64
	if p.URL == cfTrialDownloadURL {
		confirmBytes = cfConfirmationBytes(runtime.GOOS)
		plan.bodyBudget = 9*4096 + 6*confirmBytes
		if p.BodyBudget != nil {
			if *p.BodyBudget <= 0 {
				return cfCandidateCheck{BudgetExhausted: true}, nil
			}
			// Only a foreground automatic comparison can opt in to a large first trial.
			if p.LargeFirstTrial && p.ProfileID != 0 && len(p.UploadCandidates)+len(p.DownloadCandidates) > 0 {
				confirmBytes, plan.bodyBudget = 4_000_000, 25_000_000
			} else {
				confirmBytes, plan.bodyBudget = 36<<10, 256<<10
			}
			plan.bodyBudget = min(plan.bodyBudget, *p.BodyBudget)
		}
	}
	result := plan.run(ctx, confirmBytes, func(ctx context.Context, pair cfTrialPair, size int64) cfTrialSample {
		if confirmBytes > 0 {
			// Leave time for an independent same-size control and candidate recheck.
			limit := budget / 3
			if size == 4096 {
				limit = budget / 4
			}
			var stop context.CancelFunc
			ctx, stop = context.WithTimeout(ctx, limit)
			defer stop()
		}
		target := cfTrialTarget{url: p.URL, downloadBytes: size}
		now := time.Now()
		if lookupProxy(p.Name) != current || pair != plan.current && (!candidates.allows(pair.up, now) || !candidates.allows(pair.down, now)) {
			cancel()
			return cfTrialSample{err: errCfTrialPlan}
		}
		if pair == plan.current {
			return target.measureProxy(ctx, current)
		}
		m := pair.definition(plan.base)
		proxy, err := cfTrialProxy(m, current)
		if err != nil {
			cancel()
			return cfTrialSample{err: err}
		}
		defer proxy.Close()
		return target.measureProxy(ctx, proxy)
	})
	now := time.Now()
	if lookupProxy(p.Name) != current || !candidates.allows(result.Upload, now) || !candidates.allows(result.Download, now) {
		return cfCandidateCheck{}, errCfTrialPlan
	}
	return result, nil
}

func cfTrialProxy(m map[string]any, current C.Proxy) (C.Proxy, error) {
	if targets := cfEndpoints(m); runtime.GOOS == "darwin" && hasCFEndpoint(targets) {
		return cfMacProxy(m, targets, current)
	}
	return adapter.ParseProxy(m, adapter.WithTunnelForAPI(tunnel.Tunnel))
}

// Only an in-process test harness can supply a payload. The URL in a delay
// test RPC is authorized for GET only and cannot enable uploads.
type cfTrialTarget struct {
	url              string
	downloadBytes    int64
	upload, expected []byte
}

type cfTrialSample struct {
	uploadUnavailable, downloadUnavailable bool
	bodyMbps                               float64
	startedAt                              time.Time
	uploadTransport, downloadTransport     cfTransportEvent
	pair                                   cfTrialPair
	delay                                  time.Duration
	downloaded, uploaded                   int64
	payloadVerified                        bool
	downloadVerified                       bool
	outcome                                string
	first, gap                             time.Duration
	err                                    error
}

func (target cfTrialTarget) measureProxy(ctx context.Context, proxy C.Proxy) cfTrialSample {
	var mu sync.Mutex
	var up, down cfTransportEvent
	var uploadUnavailable, downloadUnavailable bool
	ctx = withCFTransportTrace(ctx, func(e cfTransportEvent) {
		mu.Lock()
		defer mu.Unlock()
		if e.Status == 0 {
			if e.Download {
				downloadUnavailable = downloadUnavailable || e.Unavailable
			} else {
				uploadUnavailable = uploadUnavailable || e.Unavailable
			}
			return
		}
		if e.Download {
			down = e
		} else {
			up = e
		}
	})
	sample := target.measure(ctx, cfRouteTransport(ctx, proxy))
	mu.Lock()
	sample.uploadTransport, sample.downloadTransport = up, down
	sample.uploadUnavailable, sample.downloadUnavailable = uploadUnavailable, downloadUnavailable
	mu.Unlock()
	return sample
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
		if target.downloadBytes > 0 {
			limit = target.downloadBytes
		}
		req.URL.RawQuery = "bytes=" + strconv.FormatInt(limit, 10) + "&nonce=" + rand.Text()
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
		// The first read may already contain a whole TLS record. Measure
		// only bytes received between the first and last successful reads.
		if d.complete && d.bodyDuration > 0 {
			sample.bodyMbps = float64(d.bytes-d.firstBytes) * 8 / 1e6 / d.bodyDuration.Seconds()
		}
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
		StartedAt:      s.startedAt,
		UploadProtocol: s.uploadTransport.Protocol, DownloadProtocol: s.downloadTransport.Protocol,
		UploadColo: s.uploadTransport.Colo, DownloadColo: s.downloadTransport.Colo,
		Upload: s.pair.up, Download: s.pair.down,
		Original: s.pair == (cfTrialPair{}), Previous: s.pair == current,
		Outcome: s.outcome, Bytes: s.downloaded, ElapsedMs: s.delay.Milliseconds(),
	}
	if s.uploadTransport.Protocol != "" {
		o.UploadFallback = &s.uploadTransport.Fallback
	}
	if s.downloadTransport.Protocol != "" {
		o.DownloadFallback = &s.downloadTransport.Fallback
	}
	if s.first > 0 {
		first, gap := s.first.Milliseconds(), s.gap.Milliseconds()
		o.FirstByteMs, o.MaxGapMs = &first, &gap
	}
	return o
}

// Manual comparisons retain the platform-sized confirmation payload.
func cfConfirmationBytes(platform string) int64 {
	if platform == "android" || platform == "ios" {
		return 36 << 10
	}
	return 160 << 10
}

// Probe complete paths even when neither leg works with the original domain.
// Prefer common addresses, then match the remaining ranks and cross the leaders.
func (plan cfTrialPlan) pairs() []cfTrialPair {
	up, down := plan.uploads, plan.downloads
	var pairs []cfTrialPair
	if !plan.split || len(up) == 0 || len(down) == 0 {
		for _, ip := range up {
			p := cfTrialPair{up: ip}
			if !plan.split {
				p.down = ip
			}
			pairs = append(pairs, p)
		}
		for _, ip := range down {
			pairs = append(pairs, cfTrialPair{down: ip})
		}
		return pairs
	}
	var left, right []string
	for _, ip := range up {
		if slices.Contains(down, ip) {
			pairs = append(pairs, cfTrialPair{ip, ip})
		} else {
			left = append(left, ip)
		}
	}
	for _, ip := range down {
		if !slices.Contains(up, ip) {
			right = append(right, ip)
		}
	}
	for i := range max(len(left), len(right)) {
		p := cfTrialPair{up[0], down[0]}
		if i < len(left) {
			p.up = left[i]
		}
		if i < len(right) {
			p.down = right[i]
		}
		pairs = append(pairs, p)
	}
	if len(pairs) >= 2 {
		a, b := pairs[0], pairs[1]
		pairs = append(pairs, cfTrialPair{a.up, b.down}, cfTrialPair{b.up, a.down})
	}
	return pairs
}

type cfMeasure func(context.Context, cfTrialPair, int64) cfTrialSample

type cfRound struct {
	original, previous cfTrialSample
	candidates         []cfTrialSample
}

func (plan cfTrialPlan) round(ctx context.Context, pairs []cfTrialPair, size int64, measure cfMeasure, result *cfCandidateCheck) (r cfRound) {
	var wg sync.WaitGroup
	slots := make(slots, 4)
	var samples []*cfTrialSample
	seen := make(map[cfTrialPair]bool)
	var batch []cfTrialPair
	for _, pair := range append([]cfTrialPair{{}, plan.current}, pairs...) {
		if seen[pair] {
			continue
		}
		seen[pair] = true
		batch = append(batch, pair)
	}
	// Reserve a whole comparison before dispatch. Charge actual reads, even
	// partial failures, before reserving the next batch.
	result.BudgetExhausted = plan.bodyBudget > 0 && int64(len(batch))*size > plan.bodyBudget-result.Bytes
	for _, pair := range batch {
		if result.BudgetExhausted || !slots.acquire(ctx) {
			break
		}
		sample := new(cfTrialSample)
		samples = append(samples, sample)
		wg.Go(func() {
			defer slots.release()
			started := time.Now().UTC()
			*sample = measure(ctx, pair, size)
			sample.startedAt = started
			sample.pair = pair
		})
	}
	wg.Wait()
	for _, s := range samples {
		o := s.observation(ctx, plan.current)
		o.TargetBytes = size
		o.FinalPair = !plan.partial && !o.Original && !o.Previous
		result.Samples = append(result.Samples, o)
		result.Requests++
		result.Bytes += s.downloaded
		result.UploadBytes += s.uploaded
		if o.Original {
			r.original = *s
		}
		if o.Previous {
			r.previous = *s
		}
		if o.FinalPair && s.err == nil {
			r.candidates = append(r.candidates, *s)
		}
	}
	if ctx.Err() == context.DeadlineExceeded {
		result.BudgetExhausted = true
	}
	for _, pair := range batch[len(samples):] {
		outcome := "canceled"
		if result.BudgetExhausted {
			outcome = "budget"
		}
		result.Samples = append(result.Samples, cfTrialObservation{
			Upload: pair.up, Download: pair.down, Original: pair == (cfTrialPair{}), Previous: pair == plan.current, TargetBytes: size, Outcome: outcome,
		})
	}
	slices.SortStableFunc(r.candidates, func(a, b cfTrialSample) int { return cmp.Compare(a.delay, b.delay) })
	return r
}

func (r cfRound) controlsTimedOut() bool {
	return r.original.outcome == "timeout" && r.previous.outcome == "timeout"
}

func (r cfRound) conclusive() bool {
	for _, c := range []cfTrialSample{r.original, r.previous} {
		switch c.outcome {
		case "complete", "connectivity", "truncated", "stalled", "error":
		default:
			return false
		}
	}
	return true
}

// Compare a full transfer with controls of the same size. A faster total
// cannot excuse a material regression in the wait for the first body byte.
func (c cfTrialSample) beats(control cfTrialSample) bool {
	if control.err != nil {
		return true
	}
	comparable := c.payloadVerified && control.payloadVerified || c.downloadVerified && control.downloadVerified
	return comparable && control.delay > 0 && 5*c.delay <= 4*control.delay &&
		c.first <= max(2*control.first, control.first+150*time.Millisecond)
}

func (plan cfTrialPlan) run(ctx context.Context, confirmBytes int64, measure cfMeasure) (result cfCandidateCheck) {
	screen := plan.round(ctx, plan.pairs(), 4096, measure, &result)
	if ctx.Err() != nil || plan.partial || !screen.conclusive() && !(confirmBytes > 0 && screen.controlsTimedOut()) {
		return result
	}
	final := screen
	if confirmBytes > 0 {
		var finalists []cfTrialPair
		for _, c := range screen.candidates {
			if !c.downloadVerified || c.downloaded != 4096 {
				continue
			}
			if len(finalists) < 2 {
				finalists = append(finalists, c.pair)
				continue
			}
			// Give the other download family a chance at the longer transfer.
			// A fast handshake alone should not occupy both confirmation slots.
			if finalists[0].v6() == finalists[1].v6() && c.pair.v6() != finalists[0].v6() {
				finalists[1] = c.pair
				break
			}
		}
		if len(finalists) == 0 && (screen.previous.err == nil || screen.original.err != nil) {
			return result
		}
		final = plan.round(ctx, finalists, confirmBytes, measure, &result)
		if ctx.Err() != nil {
			return result
		}
		if final.controlsTimedOut() {
			if len(final.candidates) == 0 {
				return result
			}
			best := final.candidates[0]
			if !best.downloadVerified || best.downloaded != confirmBytes || best.gap >= cfBodyStall {
				return result
			}
			repeat := plan.round(ctx, []cfTrialPair{best.pair}, confirmBytes, measure, &result)
			if ctx.Err() != nil || len(repeat.candidates) != 1 {
				return result
			}
			again := repeat.candidates[0]
			if !again.downloadVerified || again.downloaded != confirmBytes || again.gap >= cfBodyStall ||
				again.uploadTransport.Protocol != best.uploadTransport.Protocol || again.downloadTransport.Protocol != best.downloadTransport.Protocol {
				return result
			}
			if repeat.controlsTimedOut() {
				result.TimeoutRecovery = true
			} else if !repeat.original.downloadVerified || !repeat.previous.downloadVerified {
				return result
			}
			final = repeat
		} else if !final.conclusive() {
			return result
		}
	}
	// A tunnel can pass every tiny probe yet truncate a longer response.
	// Repeat that comparison's controls before treating it as a failure.
	if !result.TimeoutRecovery && ((screen.previous.err == nil && final.previous.err != nil) ||
		(screen.original.err == nil && final.original.err != nil)) {
		recheck := plan.round(ctx, nil, confirmBytes, measure, &result)
		if ctx.Err() != nil || !recheck.conclusive() ||
			(recheck.previous.err == nil) != (final.previous.err == nil) ||
			(recheck.original.err == nil) != (final.original.err == nil) {
			return result
		}
	}
	result.OriginalHealthy = final.original.err == nil && (screen.original.err == nil || screen.controlsTimedOut())
	result.PreviousHealthy = final.previous.err == nil
	result.PreviousFailed = final.previous.err != nil
	result.OriginalMs, result.PreviousMs = final.original.delay.Milliseconds(), final.previous.delay.Milliseconds()
	for _, c := range final.candidates {
		if confirmBytes > 0 && (!c.downloadVerified || c.downloaded != confirmBytes) {
			continue
		}
		result.CandidateMs = c.delay.Milliseconds()
		result.PayloadVerified, result.DownloadVerified = c.payloadVerified, c.downloadVerified
		if c.beats(final.original) && c.beats(final.previous) {
			result.Accepted = true
			result.Upload, result.Download = c.pair.up, c.pair.down
			break
		}
	}
	return result
}
