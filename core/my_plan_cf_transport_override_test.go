package core

import (
	"net/netip"
	"reflect"
	"testing"

	"go.yaml.in/yaml/v3"
)

func TestCfManagedTransportOverride(t *testing.T) {
	const managed = "x-my-plan-managed: true\n"
	for _, tc := range []struct {
		name, marker, protocol     string
		up, down, split            bool
		explicit, wantUp, wantDown string
	}{
		{"shared", managed, "h3", true, true, false, "", "h3", ""},
		{"both", managed, "h3", true, true, true, "", "h3", "h3"},
		{"download", managed, "h3", false, true, true, "", "h2", "h3"},
		{"inherited direct", managed, "h3", true, false, true, "", "h3", "h2"},
		{"explicit direct", managed, "h3", true, false, true, "http/1.1", "h3", "http/1.1"},
		{"h2 direct", managed, "h2", true, false, true, "", "h2", ""},
		{"h2 both", managed, "h2", true, true, true, "", "h2", "h2"},
		{"unmanaged", "", "h3", true, true, true, "", "h2", ""},
		{"unknown", managed, "h1", true, true, true, "", "h2", ""},
	} {
		t.Run(tc.name, func(t *testing.T) {
			base := cfTransportFixture(443)
			meta := base["x-horizon-cf"].(map[string]any)
			meta["transport"], meta["upload"], meta["download"], meta["split"] = "auto", tc.up, tc.down, tc.split
			opts := base["xhttp-opts"].(map[string]any)
			if !tc.split {
				delete(opts, "download-settings")
			} else if tc.explicit != "" {
				opts["download-settings"].(map[string]any)["alpn"] = []any{tc.explicit}
			}
			buf, err := yaml.Marshal(map[string]any{"proxies": []any{base}, "x-horizon-protected-rule-count": 1, "rules": []string{"MATCH,DIRECT"}})
			if err != nil {
				t.Fatal(err)
			}
			doc, err := mergeProfileBase(&SetupBase{Path: writeBaseProfile(t, string(buf)), Overlay: tc.marker + "cf-transport-override: " + tc.protocol})
			if err != nil {
				t.Fatal(err)
			}
			root := doc.Content[0]
			if mappingValue(root, cfTransportOverrideKey) != nil {
				t.Fatal("leaked overlay marker")
			}
			var m map[string]any
			if err := mappingValue(root, "proxies").Content[0].Decode(&m); err != nil {
				t.Fatal(err)
			}
			_, auto := m["x-horizon-cf"].(map[string]any)["transport"]
			if auto != (tc.marker == "" || tc.protocol == "h1") || !reflect.DeepEqual(m["alpn"], []any{tc.wantUp}) {
				t.Fatal("transport or upload changed unexpectedly")
			}
			if tc.split {
				dl := m["xhttp-opts"].(map[string]any)["download-settings"].(map[string]any)
				var want any
				if tc.wantDown != "" {
					want = []any{tc.wantDown}
				}
				if !reflect.DeepEqual(dl["alpn"], want) {
					t.Fatal("download protocol changed unexpectedly")
				}
			}
		})
	}
}

func TestCfTrialTransportOverride(t *testing.T) {
	base := cfTransportFixture(443)
	base["server"] = "up.example"
	meta := base["x-horizon-cf"].(map[string]any)
	meta["transport"], meta["download"] = "auto", false
	dl := base["xhttp-opts"].(map[string]any)["download-settings"].(map[string]any)
	dl["server"] = "down.example"
	ip := netip.MustParsePrefix(cfOfficialIPv4CIDRs[0]).Addr().Next().String()
	p := cfCandidateParams{Plan: "test", Revision: 7, Upload: ip}
	for _, protocol := range []string{"h3", "h2"} {
		live := cfTransportProxy(base, protocol)
		live["ip-version"], live["server"] = "ipv4", "192.0.2.8"
		plan, err := prepareCfTrial(p, base, live)
		if err != nil {
			t.Fatal(err)
		}
		candidate := (cfTrialPair{up: ip}).definition(plan.base)
		if !reflect.DeepEqual(candidate["alpn"], []any{protocol}) || candidate["ip-version"] != "ipv4" ||
			plan.base["server"] != "up.example" || candidate["server"] != ip || meta["transport"] != "auto" || dl["alpn"] != nil {
			t.Fatal("trial lost applied protocol, domain control or address family")
		}
		live["servername"] = "other.example"
		if _, err := prepareCfTrial(p, base, live); err == nil {
			t.Fatal("accepted TLS drift")
		}
	}
	live := cfTransportProxy(base, "h3")
	delete(live["xhttp-opts"].(map[string]any)["download-settings"].(map[string]any), "alpn")
	if _, err := prepareCfTrial(p, base, live); err == nil {
		t.Fatal("accepted direct download inheriting H3")
	}
	base["dialer-proxy"] = "other"
	if cfTransportProxy(base, "h3") != nil {
		t.Fatal("changed chained proxy")
	}
}
