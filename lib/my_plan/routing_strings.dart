import 'package:flutter/widgets.dart';

import 'outbound_transport.dart';
import 'routing_sync.dart';
import 'routing_tree_models.dart';

String formatMyPlanSceneLabel(String sceneKey, {bool isZh = true}) {
  return switch (sceneKey) {
    'Final' => isZh ? '漏网之鱼' : 'Unmatched traffic',
    'AdBlock' => isZh ? '广告' : 'Ads',
    'CN-Direct' => isZh ? '国内网站' : 'China sites',
    'AI-Anthropic' => 'Claude (Anthropic)',
    'AI-OpenAI' => 'OpenAI',
    'AI-Gemini' => 'Gemini',
    'AI-Others' => isZh ? '其他 AI' : 'Other AI',
    'YouTube' => 'YouTube',
    'Google' => 'Google',
    'GitHub' => 'GitHub',
    'Academic' => isZh ? '学术资源' : 'Academic',
    'CDN' => isZh ? '静态资源（CDN）' : 'CDN assets',
    'Telegram' => 'Telegram',
    'Social' => isZh ? '社交平台' : 'Social',
    'Media' => isZh ? '流媒体' : 'Streaming',
    'Games' => isZh ? '游戏' : 'Games',
    _ => sceneKey,
  };
}

String formatMyPlanSceneActionLabel(String action, {bool isZh = true}) {
  return switch (action) {
    'inherit' => isZh ? '跟随默认' : 'Follow default',
    'direct' => isZh ? '本地直连' : 'Local direct',
    'reject' => isZh ? '拦截' : 'Block',
    'custom' => isZh ? '指定线路' : 'Choose route',
    _ => action,
  };
}

String formatMyPlanProtocolLabel(String protocol) {
  return switch (protocol) {
    'auto' => '自动',
    'xhttp' => 'XHTTP',
    'xhttp-h3' => 'XHTTP-H3',
    'xhttp-cf' => 'XHTTP-CF',
    'mieru' => 'Mieru',
    _ => protocol.toUpperCase(),
  };
}

String formatMyPlanXhttpModeLabel(String mode, {bool isZh = true}) {
  return switch (mode.trim().toLowerCase()) {
    'local' => isZh ? '本节点直连' : 'Direct Local',
    'h3' => 'HTTP/3',
    'cf_cdn' => isZh ? 'CF 代理' : 'CF Proxy',
    'remote_host' => isZh ? '分离前门' : 'Split Front',
    _ => isZh ? '跟随节点默认' : 'Node Default',
  };
}

String formatMyPlanXhttpPresetLabel(String preset, {bool isZh = true}) {
  return switch (preset.trim().toLowerCase()) {
    'direct' => isZh ? '直连' : 'Direct',
    'relay' => isZh ? '中转' : 'Relay',
    'custom' => isZh ? '自定义' : 'Custom',
    _ => isZh ? '自动推荐' : 'Recommended',
  };
}

String formatMyPlanXhttpDoorLabel(String kind, {bool isZh = true}) {
  return switch (kind.trim().toLowerCase()) {
    'direct_reality' => isZh ? '直连 REALITY' : 'Direct REALITY',
    'direct_tls' => isZh ? '直连 TLS' : 'Direct TLS',
    'cf' => isZh ? 'Cloudflare 优选' : 'Cloudflare',
    _ => kind,
  };
}

String formatMyPlanXhttpAlpnShortLabel(String alpn, {bool isZh = true}) {
  return switch (alpn.trim().toLowerCase()) {
    'h2' => 'H2',
    'h3' => 'H3',
    _ => isZh ? '自动' : 'Auto',
  };
}

String formatMyPlanXhttpAlpnOptionLabel(String alpn, {bool isZh = true}) {
  return switch (alpn.trim().toLowerCase()) {
    'h2' => 'HTTP/2',
    'h3' => 'HTTP/3 (QUIC)',
    _ => isZh ? '自动（优先 H3）' : 'Auto (H3 first)',
  };
}

String formatMyPlanXhttpTransportSummary(
  MyPlanXhttpTransport transport, {
  MyPlanNodeXhttpCapabilities? capabilities,
  bool isZh = true,
}) {
  if (!transport.isCustom) {
    return formatMyPlanXhttpPresetLabel(transport.preset, isZh: isZh);
  }
  String formatEndpoint(
    MyPlanXhttpTransportEndpoint endpoint, {
    required bool isUplink,
  }) {
    if (isUplink && endpoint.kind == 'relay_node') {
      final relay = capabilities?.relayUplinkById(endpoint.relayNodeId);
      final name = relay?.name ?? endpoint.relayNodeId;
      final label = name.isNotEmpty ? name : (isZh ? '中转节点' : 'Relay');
      return isZh ? '$label 上行' : '$label up';
    }
    final door = formatMyPlanXhttpDoorLabel(endpoint.kind, isZh: isZh);
    final alpn = formatMyPlanXhttpAlpnShortLabel(
      endpoint.effectiveAlpn,
      isZh: isZh,
    );
    return '$door ($alpn)';
  }

  if (!transport.split) {
    final endpoint = transport.downlink ?? transport.uplink;
    if (endpoint == null) {
      return isZh ? '自定义' : 'Custom';
    }
    final label = formatEndpoint(endpoint, isUplink: false);
    if (!transport.sameAddress) return label;
    return isZh ? '$label · 分开连接' : '$label · Separate connections';
  }

  final parts = <String>[
    if (transport.uplink case final up?) formatEndpoint(up, isUplink: true),
    if (transport.downlink case final down?)
      formatEndpoint(down, isUplink: false),
  ];
  return parts.isEmpty ? (isZh ? '自定义' : 'Custom') : parts.join(' / ');
}

