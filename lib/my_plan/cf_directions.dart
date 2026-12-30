import 'dart:io';

import 'cf_settings.dart';
import 'cf_snapshot.dart';

const cfOverridesKey = 'cf-proxy-server-overrides';

String cfNodeIdOfPlan(String plan) {
  final idx = plan.indexOf('/');
  return (idx > 0 ? plan.substring(0, idx) : plan).trim();
}

String cfHostDisplayName(String proxyName) {
  final idx = proxyName.indexOf(' · ');
  if (idx > 0) return proxyName.substring(0, idx).trim();
  final dash = proxyName.indexOf(' - ');
  if (dash > 0) return proxyName.substring(0, dash).trim();
  return proxyName.trim();
}

typedef CfHostGroup = ({String nodeId, String displayName, List<CfPlan> plans});

List<CfHostGroup> cfHostGroupsFromPlans(Iterable<CfPlan> plans) {
  final byNode = <String, List<CfPlan>>{};
  final labels = <String, String>{};
  for (final plan in plans) {
    final nid = cfNodeIdOfPlan(plan.plan);
    if (nid.isEmpty) continue;
    byNode.putIfAbsent(nid, () => []).add(plan);
    labels.putIfAbsent(nid, () => cfHostDisplayName(plan.name));
  }
  return [
    for (final entry in byNode.entries)
      (
        nodeId: entry.key,
        displayName: labels[entry.key] ?? entry.key,
        plans: List<CfPlan>.unmodifiable(entry.value),
      ),
  ];
}

void applyNodeIpVersionOverridesToRawConfig({
  required Map rawConfig,
  required bool ipv6MasterEnabled,
  required Map<String, String> nodeIpVersionOverrides,
  Map<String, String> nodeDisplayNames = const {},
}) {
  if (!ipv6MasterEnabled) {
    rawConfig['ipv6'] = false;
    final dns = rawConfig['dns'];
    if (dns is Map) {
      final dnsCopy = Map<String, dynamic>.from(dns);
      dnsCopy['ipv6'] = false;
      rawConfig['dns'] = dnsCopy;
    }
  }
  final proxies = rawConfig['proxies'];
  if (proxies is! List) return;
  if (ipv6MasterEnabled && nodeIpVersionOverrides.isEmpty) return;

  final nameToNodeId = <String, String>{
    for (final entry in nodeDisplayNames.entries)
      entry.value.trim(): entry.key.trim(),
  };

  final updated = List<dynamic>.of(proxies);
  var changed = false;
  for (final (index, proxy) in proxies.indexed) {
    if (proxy is! Map) continue;
    String? nextVersion;
    if (!ipv6MasterEnabled) {
      nextVersion = 'ipv4-only';
    } else {
      String? nodeId;
      final meta = proxy['x-horizon-cf'];
      if (meta is Map && meta['plan'] is String) {
        nodeId = cfNodeIdOfPlan(meta['plan'] as String);
      }
      if ((nodeId == null || !nodeIpVersionOverrides.containsKey(nodeId)) &&
          proxy['name'] is String) {
        final hostLabel = cfHostDisplayName(proxy['name'] as String);
        final mapped = nameToNodeId[hostLabel];
        if (mapped != null && nodeIpVersionOverrides.containsKey(mapped)) {
          nodeId = mapped;
        }
      }
      if (nodeId != null) {
        nextVersion = nodeIpVersionOverrides[nodeId];
      }
    }
    if (nextVersion != null && proxy['ip-version'] != nextVersion) {
      final copy = Map<String, dynamic>.from(proxy);
      copy['ip-version'] = nextVersion;
      updated[index] = copy;
      changed = true;
    }
  }
  if (changed) {
    rawConfig['proxies'] = updated;
  }
}

