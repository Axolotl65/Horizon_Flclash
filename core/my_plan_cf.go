package core

import (
	"bytes"
	"net/netip"
	"strings"
	"time"

	"github.com/metacubex/mihomo/config"
	"go.yaml.in/yaml/v3"
)

const cfCandidatesKey = "x-horizon-cf-candidates"

// Keep subscription metadata in the config.read response only. Mihomo's
// RawConfig does not carry unknown top-level fields.
const cfPlanHintsKey = "x-flclash-cf-plans"

type cfPlanHint struct {
	Plan     string `json:"plan"`
	Revision int    `json:"revision"`
	Upload   bool   `json:"upload"`
	Download bool   `json:"download"`
}

type cfProfileConfig struct {
	Plans []cfPlanHint `json:"x-flclash-cf-plans,omitempty"`
	*config.RawConfig
	Candidates *cfCandidateSet `json:"x-horizon-cf-candidates,omitempty"`
}

type cfCandidateSet struct {
	Revision  string              `json:"revision"`
	Addresses []cfCandidateIP     `json:"addresses"`
	Domains   []cfCandidateDomain `json:"domains,omitempty"`
}

type cfCandidateDomain struct {
	Name      string `json:"name"`
	ExpiresAt string `yaml:"expires_at" json:"expires_at"`
}

type cfCandidateIP struct {
	IP        string `json:"ip"`
	ExpiresAt string `yaml:"expires_at" json:"expires_at"`
}

func decodeCfProfile(buf []byte) (*cfProfileConfig, error) {
	if !bytes.Contains(buf, []byte(cfCandidatesKey)) {
		raw, err := unmarshalRawConfig(buf)
		return &cfProfileConfig{RawConfig: raw}, err
	}
	var doc yaml.Node
	if err := yaml.Unmarshal(buf, &doc); err != nil {
		return nil, err
	}
	root, err := documentMapping(&doc)
	if err != nil {
		return nil, err
	}
	retagShortIDs(root)
	raw := config.DefaultRawConfig()
	if err := doc.Decode(raw); err != nil {
		return nil, err
	}
	set := cfCandidatesFrom(root)
	if set != nil && len(set.Domains) != 0 {
		for _, proxy := range raw.Proxy {
			if hasCFEndpoint(cfEndpoints(proxy)) {
				set.expandDomains(time.Now(), cfManagedDNS)
				break
			}
		}
	}
	return &cfProfileConfig{RawConfig: raw, Candidates: set}, nil
}

func cfCandidatesFrom(root *yaml.Node) *cfCandidateSet {
	node := mappingValue(root, cfCandidatesKey)
	if node == nil {
		return nil
	}
	var set cfCandidateSet
	// An explicit empty or malformed list must never restart built-in discovery.
	if node.Decode(&set) != nil || strings.TrimSpace(set.Revision) == "" || set.Addresses == nil {
		return &cfCandidateSet{}
	}
	set.Addresses = set.Addresses[:min(len(set.Addresses), 72)]
	set.Domains = set.Domains[:min(len(set.Domains), 16)]
	return &set
}

func (set *cfCandidateSet) allows(value string, now time.Time) bool {
	if set == nil || value == "" {
		return true
	}
	ip, err := netip.ParseAddr(value)
	if err != nil {
		return false
	}
	for _, candidate := range set.Addresses {
		addr, err := netip.ParseAddr(candidate.IP)
		if err != nil || addr.Unmap() != ip.Unmap() {
			continue
		}
		if until, err := time.Parse(time.RFC3339Nano, candidate.ExpiresAt); err == nil && now.Before(until) {
			return true
		}
	}
	return false
}

type cfAddresses struct {
	Mode     string
	Plan     string
	Revision *int
	Upload   string
	Download string
}

func (a cfAddresses) valid() bool {
	if a.Plan == "" || a.Revision == nil || *a.Revision <= 0 || (a.Upload == "" && a.Download == "") {
		return false
	}
	for _, value := range []string{a.Upload, a.Download} {
		if value == "" {
			continue
		}
		ip, err := netip.ParseAddr(value)
		if err != nil || !ip.IsGlobalUnicast() || ip.IsPrivate() {
			return false
		}
	}
	return true
}