String formatMyPlanIspPreferenceLabel(String value, {bool isZh = true}) {
  return switch (value.trim().toLowerCase()) {
    'ct' => isZh ? '中国电信' : 'China Telecom',
    'cu' => isZh ? '中国联通' : 'China Unicom',
    'cm' => isZh ? '中国移动' : 'China Mobile',
    _ => isZh ? '自动（三网综合）' : 'Auto (All ISPs)',
  };
}

String? formatMyPlanNodeQualityLine(
  MyPlanRoutingTreeNodeOption? option, {
  bool isZh = true,
}) {
  if (option == null) {
    return null;
  }
  final quality = option.komariQuality;
  final decision = option.autoDecision;
  if (quality == null && decision == null) {
    return null;
  }

  final parts = <String>[];
  if (option.routeClass == 'cn2_gia') {
    parts.add('CN2 GIA');
  }

  if (quality != null) {
    final preferV6 = decision?.selectedIpFamily.toLowerCase() == 'ipv6';
    final useV6 =
        (preferV6 && quality.ipv6 != null) ||
        (quality.ipv4 == null && quality.ipv6 != null);
    final stack = useV6 ? quality.ipv6 : quality.ipv4;
    if (stack != null) {
      final ispShort = switch (quality.isp.trim().toLowerCase()) {
        'ct' => isZh ? '电信' : 'CT',
        'cu' => isZh ? '联通' : 'CU',
        'cm' => isZh ? '移动' : 'CM',
        _ => '',
      };
      final familyTag = useV6 ? 'v6' : '';
      final prefix = [
        if (ispShort.isNotEmpty) ispShort,
        if (familyTag.isNotEmpty) familyTag,
      ].join(' ');
      final rttText = '${stack.avgRttMs.round()}ms';
      final lossText = stack.lossPct == stack.lossPct.roundToDouble()
          ? '${stack.lossPct.round()}%'
          : '${stack.lossPct.toStringAsFixed(1)}%';
      parts.add(
        prefix.isNotEmpty
            ? '$prefix $rttText / $lossText'
            : '$rttText / $lossText',
      );
    }
  }

  final channel = decision?.selectedChannel.trim().toLowerCase() ?? '';
  if (channel.isNotEmpty) {
    final channelLabel = switch (channel) {
      'direct_reality' || 'direct_tls' || 'direct' => isZh ? '推荐直连' : 'Direct',
      'cf' || 'cf_cdn' || 'xhttp-cf' => isZh ? '推荐 CF' : 'CF',
      'relay' || 'relay_node' => isZh ? '推荐中转' : 'Relay',
      'h3' || 'xhttp-h3' => isZh ? '推荐 H3' : 'H3',
      _ => isZh ? '推荐 ${decision!.selectedChannel}' : decision!.selectedChannel,
    };
    parts.add(channelLabel);
  }

  if (parts.isEmpty) {
    return null;
  }
  return parts.join(' / ');
}

String formatMyPlanExitModeLabel(String exitMode, {bool isZh = true}) {
  return switch (exitMode) {
    'direct' => isZh ? '直接上网' : 'Direct exit',
    'warp' => 'CF WARP',
    'egress' => isZh ? '其他出口节点' : 'Another node',
    _ => exitMode,
  };
}

String formatMyPlanEntryKindLabel(String entryKind, {bool isZh = true}) {
  return switch (entryKind) {
    'external' => isZh ? '外部节点' : 'External',
    _ => isZh ? '托管节点' : 'Managed',
  };
}

String formatMyPlanExternalProtocolLabel(String protocol) {
  return switch (protocol.trim().toLowerCase()) {
    'vless' => 'VLESS',
    'vmess' => 'VMess',
    'trojan' => 'Trojan',
    'ss' => 'Shadowsocks',
    'hysteria2' => 'Hysteria2',
    'tuic' => 'TUIC',
    'wireguard' => 'WireGuard',
    'socks5' => 'SOCKS5',
    'http' => 'HTTP',
    _ => protocol.toUpperCase(),
  };
}

String formatMyPlanExternalNetworkOptionLabel(
  String network, {
  bool isZh = true,
}) {
  return switch (network.trim().toLowerCase()) {
    '' => isZh ? '默认' : 'Default',
    'tcp' => 'TCP',
    'ws' => 'WebSocket',
    'grpc' => 'gRPC',
    'xhttp' => 'XHTTP',
    'http' => 'HTTP',
    'h2' => 'HTTP/2',
    _ => network,
  };
}

String formatMyPlanVmessCipherOptionLabel(String cipher) {
  return switch (cipher.trim().toLowerCase()) {
    'auto' => 'auto',
    'aes-128-gcm' => 'aes-128-gcm',
    'chacha20-poly1305' => 'chacha20',
    'none' => 'none',
    'zero' => 'zero',
    _ => cipher,
  };
}

String formatMyPlanSsCipherOptionLabel(String cipher) {
  return switch (cipher.trim().toLowerCase()) {
    'aes-128-gcm' => 'aes-128-gcm',
    'aes-256-gcm' => 'aes-256-gcm',
    'chacha20-poly1305' => 'chacha20-poly',
    'chacha20-ietf-poly1305' => 'chacha20-ietf',
    'xchacha20-ietf-poly1305' => 'xchacha20',
    '2022-blake3-aes-128-gcm' => '2022-aes-128',
    '2022-blake3-aes-256-gcm' => '2022-aes-256',
    '2022-blake3-chacha20-poly1305' => '2022-chacha20',
    _ => cipher,
  };
}