({bool override, String? ip}) resolveCfOverrideForNode({
  required CfOptimizerSettings settings,
  required String nodeId,
  required bool ipv6MasterEnabled,
}) {
  final ov = settings.nodeOverrides[nodeId];
  if (ov?.mode == CfNodeOverrideMode.domain) return (override: true, ip: null);
  final profile = ov?.mode == CfNodeOverrideMode.profile
      ? settings.profileById(ov?.profileId) ?? settings.activeProfile
      : settings.activeProfile;
  final fixed = ov?.mode == CfNodeOverrideMode.fixed;
  final v4 = fixed ? ov!.fixedIpv4 : profile.pinnedIpv4;
  final v6 = fixed ? ov!.fixedIpv6 : profile.pinnedIpv6;
  // An inactive IPv6-only pin keeps the domain, even with an older auto choice.
  if (v4 != null &&
      InternetAddress.tryParse(v4)?.type == InternetAddressType.IPv4) {
    return (override: true, ip: v4);
  }
  if (ipv6MasterEnabled &&
      v6 != null &&
      InternetAddress.tryParse(v6)?.type == InternetAddressType.IPv6) {
    return (override: true, ip: v6);
  }
  return (override: fixed || profile.hasPinnedIp, ip: null);
}

enum CfMode { auto, fixed, domain }

typedef CfPreference = ({
  int profileId,
  String plan,
  int revision,
  CfMode mode,
  String? upload,
  String? download,
});

typedef CfTarget = ({String sni, String host, int port});

typedef CfEndpointRevision = ({
  String id,
  int revision,
  String? path,
  String? mode,
});
typedef CfEndpointPair = ({
  CfEndpointRevision upload,
  CfEndpointRevision download,
});
typedef CfPlan = ({
  CfEndpointPair? endpoints,
  String name,
  String plan,
  int revision,
  bool split,
  bool sameAddress,
  ({bool upload, bool download}) automatic,
  String server,
  String? downloadServer,
  CfTarget? upload,
  CfTarget? download,
});

extension XhttpDirections on CfPlan {
  bool get hasCf => upload != null || download != null;
  bool get separateAddresses => split && !sameAddress;
}

// Only a direct edge observation can follow a direction across deployments.
// The full CfPlan remains the identity for checks, preferences and proxy trials.
Object cfEdgeKey(CfPlan plan, bool download) {
  final endpoints = plan.endpoints;
  if (endpoints == null) return plan;
  return (
    plan.plan,
    plan.split,
    plan.sameAddress,
    download,
    download ? endpoints.download : endpoints.upload,
    download ? plan.downloadServer : plan.server,
    download ? plan.download : plan.upload,
  );
}

CfPreference cfChoice(
  int profileId,
  CfPlan plan,
  CfMode mode,
  String? ip, {
  String? downloadIp,
}) => (
  profileId: profileId,
  plan: plan.plan,
  revision: plan.revision,
  mode: mode,
  upload: plan.upload == null ? null : ip,
  download: plan.download == null ? null : downloadIp ?? ip,
);

Map<String, Object> encodeCfPreference(CfPreference choice) => {
  'profileId': choice.profileId,
  'plan': choice.plan,
  'revision': choice.revision,
  'mode': choice.mode.name,
  if (choice.mode == CfMode.fixed) ...{
    'upload': ?choice.upload,
    'download': ?choice.download,
  },
};

CfPreference parseCfPreference(Map raw) {
  final mode = CfMode.values.byName(raw['mode'] as String);
  final upload = raw['upload'] as String?;
  final download = raw['download'] as String?;
  if ((mode == CfMode.fixed) != (upload != null || download != null) ||
      [
        upload,
        download,
      ].nonNulls.any((ip) => InternetAddress.tryParse(ip) == null)) {
    throw const FormatException('Invalid CF address selection');
  }
  return (
    profileId: raw['profileId'] as int,
    plan: raw['plan'] as String,
    revision: raw['revision'] as int,
    mode: mode,
    upload: upload,
    download: download,
  );
}

CfTarget? _target(Map endpoint, Object? host, Object? reality) {
  final sni = endpoint['servername'];
  final port = endpoint['port'];
  if (sni is! String ||
      sni.trim().isEmpty ||
      host is! String ||
      host.trim().isEmpty ||
      host.contains(RegExp(r'[\r\n]')) ||
      port is! int ||
      port < 1 ||
      port > 65535 ||
      endpoint['tls'] != true ||
      (reality != null && (reality is! Map || reality.isNotEmpty))) {
    return null;
  }
  return (sni: sni, host: host, port: port);
}

bool _hasServer(Map endpoint) =>
    endpoint['server'] is String &&
    (endpoint['server'] as String).trim().isNotEmpty;

bool _legacyCfAuto(Map meta) =>
    meta['transport'] == 'auto' &&
    !meta.containsKey('auto_upload') &&
    !meta.containsKey('auto_download');

