import 'package:collection/collection.dart';
import 'package:fl_clash/common/common.dart';
import 'package:fl_clash/enum/enum.dart';
import 'package:fl_clash/models/core.dart';
import 'package:fl_clash/providers/providers.dart';
import 'package:flutter/foundation.dart' show immutable;
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'cf_optimizer.dart';
import 'managed_surface.dart';
import 'port_state.dart';
import 'ports.dart';
import 'state.dart';

const _stringListEq = ListEquality<String>();
const _proxyMetaListEq = ListEquality<ProfileProxyMeta>();

@immutable
class MyPlanProfileOverlay {
  final MyPlanPortSettings ports;
  final List<String> antiLoopRules;
  final List<ProfileProxyMeta> proxyMeta;
  final String cfPolicyMode;
  final int? profileId;
  final bool ipv6MasterEnabled;
  final bool managed;

  const MyPlanProfileOverlay({
    this.ports = const MyPlanPortSettings(),
    this.antiLoopRules = const [],
    this.proxyMeta = const [],
    this.cfPolicyMode = 'opt_in',
    this.profileId,
    this.ipv6MasterEnabled = true,
    this.managed = false,
  });

  @override
  bool operator ==(Object other) {
    return other is MyPlanProfileOverlay &&
        other.ports == ports &&
        _stringListEq.equals(other.antiLoopRules, antiLoopRules) &&
        _proxyMetaListEq.equals(other.proxyMeta, proxyMeta) &&
        other.cfPolicyMode == cfPolicyMode &&
        other.profileId == profileId &&
        other.managed == managed &&
        other.ipv6MasterEnabled == ipv6MasterEnabled;
  }

  @override
  int get hashCode => Object.hash(
    ports,
    _stringListEq.hash(antiLoopRules),
    _proxyMetaListEq.hash(proxyMeta),
    cfPolicyMode,
    profileId,
    ipv6MasterEnabled,
    managed,
  );
}

@immutable
class MyPlanSetupContext {
  final MyPlanPortSettings ports;
  final String cfPolicyMode;
  final int? profileId;
  final bool ipv6MasterEnabled;
  final bool managed;

  const MyPlanSetupContext({
    this.ports = const MyPlanPortSettings(),
    this.cfPolicyMode = 'off',
    this.profileId,
    this.ipv6MasterEnabled = true,
    this.managed = false,
  });

  MyPlanProfileOverlay? toOverlay({
    List<String> antiLoopRules = const [],
    List<ProfileProxyMeta> proxyMeta = const [],
  }) {
    if (!managed && !ports.hasAnyActiveOverlay && ipv6MasterEnabled) {
      return null;
    }
    return MyPlanProfileOverlay(
      ports: ports,
      managed: managed,
      antiLoopRules: antiLoopRules,
      proxyMeta: proxyMeta,
      cfPolicyMode: cfPolicyMode,
      profileId: profileId,
      ipv6MasterEnabled: ipv6MasterEnabled,
    );
  }

  @override
  bool operator ==(Object other) {
    return other is MyPlanSetupContext &&
        other.ports == ports &&
        other.cfPolicyMode == cfPolicyMode &&
        other.profileId == profileId &&
        other.managed == managed &&
        other.ipv6MasterEnabled == ipv6MasterEnabled;
  }

  @override
  int get hashCode =>
      Object.hash(ports, cfPolicyMode, profileId, ipv6MasterEnabled, managed);
}

Future<MyPlanSetupContext> readMyPlanSetupContext(
  Ref ref,
  int? profileId,
) async {
  if (ref.read(safeModeProvider)) {
    return const MyPlanSetupContext();
  }
  final ports = ref.read(myPlanPortSettingsProvider);
  final ipv6MasterEnabled = ref.read(
    patchClashConfigProvider.select((c) => c.ipv6),
  );
  if (profileId == null) {
    return MyPlanSetupContext(
      ports: ports,
      ipv6MasterEnabled: ipv6MasterEnabled,
    );
  }
  String? profileUrl;
  for (final item in ref.read(profilesProvider)) {
    if (item.id == profileId) {
      profileUrl = item.url;
      break;
    }
  }
  final device = deviceProfileId(profileId, profileUrl);
  final session = ref.read(myPlanSessionProvider);
  final dashboard =
      device != null &&
          session != null &&
          session.grant?.profileUrl == profileUrl
      ? myPlanDashboardProvider(session)
      : null;
  final nodes = dashboard != null && ref.exists(dashboard)
      ? ref.read(dashboard).value?.nodes
      : null;
  final cfMeta = await MyPlanCfHeaderCache.instance.load(
    profileId,
    url: profileUrl,
  );
  final optimizer = ports.optimizerFor(device);
  final allowTransport =
      device != null &&
      ref.read(currentProfileIdProvider) == profileId &&
      ref.read(horizonAdvancedProvider);
  return MyPlanSetupContext(
    ports: device == null
        ? ports
        : ports.copyWith(
            cfOptimizerSettings: allowTransport
                ? optimizer
                : optimizer.copyWith(transport: CfTransport.preferH3),
            nodeIpVersionOverrides: ports.nodeVersionsFor(device),
            localRouting: ports.localRouting.withActiveProfile(
              null,
              nodeDisplayNames: {
                if (nodes != null)
                  for (final node in nodes)
                    node.nodeId: node.countryEmoji.isEmpty
                        ? node.name
                        : '${node.countryEmoji} ${node.name}',
              },
            ),
          ),
    profileId: profileId,
    managed:
        ref.read(myPlanManagedActiveProvider) &&
        ref.read(currentProfileIdProvider) == profileId,
    cfPolicyMode: cfMeta?.mode ?? 'off',
    ipv6MasterEnabled: ipv6MasterEnabled,
  );
}