String formatMyPlanHy2ObfsOptionLabel(String obfs, {bool isZh = true}) {
  return switch (obfs.trim().toLowerCase()) {
    'salamander' => 'salamander',
    _ => isZh ? '无' : 'None',
  };
}

String formatMyPlanTuicCcOptionLabel(String cc, {bool isZh = true}) {
  return switch (cc.trim().toLowerCase()) {
    '' => isZh ? '默认' : 'Default',
    'bbr' => 'BBR',
    'cubic' => 'Cubic',
    'new_reno' => 'NewReno',
    _ => cc,
  };
}

String formatMyPlanTuicUdpModeOptionLabel(String mode, {bool isZh = true}) {
  return switch (mode.trim().toLowerCase()) {
    '' => isZh ? '默认' : 'Default',
    'native' => 'Native',
    'quic' => 'QUIC',
    _ => mode,
  };
}

String formatMyPlanCustomRuleFormatLabel(String format) {
  return switch (format.trim().toLowerCase()) {
    'srs' => 'SRS',
    'mrs' => 'MRS',
    'list' => 'List',
    _ => format.toUpperCase(),
  };
}

String formatMyPlanCustomRuleBehaviorLabel(
  String behavior, {
  bool isZh = true,
}) {
  return switch (behavior.trim().toLowerCase()) {
    'domain' => isZh ? '域名' : 'Domain',
    'ipcidr' => 'IP/CIDR',
    'classical' => isZh ? '复合' : 'Classical',
    _ => behavior,
  };
}

String formatMyPlanParentGroupOptionLabel(String groupKey, {bool isZh = true}) {
  return switch (groupKey.trim()) {
    '' => isZh ? '默认分组' : 'Default',
    'ai' => isZh ? 'AI 策略' : 'AI Policies',
    'overseas' => isZh ? '其他境外' : 'Overseas',
    'basic_cn' => isZh ? '基础与国内直连' : 'Basic & CN',
    'ai_overseas' => isZh ? 'AI 策略' : 'AI Policies',
    'google_services' => isZh ? 'Google 服务' : 'Google',
    'work_dev' => isZh ? '工作与学术' : 'Work & Dev',
    'social_media' => isZh ? '流媒体与日常' : 'Media & Daily',
    'AdBlock' ||
    'CN-Direct' ||
    'YouTube' ||
    'Google' ||
    'GitHub' ||
    'Academic' ||
    'CDN' ||
    'Telegram' ||
    'Social' ||
    'Media' ||
    'Games' => formatMyPlanSceneLabel(groupKey.trim(), isZh: isZh),
    _ => groupKey,
  };
}

class MyPlanRoutingStrings {
  final bool isZh;

  const MyPlanRoutingStrings._({required this.isZh});

  String get globalEntryTitle => isZh ? '全局智能分流' : 'Global Smart Routing';

  String get globalScopeFooter => isZh
      ? '保存后同步到云端，对所有订阅设备生效。'
      : 'Saved settings sync to all subscribed devices.';

  String globalSummary({
    required bool sshPort22Direct,
    required int directCount,
    int proxyCount = 0,
    required int customAiCount,
  }) {
    return [
      isZh ? '所有订阅设备' : 'All subscribed devices',
      if (sshPort22Direct) isZh ? 'SSH 22 直连' : 'SSH 22 direct',
      if (directCount > 0) isZh ? '直连 $directCount 条' : '$directCount direct',
      if (proxyCount > 0) isZh ? '代理 $proxyCount 条' : '$proxyCount proxy',
      if (customAiCount > 0) isZh ? 'AI $customAiCount 项' : '$customAiCount AI',
    ].join(' / ');
  }

  String get bypassManagedNodeIpsTitle =>
      isZh ? '托管节点 IP 直连' : 'Bypass proxy for managed node IPs';

  String get bypassManagedNodeIpsSubtitle =>
      isZh ? '避免代理回环导致断连' : 'Avoid connection loops.';

  String get sshPort22DirectTitle =>
      isZh ? '22 端口直连（SSH）' : 'Direct on port 22 (SSH)';

  String get globalDirectEntriesTitle => isZh ? '直连规则' : 'Direct rules';

  String get globalProxyEntriesTitle => isZh ? '强制代理规则' : 'Proxy rules';

  String get globalProxyEntriesHelper => isZh
      ? '优先于内置直连规则，使用默认代理。'
      : 'Overrides built-in direct rules and uses the default proxy.';

  String get advancedPrivacySectionTitle =>
      isZh ? '隐私与解析策略' : 'Privacy & Resolution';

  String get privacyPolicyFooter => isZh
      ? 'STUN 和 GeoIP 设置可降低 IP 和域名泄漏风险。业务 IPv6 不影响与节点的连接。'
      : 'STUN and GeoIP settings can reduce IP and DNS leaks. Traffic IPv6 does not affect node connections.';

  String get stunPolicyTitle =>
      isZh ? 'STUN / WebRTC 隔离' : 'STUN / WebRTC Policy';

  String get stunPolicyHelper => isZh
      ? '降低 WebRTC 泄漏公网 IP 的风险'
      : 'Reduce the risk of exposing your IP via WebRTC.';