CfPlan? _cfPlan(Map proxy) {
  final name = proxy['name'];
  final meta = proxy['x-horizon-cf'];
  final opts = proxy['xhttp-opts'];
  if (name is! String ||
      name.trim().isEmpty ||
      proxy['type'] != 'vless' ||
      proxy['network'] != 'xhttp' ||
      !_hasServer(proxy) ||
      opts is! Map ||
      meta is! Map ||
      meta['version'] is! int ||
      meta['version'] != 1) {
    return null;
  }

  final plan = meta['plan'];
  final revision = meta['revision'];
  final up = meta['upload'];
  final down = meta['download'];
  final split = meta['split'];
  final same = meta['same_address'] == true;
  final legacy = _legacyCfAuto(meta);
  final autoUp = legacy ? up == true : meta['auto_upload'] == true;
  final autoDown = legacy ? down == true : meta['auto_download'] == true;
  final ds = opts['download-settings'];
  if (plan is! String ||
      plan.trim().isEmpty ||
      revision is! int ||
      revision <= 0 ||
      up is! bool ||
      down is! bool ||
      (!up && !down && !autoUp && !autoDown && !same) ||
      split is! bool ||
      split != opts.containsKey('download-settings')) {
    return null;
  }
  if (split) {
    // Missing download.server inherits the upload address in the core.
    if (ds is! Map ||
        !_hasServer(ds) ||
        !const {'packet-up', 'stream-up'}.contains(opts['mode'])) {
      return null;
    }
    if (same &&
        (up != down ||
            ds['server'] != proxy['server'] ||
            ds['port'] != proxy['port'] ||
            ds['servername'] != proxy['servername'] ||
            ds['host'] != opts['host'] ||
            ds['path'] != opts['path'])) {
      return null;
    }
  } else if (same || up != down || autoUp != autoDown) {
    return null;
  }

  final upload = up || same || autoUp
      ? _target(proxy, opts['host'], proxy['reality-opts'])
      : null;
  final download = !split
      ? upload
      : down || same || autoDown
      ? _target(ds, ds['host'], ds['reality-opts'] ?? proxy['reality-opts'])
      : null;
  if ((up || same || autoUp) && upload == null ||
      (down || same || autoDown) && download == null) {
    return null;
  }
  CfEndpointPair? endpoints;
  if (meta.containsKey('endpoints')) {
    final legs = meta['endpoints'];
    if (legs is! Map || legs.length != (split ? 2 : 1)) return null;
    CfEndpointRevision? leg(String key) {
      if (legs[key] case {
        'id': final String id,
        'revision': final int version,
      } when id.trim().isNotEmpty && version > 0) {
        final path = key == 'download'
            ? ds['path'] ?? opts['path']
            : opts['path'];
        final mode = opts['mode'];
        if (path != null && path is! String ||
            mode != null && mode is! String) {
          return null;
        }
        return (
          id: id,
          revision: version,
          path: path as String?,
          mode: mode as String?,
        );
      }
      return null;
    }

    final first = leg(split ? 'upload' : 'shared'),
        last = split ? leg('download') : first;
    if (first == null || last == null) return null;
    endpoints = (upload: first, download: last);
  }
  return (
    name: name,
    plan: plan,
    revision: revision,
    split: split,
    sameAddress: same,
    automatic: (upload: autoUp, download: autoDown),
    server: proxy['server'] as String,
    endpoints: endpoints,
    downloadServer: split ? ds['server'] as String : null,
    upload: up ? upload : null,
    download: down ? download : null,
  );
}

bool matchesCfChoice(Map? proxy, CfPlan original, CfPreference choice) {
  if (proxy == null) return false;
  final applied = _cfPlan(proxy);
  return applied != null &&
      applied.plan == original.plan &&
      applied.revision == original.revision &&
      applied.endpoints == original.endpoints &&
      applied.name == original.name &&
      applied.upload == original.upload &&
      applied.download == original.download &&
      applied.split == original.split &&
      applied.sameAddress == original.sameAddress &&
      (original.upload != null ||
          applied.automatic.upload == original.automatic.upload) &&
      (original.download != null ||
          applied.automatic.download == original.automatic.download) &&
      applied.server == (choice.upload ?? original.server) &&
      applied.downloadServer ==
          (original.split ? choice.download ?? original.downloadServer : null);
}

