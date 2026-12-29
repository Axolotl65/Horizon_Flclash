package core

import (
	"context"
	"net/netip"
	"regexp"
	"runtime"
	"slices"
	"strings"
	"sync"
	"time"
)

// Share one batch across config.read, the trial and both profile apply paths.
// Subscription deadlines are checked separately on every use.
var cfDomainCache struct {
	sync.Mutex
	names   []string
	answers [][]netip.Addr
	until   time.Time
}

func resetCfDomainCache() {
	cfDomainCache.Lock()
	defer cfDomainCache.Unlock()
	cfDomainCache.names, cfDomainCache.answers = nil, nil
	cfPathCache.Lock()
	cfPathCache.until = time.Time{}
	cfPathCache.Unlock()
}

func cfManagedDNS(names []string) [][]netip.Addr {
	ctx, cancel := context.WithTimeout(context.Background(), 1500*time.Millisecond)
	defer cancel()
	cfDomainCache.Lock()
	defer cfDomainCache.Unlock()
	if !slices.Equal(names, cfDomainCache.names) || !time.Now().Before(cfDomainCache.until) {
		d := newCfSweepDialer(ctx)
		if runtime.GOOS == "darwin" && d.path == nil {
			return nil
		}
		answers := cfLookupDomains(ctx, d, names)
		if !slices.ContainsFunc(answers, func(ips []netip.Addr) bool { return len(ips) > 0 }) {
			return nil
		}
		cfDomainCache.names, cfDomainCache.answers = names, answers
	}
	cfDomainCache.until = time.Now().Add(2 * time.Minute)
	return cfDomainCache.answers
}

// Round-robin in the caller's order, independently of DNS completion order.
func cfInterleave[T any](sources ...[]T) []T {
	var out []T
	for round := 0; ; round++ {
		before := len(out)
		for _, source := range sources {
			if round < len(source) {
				out = append(out, source[round])
			}
		}
		if len(out) == before {
			return out
		}
	}
}

var cfDomainPattern = regexp.MustCompile(`^([a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?\.)+[a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?$`)

func (set *cfCandidateSet) expandDomains(now time.Time, lookup func([]string) [][]netip.Addr) {
	var names []string
	expiry := map[string]time.Time{}
	for _, d := range set.Domains {
		name := strings.ToLower(strings.TrimSuffix(strings.TrimSpace(d.Name), "."))
		until, err := time.Parse(time.RFC3339Nano, d.ExpiresAt)
		if err != nil || !until.After(now) || len(name) > 253 || !cfDomainPattern.MatchString(name) || strings.Trim(name[strings.LastIndexByte(name, '.')+1:], "0123456789") == "" {
			continue
		}
		if _, ok := expiry[name]; !ok {
			names = append(names, name)
		}
		if until.After(expiry[name]) {
			expiry[name] = until
		}
	}
	if len(names) == 0 {
		return
	}
	answers := lookup(names)
	// Give each domain a turn within each address family before applying the cap.
	var families [2][][]netip.Addr
	for family := range families {
		families[family] = make([][]netip.Addr, len(answers))
	}
	deadlines := map[netip.Addr]time.Time{}
	for i, ips := range answers {
		for _, ip := range ips {
			ip = ip.Unmap()
			if !cfSweepAllowedIP(ip, nil) {
				continue
			}
			family := 0
			if ip.Is6() {
				family = 1
			}
			if _, seen := deadlines[ip]; !seen {
				families[family][i] = append(families[family][i], ip)
			}
			if expiry[names[i]].After(deadlines[ip]) {
				deadlines[ip] = expiry[names[i]]
			}
		}
	}
	if len(deadlines) == 0 {
		return
	}
	v4, v6 := cfInterleave(families[0]...), cfInterleave(families[1]...)
	ips := cfInterleave(v4, v6)
	resolved := make([]cfCandidateIP, min(len(ips), 72))
	for i, ip := range ips[:len(resolved)] {
		resolved[i] = cfCandidateIP{ip.String(), deadlines[ip].UTC().Format(time.RFC3339Nano)}
	}
	// Keep all explicit addresses eligible. Screening enforces its own smaller
	// probe budget after removing duplicates and applying family preferences.
	set.Addresses = cfInterleave(set.Addresses, resolved)
}