  String stunPolicyLabel(String policy) => switch (policy) {
    'cn_direct_else_proxy' => isZh ? '国内直连海外代理' : 'CN / Proxy',
    'cn_direct_else_reject' => isZh ? '国内直连海外拦截' : 'CN / Block',
    'direct_all' => isZh ? '全部直连' : 'Direct All',
    _ => policy,
  };

  String stunPolicyDescription(String policy) => switch (policy) {
    'cn_direct_else_proxy' =>
      isZh ? '国内直连，海外代理' : 'Direct in China, proxy elsewhere',
    'cn_direct_else_reject' =>
      isZh ? '国内直连，海外拦截' : 'Direct in China, block elsewhere',
    _ => stunPolicyLabel(policy),
  };

  String get cnGeoipModeTitle => isZh ? '国内 GeoIP 匹配' : 'CN GeoIP Match';

  String get cnGeoipModeHelper =>
      isZh ? '降低海外域名泄漏风险' : 'Controls GEOIP,CN DNS resolution behavior.';

  String cnGeoipModeLabel(String mode) => switch (mode) {
    'standard' => isZh ? '标准模式' : 'Standard',
    'no_resolve' => isZh ? '免解析模式' : 'No-Resolve',
    'strict_geosite_only' => isZh ? '仅国内站点' : 'Geosite Only',
    _ => mode,
  };

  String get clientIpv6EnabledTitle => isZh ? '业务流量 IPv6' : 'IPv6 traffic';

  String get clientIpv6EnabledHelper =>
      isZh ? '不影响客户端与节点间的 IPv6 传输' : 'Does not affect IPv6 node transport.';

  String get privacyCheckIntervalTitle => isZh ? '定期巡检周期' : 'Check Interval';

  String get privacyCheckIntervalHelper =>
      isZh ? '自动检测本机 DNS 和 STUN' : 'Check DNS and STUN on this device.';

  String privacyCheckIntervalLabel(int hours) => switch (hours) {
    0 => isZh ? '关闭' : 'Off',
    6 => isZh ? '每 6 小时' : 'Every 6h',
    24 => isZh ? '每 24 小时' : 'Every 24h',
    168 => isZh ? '每 7 天' : 'Every 7d',
    _ => isZh ? '每 $hours 小时' : 'Every ${hours}h',
  };

  String get ispPreferenceTitle => isZh ? '宽带运营商偏好' : 'ISP Preference';

  String ispPreferenceLabel(String isp) => switch (isp.trim().toLowerCase()) {
    'ct' => isZh ? '电信' : 'CT',
    'cu' => isZh ? '联通' : 'CU',
    'cm' => isZh ? '移动' : 'CM',
    _ => isZh ? '自动' : 'Auto',
  };

  String get privacyProbeSectionTitle =>
      isZh ? '隐私泄漏检测' : 'Privacy Diagnostics';

  String get privacyProbeRunNowButton => isZh ? '立即检测' : 'Run Check Now';

  String get privacyProbeRunningLabel => isZh ? '正在检测...' : 'Probing...';

  String get privacyProbeNeverRun => isZh ? '尚未检测' : 'No checks yet';

  String get privacyProbeDomesticStunTitle =>
      isZh ? '国内 STUN（IPv4 对照）' : 'Domestic STUN (IPv4)';

  String get privacyProbeOverseasStunTitle =>
      isZh ? '海外 STUN（IPv4）' : 'Overseas STUN (IPv4)';

  String get privacyProbeOverseasIpv6StunTitle =>
      isZh ? '海外 STUN（IPv6）' : 'Overseas STUN (IPv6)';

  String get privacyProbeDnsTitle =>
      isZh ? '海外域名 DNS（IPv4 / IPv6）' : 'Overseas DNS (IPv4 / IPv6)';

  String get privacyProbeServerAuditTitle => isZh ? '云端订阅审计' : 'Cloud Audit';

  String get privacyProbeLastCheckedTitle => isZh ? '最近检测时间' : 'Last Checked';

  String get privacyProbeEditAdvancedEntries =>
      isZh ? '全局直连 / 代理与 AI 路由' : 'Global Direct / Proxy & AI Routes';

  String privacyStatusLabel(String status) => switch (status) {
    'pass' => isZh ? '通过' : 'Pass',
    'warn' => isZh ? '告警' : 'Warn',
    'fail' => isZh ? '未通过' : 'Fail',
    'none' => isZh ? '未检测' : 'None',
    _ => status,
  };

  String get entriesHint => isZh
      ? '每行一条，支持 IP、CIDR、域名或 host:port（如 dev.example.com:2222）'
      : 'One per line: IP, CIDR, domain, or host:port (e.g. dev.example.com:2222)';

  String invalidEntryError(String entry) => isZh
      ? '规则条目格式无效：$entry'
      : 'Invalid host, CIDR, or host:port entry: $entry';

  String get globalAiSectionTitle => isZh ? 'AI 默认路由策略' : 'Default AI Routing';

  String aiSlotTitle(String slot) => switch (slot) {
    'anthropic' => 'Anthropic (Claude)',
    'openai' => 'OpenAI (ChatGPT / Codex)',
    'gemini' => 'Google Gemini',
    'others' => isZh ? '其他海外 AI' : 'Other AI Services',
    _ => slot,
  };

  String globalAiRouteLabel(String route, String Function(String) nodeNameOf) {
    return switch (route) {
      'follow_proxy' => isZh ? '默认代理' : 'Default Proxy',
      'direct' => isZh ? '本地直连' : 'Local direct',
      'reject' => isZh ? '拦截' : 'Block',
      _ when route.startsWith('node:') => nodeNameOf(route.substring(5)),
      _ => route,
    };
  }