Map<String, CfPlan> cfPlans(List proxies, {bool includeDirect = false}) {
  final plans = <String, CfPlan>{};
  final names = <String>{};
  final ambiguous = <String>{};
  for (final proxy in proxies.whereType<Map>()) {
    final name = proxy['name'];
    if (name is! String) continue;
    if (!names.add(name)) ambiguous.add(name);
    final plan = _cfPlan(proxy);
    if (plan != null && (includeDirect || plan.hasCf)) plans[name] = plan;
  }
  plans.removeWhere((name, _) => ambiguous.contains(name));
  return plans;
}

// cfPlans validates the TLS endpoints and direction flags first.
({bool upload, bool download}) cfAutomaticDirections(Map proxy, CfPlan plan) {
  final meta = proxy['x-horizon-cf'] as Map;
  final opts = proxy['xhttp-opts'] as Map;
  final separate = opts['download-settings'] as Map?;
  final downAlpn = separate?.containsKey('alpn') == true
      ? separate!['alpn']
      : proxy['alpn'];
  bool onlyH2(Object? value) =>
      value is List && value.length == 1 && value.first == 'h2';
  const disabled = (upload: false, download: false);
  if (!const {'packet-up', 'stream-up'}.contains(opts['mode']) ||
      (proxy['dialer-proxy']?.toString().trim().isNotEmpty ?? false) ||
      proxy['skip-cert-verify'] == true) {
    return disabled;
  }
  final legacy = _legacyCfAuto(meta);
  bool wrapped(Map? endpoint) => const [
    'shadow-tls-opts',
    'restls-opts',
    'jls-opts',
  ].any((key) => endpoint?[key] != null);
  if (wrapped(proxy)) return disabled;
  final up = plan.upload?.port == 443 && onlyH2(proxy['alpn']);
  final down = !plan.split
      ? up
      : plan.download?.port == 443 &&
            !wrapped(separate) &&
            separate?['skip-cert-verify'] != true &&
            onlyH2(downAlpn);
  if (legacy && (plan.upload != null && !up || plan.download != null && !down)) {
    return disabled;
  }
  return (
    upload: up && (legacy || meta['auto_upload'] == true),
    download: down && (legacy || meta['auto_download'] == true),
  );
}

Map cfTransportProxy(Map proxy, CfPlan plan, CfTransport transport) {
  if (transport == CfTransport.preferH3) return proxy;
  final auto = cfAutomaticDirections(proxy, plan);
  if (!auto.upload && !auto.download) return proxy;
  final meta = Map<String, dynamic>.from(proxy['x-horizon-cf'] as Map)
    ..remove('transport');
  if (auto.upload) meta.remove('auto_upload');
  if (auto.download) meta.remove('auto_download');
  final copy = Map<String, dynamic>.from(proxy)..['x-horizon-cf'] = meta;
  final protocols = [transport.name];
  if (auto.upload) copy['alpn'] = protocols;
  if (plan.split) {
    final opts = proxy['xhttp-opts'] as Map;
    final down = opts['download-settings'] as Map;
    // A non-CF download may inherit the original upload ALPN.
    if (auto.download ||
        transport == CfTransport.h3 && !down.containsKey('alpn')) {
      copy['xhttp-opts'] = {
        ...opts,
        'download-settings': {
          ...down,
          'alpn': auto.download ? protocols : proxy['alpn'],
        },
      };
    }
  }
  return copy;
}

const cfTransportOverrideKey = 'cf-transport-override';