Mode applyMyPlanModeCoercion(Ref ref, Mode mode) {
  if (ref.read(safeModeProvider) || mode == Mode.rule) {
    return mode;
  }
  final ports = ref.read(myPlanPortSettingsProvider);
  final forceRuleMode =
      ref.read(myPlanManagedActiveProvider) ||
      ports.hasAnyEnabled ||
      ports.localRouting.hasActiveAndroidGlobalOverride;
  return forceRuleMode ? Mode.rule : mode;
}

List<String> applyMyPlanOverlayToRawConfig({
  required MyPlanProfileOverlay? overlay,
  required bool safeMode,
  required Map<dynamic, dynamic> rawConfig,
  required List<String> rules,
  required Mode realMode,
  required String? defaultExitTarget,
  required String Function(String name, String url) resolveRuleProviderPath,
}) {
  // This private merge instruction may only originate in local settings.
  rawConfig.remove(cfTransportOverrideKey);
  if (safeMode ||
      overlay == null ||
      (!overlay.managed &&
          !overlay.ports.hasAnyActiveOverlay &&
          overlay.ipv6MasterEnabled)) {
    return rules;
  }
  if (overlay.managed) {
    rawConfig['x-my-plan-managed'] = true;
  }
  final myPlanPorts = overlay.ports;
  var nextRules = rules;
  final globalTarget = overlay.managed
      ? defaultExitTarget ?? 'REJECT'
      : _resolveMyPlanGlobalTarget(defaultExitTarget, nextRules);
  applyNodeIpVersionOverridesToRawConfig(
    rawConfig: rawConfig,
    ipv6MasterEnabled: overlay.ipv6MasterEnabled,
    nodeIpVersionOverrides: myPlanPorts.nodeIpVersionOverrides,
    nodeDisplayNames: myPlanPorts.localRouting.nodeDisplayNames,
  );
  if (overlay.profileId case final id?) {
    applyCloudflareServerOverridesToRawConfig(
      rawConfig: rawConfig,
      preferences: myPlanPorts.cfPreferences,
      profileId: id,
      effectiveCfMode: overlay.cfPolicyMode,
      cfSettings: myPlanPorts.cfOptimizerSettings,
      transport: overlay.managed && myPlanPorts.deviceOptimizers.containsKey(id)
          ? myPlanPorts.cfOptimizerSettings.transport
          : CfTransport.preferH3,
      ipv6MasterEnabled: overlay.ipv6MasterEnabled,
    );
  }
  final basePrefixCount = countMyPlanAntiLoopPrefixRules(nextRules);
  final effectiveAntiLoopRules = basePrefixCount > 0
      ? nextRules.take(basePrefixCount).toList()
      : overlay.antiLoopRules;
  if (myPlanPorts.localRouting.hasAnyActiveRule) {
    nextRules = applyMyPlanLocalRoutingOverlay(
      localRouting: myPlanPorts.localRouting,
      separateRulePort: overlay.managed && myPlanPorts.ruleEnabled,
      baseRules: nextRules,
      globalTarget: globalTarget,
      rawConfig: rawConfig,
      nodeDisplayNames: myPlanPorts.localRouting.nodeDisplayNames,
      baseAntiLoopRules: overlay.antiLoopRules,
      proxyMeta: overlay.proxyMeta,
      globalPortDirectExceptions: myPlanPorts.globalPortDirectExceptions,
      directPortProxyExceptions: myPlanPorts.directPortProxyExceptions,
      resolveRuleProviderPath: resolveRuleProviderPath,
    );
    if (myPlanPorts.localRouting.hasActiveAndroidGlobalOverride) {
      rawConfig['mode'] = Mode.rule.name;
    }
  }
  if (myPlanPorts.hasAnyEnabled) {
    const managedNames = {'my-plan-global', 'my-plan-rule', 'my-plan-direct'};
    final existingListeners = rawConfig['listeners'] is List
        ? [
            for (final item in rawConfig['listeners'] as List)
              if (item is! Map || !managedNames.contains(item['name'])) item,
          ]
        : <dynamic>[];
    rawConfig['listeners'] = [
      ...existingListeners,
      if (myPlanPorts.globalEnabled)
        {
          'name': 'my-plan-global',
          'type': 'mixed',
          'port': myPlanPorts.globalPort,
          'listen': '127.0.0.1',
          'rule': myPlanGlobalPortSubRuleName,
          'udp': true,
        },
      if (myPlanPorts.ruleEnabled)
        {
          'name': 'my-plan-rule',
          'type': 'mixed',
          'port': myPlanPorts.rulePort,
          'listen': '127.0.0.1',
          'udp': true,
        },
      if (myPlanPorts.directEnabled)
        {
          'name': 'my-plan-direct',
          'type': 'mixed',
          'port': myPlanPorts.directPort,
          'listen': '127.0.0.1',
          'rule': myPlanDirectPortSubRuleName,
          'udp': true,
        },
    ];
    final existingSubRules = rawConfig['sub-rules'] is Map
        ? Map<String, dynamic>.from(rawConfig['sub-rules'] as Map)
        : <String, dynamic>{};
    existingSubRules.remove(myPlanGlobalPortSubRuleName);
    existingSubRules.remove(myPlanDirectPortSubRuleName);
    if (myPlanPorts.globalEnabled) {
      existingSubRules[myPlanGlobalPortSubRuleName] =
          buildMyPlanGlobalPortSubRules(
            globalTarget: globalTarget,
            antiLoopRules: effectiveAntiLoopRules,
            directExceptions: [
              ...myPlanPorts.globalPortDirectExceptions,
              if (myPlanPorts.localRouting.syncExceptionsWithPortsAndLocal) ...[
                ...myPlanPorts.localRouting.androidGlobalDirectExceptions,
                ...myPlanPorts.localRouting.localDirectEntries,
              ],
            ],
          );
    }
    if (myPlanPorts.directEnabled) {
      existingSubRules[myPlanDirectPortSubRuleName] =
          buildMyPlanDirectPortSubRules(
            globalTarget: globalTarget,
            proxyExceptions: [
              ...myPlanPorts.directPortProxyExceptions,
              if (myPlanPorts.localRouting.syncExceptionsWithPortsAndLocal) ...[
                ...myPlanPorts.localRouting.androidDirectProxyExceptions,
                ...myPlanPorts.localRouting.localProxyEntries,
              ],
            ],
          );
    }
    if (existingSubRules.isNotEmpty) {
      rawConfig['sub-rules'] = existingSubRules;
    } else {
      rawConfig.remove('sub-rules');
    }
  }
  if (overlay.managed || myPlanPorts.hasAnyEnabled) {
    rawConfig['mode'] = Mode.rule.name;
    if (!myPlanPorts.localRouting.hasActiveAndroidGlobalOverride &&
        (realMode == Mode.global || realMode == Mode.direct)) {
      final modeRule = realMode == Mode.global
          ? 'NOT,((IN-NAME,my-plan-rule)),${overlay.managed ? globalTarget : 'GLOBAL'}'
          : 'NOT,((IN-NAME,my-plan-rule)),DIRECT';
      final antiLoopPrefix = countMyPlanAntiLoopPrefixRules(nextRules);
      nextRules = [
        ...nextRules.take(antiLoopPrefix),
        modeRule,
        ...nextRules.skip(antiLoopPrefix),
      ];
    }
  }
  return nextRules;
}

String _resolveMyPlanGlobalTarget(String? matchTarget, List<String> rules) {
  const nonProxyTargets = {
    'DIRECT',
    'REJECT',
    'REJECT-DROP',
    'PASS',
    'PASS-RULE',
    'COMPATIBLE',
  };
  for (final candidate in [matchTarget, lastMatchTarget(rules)]) {
    final trimmed = candidate?.trim();
    if (trimmed != null &&
        trimmed.isNotEmpty &&
        !nonProxyTargets.contains(trimmed.toUpperCase())) {
      return trimmed;
    }
  }
  return 'GLOBAL';
}