  String get localSectionTitle => isZh ? '名单与本机分流' : 'Lists & Local Rules';

  String get localScopeFooter =>
      isZh ? '仅在本机生效。' : 'Applies to this device only.';

  String get exclusivePortsScopeFooter =>
      isZh ? '仅本机生效，监听 127.0.0.1 本地回环端口' : 'Local loopback 127.0.0.1 listeners';

  String get sshProcessDirectTitle =>
      isZh ? '终端 SSH 进程免代理' : 'Terminal SSH Process Direct';

  String get sshProcessDirectSubtitle =>
      isZh ? '仅本机 ssh / scp / sftp 直连' : 'Local ssh / scp / sftp direct';

  String get localRulesEntryTitle =>
      isZh ? '本机覆盖与 AI 规则' : 'Local Overrides & AI Rules';

  String localRulesSummary({
    required int aiOverrideCount,
    required int directCount,
    required int proxyCount,
  }) {
    if (aiOverrideCount == 0 && directCount == 0 && proxyCount == 0) {
      return isZh ? '全部跟随云端策略' : 'Following cloud routing';
    }
    if (isZh) {
      return 'AI 覆盖 $aiOverrideCount 项 / 本机直连 $directCount 条 / 强制代理 $proxyCount 条';
    }
    return '$aiOverrideCount AI overrides / $directCount direct / $proxyCount proxy';
  }

  String get localAiSectionTitle => isZh ? 'AI 本机覆盖' : 'Local AI Overrides';

  String localAiModeLabel(String mode) => switch (mode) {
    'inherit' => isZh ? '跟随云端' : 'Inherit',
    'proxy' => isZh ? '本机代理' : 'Local Proxy',
    'direct' => isZh ? '强制直连' : 'Force Direct',
    'reject' => isZh ? '强制拦截' : 'Force Reject',
    _ => mode,
  };

  String get localDirectEntriesTitle => isZh ? '本机直连规则' : 'Local direct rules';

  String get localProxyEntriesTitle => isZh ? '本机强制代理规则' : 'Local proxy rules';

  String get resetLocalOverrides =>
      isZh ? '重置本机 AI 覆盖与附加规则' : 'Reset Local Overrides & Rules';

  String get appRoutingEntryTitle =>
      isZh ? '应用三档分流' : 'Per-App 3-State Routing';

  String appRoutingSummary({
    required int directCount,
    required int globalCount,
  }) {
    if (directCount == 0 && globalCount == 0) {
      return isZh ? '所有应用跟随默认规则' : 'All apps follow default rules';
    }
    if (isZh) {
      return '固定直连 $directCount 个 / 固定全局 $globalCount 个';
    }
    return '$directCount direct / $globalCount global proxy';
  }

  String appRouteModeLabel(String mode) => switch (mode) {
    'rule' => isZh ? '跟随默认规则' : 'Follow Rules',
    'direct' => isZh ? '固定直连' : 'Direct',
    'global' => isZh ? '固定全局' : 'Global Proxy',
    _ => mode,
  };

  String get manualPackageSectionTitle =>
      isZh ? '手动添加应用包名' : 'Add Package Name Manually';

  String get manualPackageFieldTitle => isZh ? '应用包名' : 'Package Name';

  String get manualPackageHint => 'com.example.app';

  String invalidPackageError(String pkg) =>
      isZh ? '应用包名格式无效：$pkg' : 'Invalid Android package name: $pkg';

  String get vpnAccessConflictMessage => isZh
      ? '应用分流与默认 VPN 访问控制冲突，请先关闭默认 VPN 访问控制。'
      : 'Turn off default VPN access control before using app routing.';

  String get disableDefaultVpnAccessControl =>
      isZh ? '关闭默认 VPN 访问控制' : 'Disable default VPN access control';

  String get portExceptionsEntryTitle =>
      isZh ? '端口例外规则' : 'Port Exception Rules';

  String portExceptionsSummary({
    required int globalDirectCount,
    required int directProxyCount,
  }) {
    if (globalDirectCount == 0 && directProxyCount == 0) {
      return isZh
          ? '未配置端口例外（点击展开）'
          : 'No port exceptions configured (tap to expand)';
    }
    if (isZh) {
      return '全局直连例外 $globalDirectCount 条 / 直连代理例外 $directProxyCount 条';
    }
    return '$globalDirectCount global-direct / $directProxyCount direct-proxy';
  }

  String get portGlobalDirectTitle =>
      isZh ? '全局代理端口直连例外 (17891 -> DIRECT)' : 'Global Port Direct Exceptions';

  String get portDirectProxyTitle =>
      isZh ? '直连端口代理例外 (17893 -> 代理)' : 'Direct Port Proxy Exceptions';

  String get portExceptionInputHint =>
      isZh ? '输入域名、IP/CIDR 或 geosite:cn' : 'Domain, IP/CIDR, or geosite:cn';

  String get portExceptionsEmpty => isZh ? '暂无例外' : 'No exceptions yet';

  String get androidGlobalOverrideTitle =>
      isZh ? '全局接管模式与例外' : 'Global Override & Exceptions';

  String androidGlobalOverrideSummary(
    String mode, {
    required int globalDirectCount,
    required int directProxyCount,
  }) {
    return switch (mode) {
      'global_with_exceptions' =>
        isZh
            ? '全局代理（含 $globalDirectCount 条直连例外）'
            : 'Global proxy ($globalDirectCount direct exceptions)',
      'direct_with_exceptions' =>
        isZh
            ? '全局直连（含 $directProxyCount 条代理例外）'
            : 'Global direct ($directProxyCount proxy exceptions)',
      _ => isZh ? '按规则分流（推荐）' : 'Rule mode (recommended)',
    };
  }