/// The large-profile path leaves the proxy list in Go. Carry only complete
/// choices, then check each against the actual proxy at merge time.
void applyCloudflareServerOverridesToRawConfig({
  required Map rawConfig,
  required Iterable<CfPreference> preferences,
  required int profileId,
  required String effectiveCfMode,
  CfOptimizerSettings? cfSettings,
  CfTransport transport = CfTransport.preferH3,
  bool ipv6MasterEnabled = true,
}) {
  rawConfig.remove(cfOverridesKey);
  rawConfig.remove(cfTransportOverrideKey);
  final hints = rawConfig.remove('x-flclash-cf-plans');
  if (effectiveCfMode != 'opt_in' && effectiveCfMode != 'force_global') return;
  final candidates = CfSnapshot.fromConfig(rawConfig);
  final legacyChoices = {
    for (final choice in preferences)
      if (choice.profileId == profileId &&
          choice.mode != CfMode.domain &&
          (choice.mode != CfMode.auto ||
              candidates.allows(choice.upload, choice.download)) &&
          (ipv6MasterEnabled ||
              ![
                choice.upload,
                choice.download,
              ].nonNulls.any((ip) => ip.contains(':'))) &&
          (choice.upload != null || choice.download != null))
        choice.plan: choice,
  };
  final hasProfileSystem =
      cfSettings != null && cfSettings.hasAnyProfileSelection;
  final forceTransport = transport != CfTransport.preferH3;
  if (legacyChoices.isEmpty && !hasProfileSystem && !forceTransport) return;
  final proxies = rawConfig['proxies'];
  if (proxies is! List) {
    if (forceTransport) rawConfig[cfTransportOverrideKey] = transport.name;
    if (hasProfileSystem && hints is List) {
      for (final hint in hints.whereType<Map>()) {
        final plan = hint['plan'];
        final revision = hint['revision'];
        if (plan is! String || revision is! int) continue;
        final resolved = resolveCfOverrideForNode(
          settings: cfSettings,
          nodeId: cfNodeIdOfPlan(plan),
          ipv6MasterEnabled: ipv6MasterEnabled,
        );
        if (!resolved.override) continue;
        if (resolved.ip == null) {
          legacyChoices.remove(plan);
          continue;
        }
        legacyChoices[plan] = (
          profileId: profileId,
          plan: plan,
          revision: revision,
          mode: CfMode.fixed,
          upload: hint['upload'] == true ? resolved.ip : null,
          download: hint['download'] == true ? resolved.ip : null,
        );
      }
    }
    if (legacyChoices.isNotEmpty) {
      rawConfig[cfOverridesKey] = [
        for (final choice in legacyChoices.values)
          {
            if (choice.mode == CfMode.auto) 'mode': 'auto',
            'plan': choice.plan,
            'revision': choice.revision,
            'upload': ?choice.upload,
            'download': ?choice.download,
          },
      ];
    }
    return;
  }
  final plans = cfPlans(proxies);
  final updated = List<dynamic>.of(proxies);
  var anyUpdated = false;
  for (final (index, proxy) in proxies.indexed) {
    if (proxy is! Map) continue;
    final target = plans[proxy['name']];
    if (target == null) continue;
    final rendered = cfTransportProxy(proxy, target, transport);
    if (!identical(rendered, proxy)) {
      updated[index] = rendered;
      anyUpdated = true;
    }

    String? uploadIp;
    String? downloadIp;
    bool handledByProfile = false;

    if (hasProfileSystem) {
      final nodeId = cfNodeIdOfPlan(target.plan);
      final resolved = resolveCfOverrideForNode(
        settings: cfSettings,
        nodeId: nodeId,
        ipv6MasterEnabled: ipv6MasterEnabled,
      );
      handledByProfile = resolved.override;
      if (handledByProfile) {
        if (target.upload != null) uploadIp = resolved.ip;
        if (target.download != null) downloadIp = resolved.ip;
      }
    }

    if (!handledByProfile) {
      final choice = legacyChoices[target.plan];
      if (choice == null ||
          target.revision != choice.revision ||
          (target.upload == null) != (choice.upload == null) ||
          (target.download == null) != (choice.download == null) ||
          (!target.separateAddresses && choice.upload != choice.download)) {
        continue;
      }
      uploadIp = choice.upload;
      downloadIp = choice.download;
    }

    if (uploadIp == null && downloadIp == null) continue;
    final copy = Map<String, dynamic>.from(rendered);
    if (uploadIp != null) copy['server'] = uploadIp;
    if (target.split && downloadIp != null) {
      final opts = Map<String, dynamic>.from(rendered['xhttp-opts'] as Map);
      opts['download-settings'] = {
        ...opts['download-settings'] as Map,
        'server': downloadIp,
      };
      copy['xhttp-opts'] = opts;
    }
    updated[index] = copy;
    anyUpdated = true;
  }
  if (anyUpdated) {
    rawConfig['proxies'] = updated;
  }
}

enum CfApplyResult {
  stale,
  unchanged,
  rejected,
  applied,
  verified,
  failed,
  unknown,
  restored,
  restoreFailed,
}