func cfText(m map[string]any, key string) string {
	s, _ := m[key].(string)
	return strings.TrimSpace(s)
}

func cfTLSEndpoint(endpoint map[string]any, host string, inheritedReality any) bool {
	port, _ := endpoint["port"].(int)
	if port < 1 || port > 65535 || endpoint["tls"] != true || host == "" || cfText(endpoint, "servername") == "" {
		return false
	}
	reality := endpoint["reality-opts"]
	if reality == nil {
		reality = inheritedReality
	}
	// An explicit empty map clears the upload's REALITY on this transport.
	opts, ok := reality.(map[string]any)
	return reality == nil || (ok && len(opts) == 0)
}

func applyProxyServerOverrides(proxiesNode, overridesNode *yaml.Node, candidates *cfCandidateSet) {
	proxies := resolveAlias(proxiesNode)
	if proxies == nil || proxies.Kind != yaml.SequenceNode || overridesNode.Kind != yaml.SequenceNode {
		return
	}
	var requested []cfAddresses
	if err := overridesNode.Decode(&requested); err != nil {
		return
	}
	choices := make(map[string]cfAddresses)
	for _, choice := range requested {
		if choice.valid() {
			choices[choice.Plan] = choice
		}
	}
	if len(choices) == 0 {
		return
	}
	names := make(map[string]int)
	for _, item := range proxies.Content {
		proxy := resolveAlias(item)
		if name := resolveAlias(mappingValue(proxy, "name")); name != nil {
			names[name.Value]++
		}
	}
	expanded := false
	for _, item := range proxies.Content {
		proxy := resolveAlias(item)
		if mappingValue(proxy, "x-horizon-cf") == nil {
			continue
		}
		var raw map[string]any
		if err := proxy.Decode(&raw); err != nil || raw["type"] != "vless" || raw["network"] != "xhttp" ||
			cfText(raw, "name") == "" || names[raw["name"].(string)] != 1 || cfText(raw, "server") == "" {
			continue
		}
		meta, _ := raw["x-horizon-cf"].(map[string]any)
		plan, _ := meta["plan"].(string)
		choice, ok := choices[plan]
		if !ok || meta["version"] != 1 || meta["revision"] != *choice.Revision ||
			meta["upload"] != (choice.Upload != "") || meta["download"] != (choice.Download != "") {
			continue
		}
		opts, _ := raw["xhttp-opts"].(map[string]any)
		dl, split := opts["download-settings"]
		same := meta["same_address"] == true
		if meta["split"] != split || (!split || same) && choice.Upload != choice.Download || same && len(cfEndpoints(raw)) == 0 {
			continue
		}
		if choice.Upload != "" && !cfTLSEndpoint(raw, cfText(opts, "host"), nil) {
			continue
		}
		if choice.Mode == "auto" {
			if candidates != nil && len(candidates.Domains) > 0 {
				if len(cfEndpoints(raw)) == 0 {
					continue
				}
				if !expanded {
					candidates.expandDomains(time.Now(), cfManagedDNS)
					expanded = true
				}
			}
			now := time.Now()
			if !candidates.allows(choice.Upload, now) || !candidates.allows(choice.Download, now) {
				continue
			}
		}
		if split {
			download, _ := dl.(map[string]any)
			if cfText(download, "server") == "" || (opts["mode"] != "packet-up" && opts["mode"] != "stream-up") ||
				(choice.Download != "" && !cfTLSEndpoint(download, cfText(download, "host"), raw["reality-opts"])) {
				continue
			}
			if choice.Download != "" {
				// Replace the nested maps instead of mutating shared YAML aliases.
				download["server"] = choice.Download
				var updated yaml.Node
				if err := updated.Encode(opts); err != nil {
					continue
				}
				setMappingValue(proxy, "xhttp-opts", &updated)
			}
		}
		if choice.Upload != "" {
			setMappingValue(proxy, "server", &yaml.Node{Kind: yaml.ScalarNode, Tag: "!!str", Value: choice.Upload})
		}
	}
}