  String androidGlobalModeLabel(String mode) {
    return switch (mode) {
      'global_with_exceptions' => isZh ? '全局含例外' : 'Global + Exc',
      'direct_with_exceptions' => isZh ? '直连含例外' : 'Direct + Exc',
      _ => isZh ? '按规则分流' : 'Rule Mode',
    };
  }

  String get androidGlobalDirectExceptionsTitle =>
      isZh ? '全局代理直连例外' : 'Direct Exceptions for Global Proxy';

  String get androidDirectProxyExceptionsTitle =>
      isZh ? '全局直连代理例外' : 'Proxy Exceptions for Global Direct';

  String get androidExceptionEntriesHint => isZh
      ? '每行一条，支持域名、IP/CIDR、geosite:cn、geoip:cn'
      : 'One per line: domain, IP/CIDR, geosite:cn, or geoip:cn';

  String get syncExceptionsToggleTitle =>
      isZh ? '同步本地规则与端口例外' : 'Sync Port & Local Exceptions';

  String get syncExceptionsToggleSubtitle => isZh
      ? '开启后合并本机附加条目与专属端口例外规则'
      : 'Merge local override entries and port exceptions';

  String invalidExceptionError(String entry) =>
      isZh ? '例外规则格式无效：$entry' : 'Invalid exception rule: $entry';

  bool inheritsDefaultRoute(String key) =>
      !const {'AdBlock', 'CN-Direct', 'CDN'}.contains(key);

  String inheritedDestination(String key) => switch (key) {
    'CDN' => isZh ? '自动' : 'Automatic',
    'AdBlock' => isZh ? '按默认设置拦截' : 'Block by default',
    'CN-Direct' => isZh ? '默认直连' : 'Direct by default',
    _ => formatMyPlanSceneActionLabel('inherit', isZh: isZh),
  };

  String get unavailableRouteHint => isZh
      ? '原线路已不可用，请确认新去向。'
      : 'The previous route is unavailable. Check the new destination.';

  String routeName(MyPlanRoutingTree tree, String id) {
    if (id.isEmpty) return isZh ? '暂无线路' : 'No routes';
    final route = tree.outboundById(id);
    if (route == null || !tree.canSelectOutbound(route)) {
      return "${route?.name ?? id} (${isZh ? '不可用' : 'Unavailable'})";
    }
    return route.name;
  }

  String destinationLabel(
    MyPlanRoutingTree tree,
    String action,
    String outboundId, {
    String sceneKey = '',
  }) {
    if (action == 'custom') return routeName(tree, outboundId);
    if (action != 'inherit') {
      return formatMyPlanSceneActionLabel(action, isZh: isZh);
    }
    final label = inheritedDestination(sceneKey);
    if (!inheritsDefaultRoute(sceneKey)) return label;
    final id = tree.effectiveDefaultOutboundId;
    return id.isEmpty ? label : '$label (${routeName(tree, id)})';
  }

  String get manageRoutes => isZh ? '管理线路' : 'Manage routes';

  String get routingTreeTitle => isZh ? '线路与分流' : 'Routes & rules';

  String get basicOverviewLabel => isZh ? '基础概览' : 'Basic Overview';

  String get advancedOverviewLabel => isZh ? '进阶概览' : 'Advanced Overview';

  String get primaryLineTitle => isZh ? '主用线路' : 'Primary Line';

  String get defaultOutboundTitle => isZh ? '默认线路' : 'Default route';

  String get unassignedNodeLabel => isZh ? '未指定节点' : 'Unassigned';

  String get defaultChainTitle => defaultOutboundTitle;

  String get normalDefaultOverseasTitle =>
      isZh ? '默认海外流量' : 'Default Overseas Traffic';

  String get normalPrimaryNodeTitle => isZh ? '主用节点' : 'Primary Node';

  String get actionSectionTitle => isZh ? '去向' : 'Destination';

  String get specifyNodeTitle => isZh ? '指定节点' : 'Assign Node';

  String get entryNodeSectionTitle => isZh ? '入口节点' : 'Entry Node';

  String get exitModeSectionTitle => isZh ? '出口方式' : 'Exit mode';

  String get primaryExitNodeTitle => isZh ? '主出口节点' : 'Primary Exit';

  String get unavailableEntryHint => isZh
      ? '原入口已不可用，请重新选择入口'
      : 'The previous entry is unavailable. Choose another entry.';

  String get unavailableExitHint => isZh
      ? '原出口节点已不可用，请重新选择'
      : 'The previous exit is unavailable. Choose another exit.';

  String get unavailableBackupHint =>
      isZh ? '备用出口已不可用，请移除' : 'Remove the unavailable backup exit.';

  String get noEgressNodesHint =>
      isZh ? '暂无可用出口节点' : 'No egress-capable nodes available';

  String get noNodesHint => isZh ? '暂无可用节点' : 'No nodes available';

  String get saveRoutingTreeError =>
      isZh ? '云端保存失败，请重试' : 'Cloud save failed. Try again.';

  String get importSubscription => isZh ? '导入订阅' : 'Import';
  String get recheck => isZh ? '重新核对' : 'Check again';
  String get retryLocal => isZh ? '重试本机更新' : 'Retry locally';