bool matchesCfTransport(Map? proxy, CfPlan original, CfTransport transport) {
  if (proxy == null) return false;
  final plan = _cfPlan(proxy);
  if (plan == null ||
      plan.plan != original.plan ||
      plan.revision != original.revision ||
      plan.split != original.split ||
      plan.sameAddress != original.sameAddress ||
      plan.upload != original.upload ||
      plan.download != original.download) {
    return false;
  }
  if (transport == CfTransport.preferH3) {
    final auto = cfAutomaticDirections(proxy, plan);
    return (auto.upload || auto.download) &&
        plan.automatic == original.automatic;
  }
  if (plan.upload != null && plan.automatic.upload ||
      plan.download != null && plan.automatic.download) {
    return false;
  }
  bool matches(Object? value) =>
      value is List && value.length == 1 && value.single == transport.name;
  return (plan.upload == null ||
          !original.automatic.upload ||
          matches(proxy['alpn'])) &&
      (!plan.split ||
          plan.download == null ||
          !original.automatic.download ||
          matches(proxy['xhttp-opts']['download-settings']['alpn']));
}

Future<CfApplyResult> commitCfTransport({
  required CfTransport previous,
  required CfTransport next,
  required bool Function(CfTransport) current,
  required void Function(CfTransport) save,
  required Future<bool?> Function(CfTransport) apply,
}) async {
  if (!current(previous)) return CfApplyResult.stale;
  save(next);
  final applied = await apply(next);
  if (!current(next)) return CfApplyResult.stale;
  if (applied == true) return CfApplyResult.applied;
  if (applied == null) return CfApplyResult.unknown;
  save(previous);
  final restored = await apply(previous);
  if (!current(previous)) return CfApplyResult.stale;
  return restored == true
      ? CfApplyResult.restored
      : CfApplyResult.restoreFailed;
}

/// A null confirmation is inconclusive. Only an explicit failure can trigger
/// the single automatic recovery, and only on the same network and profile.
Future<CfApplyResult> commitCfChoice({
  required CfPreference? previous,
  required CfPreference next,
  required bool Function(CfPreference?) current,
  required void Function(CfPreference) save,
  Future<bool> Function()? confirmPlan,
  required Future<bool> Function(CfPreference) running,
  required Future<bool?> Function(CfPreference) apply,
  required Future<bool?> Function() verify,
  Future<({bool accepted, bool previousHealthy})> Function()? checkCandidate,
}) async {
  if (!current(previous)) return CfApplyResult.stale;
  final sameAddress =
      previous?.upload == next.upload && previous?.download == next.download;
  // A failed manual apply keeps the preference, not a receipt from the core.
  final alreadyApplied = sameAddress && await running(next);
  if (!current(previous)) return CfApplyResult.stale;
  var restorePreviousAuto = false;
  if (!alreadyApplied && checkCandidate != null) {
    final check = await checkCandidate();
    if (!current(previous)) return CfApplyResult.stale;
    if (!check.accepted) return CfApplyResult.rejected;
    if (check.previousHealthy &&
        previous != null &&
        previous.mode == CfMode.auto) {
      restorePreviousAuto = await running(previous);
      if (!current(previous)) return CfApplyResult.stale;
    }
  }
  if (confirmPlan != null && (!await confirmPlan() || !current(previous))) {
    return CfApplyResult.stale;
  }
  if (previous != next) save(next);
  if (alreadyApplied) return CfApplyResult.unchanged;
  final applied = await apply(next);
  if (!current(next)) return CfApplyResult.stale;
  if (applied == null) return CfApplyResult.unknown;
  if (next.mode != CfMode.auto) {
    return applied ? CfApplyResult.applied : CfApplyResult.failed;
  }
  if (applied) {
    final connected = await verify();
    if (!current(next)) return CfApplyResult.stale;
    if (connected == null) return CfApplyResult.applied;
    if (connected) return CfApplyResult.verified;
  }
  final fallback =
      previous != null && (previous.mode != CfMode.auto || restorePreviousAuto)
      ? previous
      : (
          profileId: next.profileId,
          plan: next.plan,
          revision: next.revision,
          mode: CfMode.auto,
          upload: null,
          download: null,
        );
  if (confirmPlan != null && (!await confirmPlan() || !current(next))) {
    return CfApplyResult.stale;
  }
  save(fallback);
  final restored = await apply(fallback);
  if (!current(fallback)) return CfApplyResult.stale;
  if (restored == null) return CfApplyResult.unknown;
  return restored ? CfApplyResult.restored : CfApplyResult.restoreFailed;
}