  String syncStatus(MyPlanRoutingResult result) => switch (result) {
    MyPlanRoutingResult.unknown => isZh ? '云端保存结果未知' : 'Cloud save unconfirmed',
    MyPlanRoutingResult.different =>
      isZh
          ? '云端内容与提交不符，已显示云端版本'
          : 'Cloud settings differ. Showing the cloud version.',
    MyPlanRoutingResult.importNeeded =>
      isZh ? '云端已保存，本机尚未导入订阅' : 'Saved to cloud. Subscription not imported.',
    MyPlanRoutingResult.modified =>
      isZh ? '云端已保存，已保留本机修改' : 'Saved to cloud. Local edits preserved.',
    MyPlanRoutingResult.localFailed =>
      isZh ? '云端已保存，本机更新失败' : 'Saved to cloud. Local update failed.',
    MyPlanRoutingResult.updated =>
      isZh ? '云端已保存，本机配置已更新' : 'Saved to cloud. Local profile updated.',
    MyPlanRoutingResult.rejected => saveRoutingTreeError,
  };

  String get edgeAsEgressTag => isZh ? '兼作出口' : 'Also an exit';

  String formatExitNodeLabel(String name, {required bool isEdgeAsEgress}) {
    if (!isEdgeAsEgress) {
      return name;
    }
    return isZh ? '$name (兼作出口)' : '$name (also an exit)';
  }

  String get egressFallbackToggleTitle => isZh ? '启用备用出口' : 'Use backup exits';

  String get egressFallbackToggleSubtitle =>
      isZh ? '主出口不可用时按顺序切换' : 'Try backups in order if the main exit fails.';

  String get egressFallbackLockedSubtitle =>
      isZh ? '主出口不可用时停止连接' : 'Stop if the main exit fails.';

  String get failClosedBadge => isZh ? '故障时断开' : 'Fail closed';

  String get anthropicFailClosedHint => isZh
      ? 'Claude 默认禁用备用出口，避免切换 IP 触发风控。'
      : 'Claude keeps one exit by default to avoid IP changes.';

  String get backupExitNodesTitle => isZh ? '备用出口顺序' : 'Ordered Backup Exits';

  String get backupExitNodesEmptyHint => isZh
      ? '留空时按账号可用出口顺序切换'
      : 'Leave empty to use available exits in account order.';

  String get addBackupExitTitle => isZh ? '添加备用出口' : 'Add Backup Exit';

  String get noMoreBackupExitsHint =>
      isZh ? '没有更多备用出口' : 'No more backup exits';

  String get openChainEditorButton => isZh ? '选择线路' : 'Choose route';

  String get nodeConfigsSectionTitle => isZh ? '线路' : 'Routes';

  String get addOutboundProfileButton => isZh ? '新建线路' : 'New route';

  String get createOutboundProfileTitle => addOutboundProfileButton;

  String get editOutboundProfileTitle => isZh ? '编辑线路' : 'Edit route';

  String get deleteOutboundProfileButton => isZh ? '删除线路' : 'Delete route';

  String get outboundProfileNameTitle => isZh ? '线路名称' : 'Route name';

  String get outboundProfileNameHint =>
      isZh ? '例如 东京 → 新加坡' : 'e.g. Tokyo → Singapore';

  String get setAsDefaultOutboundTitle =>
      isZh ? '设为默认线路' : 'Set as default route';

  String get setAsDefaultOutboundSubtitle => isZh
      ? '跟随默认的场景将使用这条线路。'
      : 'All scenes set to follow the default will use this route.';

  String get entryKindSectionTitle => isZh ? '入口类型' : 'Entry Type';

  String get externalEntrySectionTitle => isZh ? '外部入口节点' : 'External Entry';

  String get externalExitSectionTitle => isZh ? '外部出口节点' : 'External Exit';

  String get manageExternalNodesButton => isZh ? '管理外部节点' : 'External Nodes';

  String get externalNodesTitle => isZh ? '外部节点' : 'External nodes';

  String get addExternalNodeButton => isZh ? '添加外部节点' : 'Add External Node';

  String get editExternalNodeTitle => isZh ? '编辑外部节点' : 'Edit External Node';

  String get deleteExternalNodeButton =>
      isZh ? '删除外部节点' : 'Delete External Node';

  String get noExternalNodesHint =>
      isZh ? '请先添加外部节点' : 'Add an external node first.';

  String get externalEntryUnsupportedExitHint =>
      isZh ? '外部入口不支持此出口方式' : 'This exit mode requires a managed entry.';

  String get nodeDoesNotSupportWarpHint =>
      isZh ? '该节点不支持 WARP' : 'This node does not support WARP.';

  String get externalHttpExitBlockedHint => isZh
      ? 'HTTP 入口不支持托管出口或 UDP/QUIC 出口（Hysteria2、TUIC、WireGuard、SS、SOCKS5）。'
      : 'HTTP entries cannot use managed or UDP/QUIC exits (Hysteria2, TUIC, WireGuard, SS, SOCKS5).';

  String get selectOutboundProfileTitle => isZh ? '选择线路' : 'Choose route';

  String get noOutboundProfilesHint =>
      isZh ? '暂无可选线路，请先新建线路' : 'No routes available. Create one first.';

  String get anthropicAutoBlockedBadge => isZh ? '已自动拦截' : 'Auto-Blocked';

  String get anthropicAutoBlockedBannerTitle =>
      isZh ? '已自动拦截 Claude' : 'Claude blocked automatically';

  String get anthropicSafeStatusLabel => isZh ? '保护中' : 'Protection active';

  String get externalNodeNameLabel => isZh ? '节点名称' : 'Node Name';

  String get externalNodeNameHint =>
      isZh ? '例如 Tokyo Hy2 / Home SOCKS5' : 'e.g. Tokyo Hy2 / Home SOCKS5';

  String get externalNodeProtocolLabel => isZh ? '协议' : 'Protocol';

  String get externalNodeServerLabel => isZh ? '服务器地址' : 'Server Host / IP';

  String get externalNodeServerHint =>
      isZh ? '域名或 IPv4 / IPv6 地址' : 'Domain or IPv4 / IPv6 address';

  String get externalNodePortLabel => isZh ? '端口' : 'Port';

  String get canActAsEgressTitle => isZh ? '允许用作出口' : 'Allow as exit';

  String get canActAsEgressSubtitle =>
      isZh ? '可用作主出口或备用出口' : 'Available as a main or backup exit.';

  String get externalCredentialsSectionTitle =>
      isZh ? '认证凭据（加密保存，不回显）' : 'Credentials (Encrypted, Never Echoed)';

  String get replaceCredentialsToggleTitle =>
      isZh ? '更新凭据' : 'Replace credentials';

  String get replaceCredentialsToggleSubtitle => isZh
      ? '关闭时保留云端加密凭据'
      : 'Leave off to keep the encrypted credentials on the server.';

  String externalCredentialSavedHint(String hint) => hint.isNotEmpty
      ? (isZh ? '已存凭据：$hint' : 'Saved: $hint')
      : (isZh ? '服务器已保存加密凭据' : 'Encrypted credentials saved');

  String get externalParamsSectionTitle =>
      isZh ? '传输与协议参数' : 'Transport & Params';

  String get tlsEnabledTitle => isZh ? '启用 TLS' : 'Enable TLS';

  String get skipCertVerifyTitle =>
      isZh ? '跳过证书校验（不建议）' : 'Skip certificate checks (unsafe)';

  String get externalEmptyTitle => isZh ? '暂无外部节点' : 'No external nodes';

  String get cloudRuleSetsSectionTitle =>
      isZh ? '云端自定义规则集' : 'Cloud Custom Rule Sets';

  String get cloudRuleSetsEmptyTitle => isZh ? '暂无云端规则集' : 'No cloud rule sets';

  String get addCloudRuleSetButton => isZh ? '添加云端规则集' : 'Add Cloud Rule Set';

  String get editCloudRuleSetTitle => isZh ? '编辑云端规则集' : 'Edit Cloud Rule Set';

  String get deleteCloudRuleSetButton => isZh ? '删除规则集' : 'Delete Rule Set';

  String get cloudRuleSetNameTitle => isZh ? '规则集名称' : 'Rule Set Name';

  String get cloudRuleSetNameHint =>
      isZh ? '例如 OpenAI 补充 / 公司内网' : 'e.g. Custom Dev / Work Domains';

  String get cloudRuleSetIdTitle => isZh ? '规则集 ID' : 'Rule set ID';

  String get cloudRuleSetIdHint =>
      isZh ? '字母数字或 - _，留空将自动生成' : 'Alphanumeric, - or _ (auto if empty)';

  String get cloudRuleSetUrlTitle =>
      isZh ? '规则集地址 (HTTPS)' : 'Rule Set URL (HTTPS)';

  String get cloudRuleSetUrlHint => 'https://example.com/rules/custom.mrs';

  String get cloudRuleSetFormatTitle => isZh ? '文件格式' : 'Format';

  String get cloudRuleSetBehaviorTitle => isZh ? '匹配行为' : 'Behavior';

  String get cloudRuleSetParentGroupTitle => isZh ? '所属分组' : 'Group';

  String get localRuleWorkbenchSectionTitle =>
      isZh ? '本机规则方案' : 'Local Rule Plans';

  String get outboundInUseDeleteHint => isZh
      ? '这条线路仍是默认线路或正被分流规则使用，请先换条线路。'
      : 'Change the default route or any rules using this route before deleting it.';

  String get externalNodeInUseDeleteHint => isZh
      ? '请先从线路中移除此节点。'
      : 'Remove this node from its routes before deleting it.';

  String get advancedGroupBasic => isZh ? '基础与国内直连' : 'Basic & CN';

  String get advancedGroupAi => isZh ? 'AI 策略' : 'AI Policies';

  String get advancedGroupGoogle => isZh ? 'Google 服务' : 'Google Services';

  String get advancedGroupWork => isZh ? '工作与学术' : 'Work & Academic';

  String get advancedGroupSocial => isZh ? '流媒体与日常' : 'Streaming & Daily';

  String get advancedGroupCustomRules => isZh ? '自定义规则集' : 'Custom Rule Groups';

  String get advancedGroupOther => isZh ? '其他策略' : 'Other Policies';

  String get mindmapColBasicScenes => isZh ? '核心场景' : 'Core Scenes';

  String get mindmapColSceneGroups => isZh ? '场景分组' : 'Scene Groups';

  String get mindmapColOutboundsPolicies => isZh ? '线路与去向' : 'Routes & targets';

  String get mindmapColEgressTargets => isZh ? '出口去向' : 'Exit Targets';
}

MyPlanRoutingStrings myPlanRoutingStrings(BuildContext context) {
  final languageCode = Localizations.maybeLocaleOf(context)?.languageCode ?? '';
  return MyPlanRoutingStrings._(isZh: languageCode.toLowerCase() == 'zh');
}
