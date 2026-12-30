import 'package:collection/collection.dart';

const entryPlanIntentAuto = '@auto';
const entryPlanIntentDirect = '@direct';
const entryPlanIntentRelay = '@relay';

const kMyPlanXhttpPresets = <String>['auto', 'direct', 'relay', 'custom'];
const kMyPlanXhttpEndpointKinds = <String>[
  'relay_node',
  'direct_reality',
  'direct_tls',
  'cf',
];
const kMyPlanXhttpDownlinkKinds = <String>[
  'direct_reality',
  'direct_tls',
  'cf',
];
const kMyPlanXhttpAlpns = <String>['auto', 'h2', 'h3'];

String normalizeMyPlanXhttpPreset(Object? raw) {
  if (raw is String) {
    final val = raw.trim().toLowerCase();
    if (kMyPlanXhttpPresets.contains(val)) {
      return val;
    }
  }
  return 'auto';
}

String normalizeMyPlanXhttpEndpointKind(
  Object? raw, {
  String fallback = 'direct_tls',
}) {
  if (raw is String) {
    final val = raw.trim().toLowerCase();
    if (kMyPlanXhttpEndpointKinds.contains(val)) {
      return val;
    }
  }
  return fallback;
}

String normalizeMyPlanXhttpDownlinkKind(
  Object? raw, {
  String fallback = 'direct_tls',
}) {
  if (raw is String) {
    final val = raw.trim().toLowerCase();
    if (kMyPlanXhttpDownlinkKinds.contains(val)) {
      return val;
    }
  }
  return fallback;
}

String normalizeMyPlanXhttpAlpn(Object? raw) {
  if (raw is String) {
    final val = raw.trim().toLowerCase();
    if (kMyPlanXhttpAlpns.contains(val)) {
      return val;
    }
  }
  return 'auto';
}

const _relayUplinkListEq = ListEquality<MyPlanRelayUplinkOption>();

class MyPlanRelayUplinkOption {
  final String nodeId;
  final String name;
  final bool l4Ready;

  const MyPlanRelayUplinkOption({
    required this.nodeId,
    required this.name,
    this.l4Ready = false,
  });

  factory MyPlanRelayUplinkOption.fromJson(Map<String, Object?> json) {
    final rawId = json['node_id'] is String
        ? (json['node_id'] as String).trim()
        : '';
    final rawName = json['name'] is String
        ? (json['name'] as String).trim()
        : '';
    return MyPlanRelayUplinkOption(
      nodeId: rawId,
      name: rawName.isNotEmpty ? rawName : rawId,
      l4Ready: json['l4_ready'] == true,
    );
  }

  Map<String, Object?> toJson() => {
    'node_id': nodeId,
    'name': name,
    'l4_ready': l4Ready,
  };

  MyPlanRelayUplinkOption copyWith({
    String? nodeId,
    String? name,
    bool? l4Ready,
  }) {
    final nextId = (nodeId ?? this.nodeId).trim();
    final nextName = (name ?? this.name).trim();
    return MyPlanRelayUplinkOption(
      nodeId: nextId,
      name: nextName.isNotEmpty ? nextName : nextId,
      l4Ready: l4Ready ?? this.l4Ready,
    );
  }

  @override
  bool operator ==(Object other) {
    return other is MyPlanRelayUplinkOption &&
        other.nodeId == nodeId &&
        other.name == name &&
        other.l4Ready == l4Ready;
  }

  @override
  int get hashCode => Object.hash(nodeId, name, l4Ready);
}

class MyPlanNodeXhttpCapabilities {
  final bool hasReality;
  final bool hasDirectTls;
  final bool sameAddress;
  final bool? directTlsH3;
  final bool hasCf;
  final bool canRelayIngress;
  final String directDomain;
  final List<MyPlanRelayUplinkOption> availableRelayUplinks;

  const MyPlanNodeXhttpCapabilities({
    this.hasReality = false,
    this.hasDirectTls = false,
    this.sameAddress = false,
    this.directTlsH3,
    this.hasCf = false,
    this.canRelayIngress = false,
    this.directDomain = '',
    this.availableRelayUplinks = const [],
  });

  bool get hasAnyXhttpDoor => hasReality || hasDirectTls || hasCf;

  bool get hasDirectDoor => hasReality || hasDirectTls;

  bool get hasRelayOption => availableRelayUplinks.isNotEmpty || hasCf;

  List<String> get availableDownlinkKinds => [
    if (hasReality) 'direct_reality',
    if (hasDirectTls) 'direct_tls',
    if (hasCf) 'cf',
  ];

  bool supportsDoorKind(String kind) => switch (kind) {
    'direct_reality' => hasReality,
    'direct_tls' => hasDirectTls,
    'cf' => hasCf,
    _ => false,
  };

  bool supportsSameAddress(String kind) =>
      sameAddress &&
      (kind == 'direct_tls' || kind == 'cf') &&
      supportsDoorKind(kind);

  List<String> alpnOptions(String kind) => switch (kind) {
    'direct_reality' || 'relay_node' => const ['h2'],
    'direct_tls' when directTlsH3 == false => const ['auto', 'h2'],
    _ => kMyPlanXhttpAlpns,
  };

  MyPlanRelayUplinkOption? relayUplinkById(String nodeId) {
    final target = nodeId.trim();
    if (target.isEmpty) return null;
    for (final uplink in availableRelayUplinks) {
      if (uplink.nodeId == target) return uplink;
    }
    return null;
  }

  MyPlanXhttpTransportEndpoint get defaultSingleEndpoint {
    final kind = availableDownlinkKinds.firstOrNull ?? 'direct_tls';
    return MyPlanXhttpTransportEndpoint(kind: kind);
  }

  String? validateXhttpTransport(
    MyPlanXhttpTransport? transport, {
    required bool zh,
  }) {
    if (transport == null) return null;
    if (!hasAnyXhttpDoor) {
      return zh ? '当前节点暂无可用 XHTTP 通道' : 'No XHTTP doors available.';
    }
    switch (transport.preset) {
      case 'auto':
        return null;
      case 'direct':
        return hasDirectDoor
            ? null
            : (zh ? '当前节点暂无直连通道' : 'No direct XHTTP door available.');
      case 'relay':
        return hasRelayOption
            ? null
            : (zh
                  ? '当前节点暂无中转或加速通道'
                  : 'No relay or Cloudflare option available.');
      case 'custom':
        if (transport.sameAddress &&
            (transport.split ||
                transport.downlink != null ||
                !supportsSameAddress(transport.uplink?.kind ?? ''))) {
          return zh
              ? '当前路径不支持上传和下载分开连接'
              : 'Same-address connections are unavailable.';
        }
        if (directTlsH3 == false &&
            [
              transport.uplink,
              transport.downlink,
            ].any((ep) => ep?.kind == 'direct_tls' && ep?.alpn == 'h3')) {
          return zh ? '直连 TLS 未启用 H3' : 'H3 is unavailable on direct TLS.';
        }
        if (!transport.split) {
          final endpoint = transport.downlink ?? transport.uplink;
          if (endpoint == null ||
              endpoint.kind == 'relay_node' ||
              !supportsDoorKind(endpoint.kind)) {
            return zh
                ? '原传输通道已不可用，请重新选择'
                : 'Selected XHTTP door is unavailable.';
          }
          return null;
        }
        final uplink = transport.uplink;
        if (uplink == null) {
          return zh ? '请选择上行入口' : 'Select an uplink entry.';
        }
        if (uplink.kind == 'relay_node') {
          if (relayUplinkById(uplink.relayNodeId) == null) {
            return zh
                ? '原上行中转节点已不可用，请重新选择'
                : 'Selected relay uplink is unavailable.';
          }
        } else if (!supportsDoorKind(uplink.kind)) {
          return zh
              ? '原上行入口已不可用，请重新选择'
              : 'Selected uplink door is unavailable.';
        }
        final downlink = transport.downlink;
        if (downlink == null ||
            downlink.kind == 'relay_node' ||
            !supportsDoorKind(downlink.kind)) {
          return zh
              ? '原下行出口已不可用，请重新选择'
              : 'Selected downlink door is unavailable.';
        }
        return null;
      default:
        return null;
    }
  }

  factory MyPlanNodeXhttpCapabilities.fromJson(Map<String, Object?> json) {
    final rawUplinks = json['available_relay_uplinks'];
    final uplinks = <MyPlanRelayUplinkOption>[
      if (rawUplinks is List)
        for (final item in rawUplinks)
          if (item is Map)
            MyPlanRelayUplinkOption.fromJson(Map<String, Object?>.from(item)),
    ];
    final rawDomain = json['direct_domain'];
    return MyPlanNodeXhttpCapabilities(
      hasReality: json['has_reality'] == true,
      hasDirectTls: json['has_direct_tls'] == true,
      sameAddress: json['same_address'] == true,
      directTlsH3: json['direct_tls_h3'] as bool?,
      hasCf: json['has_cf'] == true,
      canRelayIngress: json['can_relay_ingress'] == true,
      directDomain: rawDomain is String ? rawDomain.trim() : '',
      availableRelayUplinks: List.unmodifiable(uplinks),
    );
  }

  Map<String, Object?> toJson() => {
    'has_reality': hasReality,
    'has_direct_tls': hasDirectTls,
    if (sameAddress) 'same_address': true,
    if (directTlsH3 != null) 'direct_tls_h3': directTlsH3,
    'has_cf': hasCf,
    'can_relay_ingress': canRelayIngress,
    if (directDomain.isNotEmpty) 'direct_domain': directDomain,
    'available_relay_uplinks': [
      for (final uplink in availableRelayUplinks) uplink.toJson(),
    ],
  };

  MyPlanNodeXhttpCapabilities copyWith({
    bool? hasReality,
    bool? hasDirectTls,
    bool? hasCf,
    bool? canRelayIngress,
    String? directDomain,
    List<MyPlanRelayUplinkOption>? availableRelayUplinks,
  }) {
    return MyPlanNodeXhttpCapabilities(
      hasReality: hasReality ?? this.hasReality,
      hasDirectTls: hasDirectTls ?? this.hasDirectTls,
      sameAddress: sameAddress,
      directTlsH3: directTlsH3,
      hasCf: hasCf ?? this.hasCf,
      canRelayIngress: canRelayIngress ?? this.canRelayIngress,
      directDomain: (directDomain ?? this.directDomain).trim(),
      availableRelayUplinks: availableRelayUplinks != null
          ? List.unmodifiable(availableRelayUplinks)
          : this.availableRelayUplinks,
    );
  }

  @override
  bool operator ==(Object other) {
    return other is MyPlanNodeXhttpCapabilities &&
        other.hasReality == hasReality &&
        other.hasDirectTls == hasDirectTls &&
        other.sameAddress == sameAddress &&
        other.directTlsH3 == directTlsH3 &&
        other.hasCf == hasCf &&
        other.canRelayIngress == canRelayIngress &&
        other.directDomain == directDomain &&
        _relayUplinkListEq.equals(
          other.availableRelayUplinks,
          availableRelayUplinks,
        );
  }

  @override
  int get hashCode => Object.hash(
    hasReality,
    hasDirectTls,
    sameAddress,
    directTlsH3,
    hasCf,
    canRelayIngress,
    directDomain,
    _relayUplinkListEq.hash(availableRelayUplinks),
  );
}

/// One editor session per entry. Only the active transport is serialized.
class MyPlanXhttpDraft {
  MyPlanXhttpDraft({required this.isNew});

  final bool isNew;
  MyPlanXhttpTransport? _single;
  MyPlanXhttpTransport? _split;
  bool _lastSplit = false;
  bool? _sameAddress;

  MyPlanXhttpDraft copy() => MyPlanXhttpDraft(isNew: isNew)
    .._single = _single
    .._split = _split
    .._lastSplit = _lastSplit
    .._sameAddress = _sameAddress;

  void remember(MyPlanXhttpTransport? current) {
    if (current == null || !current.isCustom) return;
    _lastSplit = current.split;
    if (current.split) {
      _split = current;
    } else {
      _single = current;
      if (current.uplink?.kind != 'direct_reality') {
        _sameAddress = current.sameAddress;
      }
    }
  }

  MyPlanXhttpTransport custom(
    MyPlanNodeXhttpCapabilities caps,
    MyPlanXhttpTransport? current,
  ) {
    if (current != null && current.isCustom) return current;
    final previous = _lastSplit ? _split : _single;
    if (previous != null) return previous;
    final kind = current?.preset == 'relay' && caps.hasCf
        ? 'cf'
        : isNew && caps.supportsSameAddress('direct_tls')
        ? 'direct_tls'
        : isNew && caps.supportsSameAddress('cf') && current?.preset != 'direct'
        ? 'cf'
        : caps.defaultSingleEndpoint.kind;
    return MyPlanXhttpTransport.single(
      kind: kind,
      sameAddress: isNew && caps.supportsSameAddress(kind),
    );
  }

  MyPlanXhttpTransport setSplit(
    MyPlanNodeXhttpCapabilities caps,
    MyPlanXhttpTransport? current,
    bool split,
  ) {
    final value = custom(caps, current);
    if (value.split == split) return value;
    remember(value);
    final base = value.downlink ?? value.uplink ?? caps.defaultSingleEndpoint;
    if (split) {
      return _split ?? MyPlanXhttpTransport.split(uplink: base, downlink: base);
    }
    return _single ??
        MyPlanXhttpTransport.single(
          kind: base.kind,
          alpn: base.effectiveAlpn,
          sameAddress: isNew && caps.supportsSameAddress(base.kind),
        );
  }

  MyPlanXhttpTransport setSameAddress(
    MyPlanNodeXhttpCapabilities caps,
    MyPlanXhttpTransport? current,
    bool enabled,
  ) {
    final value = custom(caps, current);
    final endpoint = value.uplink ?? caps.defaultSingleEndpoint;
    if (value.split || (enabled && !caps.supportsSameAddress(endpoint.kind))) {
      return value;
    }
    return MyPlanXhttpTransport.single(
      kind: endpoint.kind,
      alpn: endpoint.effectiveAlpn,
      sameAddress: enabled,
    );
  }

  MyPlanXhttpTransport setDoor(
    MyPlanNodeXhttpCapabilities caps,
    MyPlanXhttpTransport? current,
    String kind, {
    bool download = false,
    String relayNodeId = '',
  }) {
    final value = custom(caps, current);
    remember(value);
    final previous = value.split && download ? value.downlink : value.uplink;
    final alpn =
        previous == null ||
            previous.locksToH2 ||
            !caps.alpnOptions(kind).contains(previous.effectiveAlpn)
        ? 'auto'
        : previous.effectiveAlpn;
    if (!value.split) {
      return MyPlanXhttpTransport.single(
        kind: kind,
        alpn: alpn,
        sameAddress: (_sameAddress ?? isNew) && caps.supportsSameAddress(kind),
      );
    }
    final next = MyPlanXhttpTransportEndpoint(
      kind: kind,
      alpn: alpn,
      relayNodeId: relayNodeId,
    );
    return value.copyWith(
      uplink: download ? null : next,
      downlink: download ? next : null,
    );
  }

  MyPlanXhttpTransport setAlpn(
    MyPlanXhttpTransport? current,
    String alpn, {
    bool download = false,
  }) {
    if (current == null || !current.isCustom) {
      throw ArgumentError(
        'Select a custom XHTTP endpoint before setting ALPN.',
      );
    }
    return current.split && download
        ? current.copyWith(downlink: current.downlink?.copyWith(alpn: alpn))
        : current.copyWith(uplink: current.uplink?.copyWith(alpn: alpn));
  }
}

class MyPlanXhttpTransportEndpoint {
  final String kind;
  final String relayNodeId;
  final String alpn;

  const MyPlanXhttpTransportEndpoint({
    required this.kind,
    String relayNodeId = '',
    String alpn = 'auto',
  }) : relayNodeId = kind == 'relay_node' ? relayNodeId : '',
       alpn = (kind == 'direct_reality' || kind == 'relay_node') ? 'h2' : alpn;

  bool get locksToH2 => kind == 'direct_reality' || kind == 'relay_node';

  String get effectiveAlpn => locksToH2 ? 'h2' : normalizeMyPlanXhttpAlpn(alpn);

  factory MyPlanXhttpTransportEndpoint.fromJson(Map<String, Object?> json) {
    final kind = normalizeMyPlanXhttpEndpointKind(json['kind']);
    final relayNodeId = kind == 'relay_node' && json['relay_node_id'] is String
        ? (json['relay_node_id'] as String).trim()
        : '';
    final alpn = (kind == 'direct_reality' || kind == 'relay_node')
        ? 'h2'
        : normalizeMyPlanXhttpAlpn(json['alpn']);
    return MyPlanXhttpTransportEndpoint(
      kind: kind,
      relayNodeId: relayNodeId,
      alpn: alpn,
    );
  }

  Map<String, Object?> toJson() => {
    'kind': kind,
    if (kind == 'relay_node' && relayNodeId.isNotEmpty)
      'relay_node_id': relayNodeId,
    'alpn': effectiveAlpn,
  };

  MyPlanXhttpTransportEndpoint copyWith({
    String? kind,
    String? relayNodeId,
    String? alpn,
  }) {
    final nextKind = kind != null
        ? normalizeMyPlanXhttpEndpointKind(kind, fallback: this.kind)
        : this.kind;
    final nextRelayNodeId = nextKind == 'relay_node'
        ? (relayNodeId ?? this.relayNodeId).trim()
        : '';
    final nextAlpn = (nextKind == 'direct_reality' || nextKind == 'relay_node')
        ? 'h2'
        : normalizeMyPlanXhttpAlpn(alpn ?? this.alpn);
    return MyPlanXhttpTransportEndpoint(
      kind: nextKind,
      relayNodeId: nextRelayNodeId,
      alpn: nextAlpn,
    );
  }

  @override
  bool operator ==(Object other) {
    return other is MyPlanXhttpTransportEndpoint &&
        other.kind == kind &&
        other.relayNodeId == relayNodeId &&
        other.alpn == alpn;
  }

  @override
  int get hashCode => Object.hash(kind, relayNodeId, alpn);
}

class MyPlanXhttpTransport {
  final String preset;
  final bool split;
  final bool sameAddress;
  final MyPlanXhttpTransportEndpoint? uplink;
  final MyPlanXhttpTransportEndpoint? downlink;

  const MyPlanXhttpTransport({
    this.preset = 'auto',
    this.split = false,
    this.sameAddress = false,
    this.uplink,
    this.downlink,
  });

  factory MyPlanXhttpTransport.preset(String preset) {
    final normalized = normalizeMyPlanXhttpPreset(preset);
    return MyPlanXhttpTransport(preset: normalized, split: false);
  }

  factory MyPlanXhttpTransport.single({
    required String kind,
    bool sameAddress = false,
    String alpn = 'auto',
  }) {
    final endpoint = MyPlanXhttpTransportEndpoint(
      kind: normalizeMyPlanXhttpDownlinkKind(kind),
      alpn: normalizeMyPlanXhttpAlpn(alpn),
    );
    return MyPlanXhttpTransport(
      preset: 'custom',
      split: false,
      uplink: endpoint,
      sameAddress: sameAddress,
    );
  }

  factory MyPlanXhttpTransport.split({
    required MyPlanXhttpTransportEndpoint uplink,
    required MyPlanXhttpTransportEndpoint downlink,
  }) {
    final safeDownlink = downlink.kind == 'relay_node'
        ? MyPlanXhttpTransportEndpoint(
            kind: 'direct_tls',
            alpn: downlink.effectiveAlpn,
          )
        : MyPlanXhttpTransportEndpoint(
            kind: normalizeMyPlanXhttpDownlinkKind(downlink.kind),
            alpn: downlink.effectiveAlpn,
          );
    return MyPlanXhttpTransport(
      preset: 'custom',
      split: true,
      uplink: uplink,
      downlink: safeDownlink,
    );
  }

  bool get isCustom => preset == 'custom';

  factory MyPlanXhttpTransport.fromJson(Map<String, Object?> json) {
    final rawUplink = json['uplink'];
    final rawDownlink = json['downlink'];
    final rawPreset = json['preset'];
    final preset = rawPreset is String && rawPreset.trim().isNotEmpty
        ? normalizeMyPlanXhttpPreset(rawPreset)
        : (rawUplink is Map || rawDownlink is Map || json['split'] == true
              ? 'custom'
              : 'auto');
    final split = preset == 'custom' && json['split'] == true;
    final uplink = rawUplink is Map
        ? MyPlanXhttpTransportEndpoint.fromJson(
            Map<String, Object?>.from(rawUplink),
          )
        : null;
    final downlink = rawDownlink is Map
        ? MyPlanXhttpTransportEndpoint.fromJson(
            Map<String, Object?>.from(rawDownlink),
          )
        : null;
    return MyPlanXhttpTransport(
      preset: preset,
      split: split,
      sameAddress: json['same_address'] == true,
      uplink: uplink,
      downlink: downlink,
    );
  }

  Map<String, Object?> toJson() => {
    'preset': preset,
    'split': split,
    if (sameAddress) 'same_address': true,
    if (uplink case final up?) 'uplink': up.toJson(),
    if (split && downlink != null) 'downlink': downlink!.toJson(),
  };

  MyPlanXhttpTransport copyWith({
    String? preset,
    bool? split,
    MyPlanXhttpTransportEndpoint? uplink,
    bool clearUplink = false,
    MyPlanXhttpTransportEndpoint? downlink,
    bool clearDownlink = false,
  }) {
    final nextPreset = preset != null
        ? normalizeMyPlanXhttpPreset(preset)
        : this.preset;
    final nextSplit = nextPreset == 'custom' && (split ?? this.split);
    return MyPlanXhttpTransport(
      preset: nextPreset,
      split: nextSplit,
      sameAddress: nextPreset == 'custom' && !nextSplit && sameAddress,
      uplink: clearUplink ? null : (uplink ?? this.uplink),
      downlink: clearDownlink ? null : (downlink ?? this.downlink),
    );
  }

  @override
  bool operator ==(Object other) {
    return other is MyPlanXhttpTransport &&
        other.preset == preset &&
        other.split == split &&
        other.sameAddress == sameAddress &&
        other.uplink == uplink &&
        other.downlink == downlink;
  }

  @override
  int get hashCode => Object.hash(preset, split, sameAddress, uplink, downlink);
}

bool isEntryPlanIntent(String id) =>
    id == entryPlanIntentAuto ||
    id == entryPlanIntentDirect ||
    id == entryPlanIntentRelay;

String entryPlanCategory(MyPlanEntryPlan plan) =>
    plan.uploadSource == 'direct' && plan.downloadSource == 'direct'
    ? 'direct'
    : 'relay';

typedef MyPlanEntryPlan = ({
  String id,
  String label,
  String inboundId,
  String protocol,
  bool allowCustomSources,
  bool allowExternalRelay,
  String uploadSource,
  String downloadSource,
});

typedef MyPlanTransportSource = ({String planId, String address, int port});

typedef MyPlanTransportDirections = ({
  String inboundId,
  MyPlanTransportSource upload,
  MyPlanTransportSource download,
});

typedef MyPlanOutboundTransport = ({
  String planId,
  MyPlanTransportDirections? directions,
});

const followEntryPlan = (planId: '', directions: null);

MyPlanTransportSource planSource(String id) =>
    (planId: id, address: '', port: 0);

extension MyPlanEntrySources on List<MyPlanEntryPlan> {
  List<MyPlanEntryPlan> get customSources => [
    for (final plan in this)
      if (plan.protocol == 'xhttp' &&
          plan.allowCustomSources &&
          plan.inboundId.isNotEmpty)
        plan,
  ];

  String? validateTransport(
    MyPlanOutboundTransport choice, {
    required bool zh,
  }) {
    final directions = choice.directions;
    if (directions == null) {
      if (choice.planId.isEmpty) return null;
      if (choice.planId == entryPlanIntentAuto) {
        return isNotEmpty
            ? null
            : (zh ? '原方案已不可用，请重新选择' : 'Select an available plan.');
      }
      if (choice.planId == entryPlanIntentDirect) {
        return any((plan) => entryPlanCategory(plan) == 'direct')
            ? null
            : (zh ? '当前节点暂无直连方案' : 'No direct plan available.');
      }
      if (choice.planId == entryPlanIntentRelay) {
        return any((plan) => entryPlanCategory(plan) == 'relay')
            ? null
            : (zh ? '当前节点暂无中转方案' : 'No relay plan available.');
      }
      if (any((plan) => plan.id == choice.planId)) {
        return null;
      }
      return zh ? '原方案已不可用，请重新选择' : 'Select an available plan.';
    }
    final allowed = customSources.where(
      (plan) => plan.inboundId == directions.inboundId,
    );
    for (final source in [directions.upload, directions.download]) {
      if (source.planId.isNotEmpty) {
        if (allowed.any((plan) => plan.id == source.planId)) continue;
        return zh ? '原来源已不可用，请重新选择' : 'Select an available source.';
      }
      if (!allowed.any((plan) => plan.allowExternalRelay)) {
        return zh
            ? '此入站未开放自有中转'
            : 'Personal relays are unavailable for this inbound.';
      }
      if (source.address.isEmpty ||
          source.address.contains(RegExp(r'[\s/@?#]')) ||
          source.port < 1 ||
          source.port > 65535) {
        return zh ? '请填写中转地址和有效端口' : 'Enter a relay host and a valid port.';
      }
    }
    return null;
  }
}

MyPlanEntryPlan readEntryPlan(Map json) => (
  id: json['id'] as String,
  label: json['label'] as String? ?? json['id'] as String,
  inboundId: json['inbound_id'] as String? ?? '',
  protocol: json['protocol'] as String,
  allowCustomSources: json['allow_custom_sources'] == true,
  allowExternalRelay: json['allow_external_relay'] == true,
  uploadSource: json['upload_source'] as String? ?? '',
  downloadSource: json['download_source'] as String? ?? '',
);

Map<String, Object> describeEntryPlan(MyPlanEntryPlan plan) => {
  'id': plan.id,
  'label': plan.label,
  'inbound_id': plan.inboundId,
  'protocol': plan.protocol,
  'allow_custom_sources': plan.allowCustomSources,
  'allow_external_relay': plan.allowExternalRelay,
  'upload_source': plan.uploadSource,
  'download_source': plan.downloadSource,
};

MyPlanOutboundTransport readOutboundTransport(Map json) {
  final id = json['entry_plan_id'] as String? ?? '';
  final directions = json['xhttp_directions'] as Map?;
  if (directions == null) return (planId: id, directions: null);
  if (id.isNotEmpty) throw const FormatException('Conflicting entry choices');
  MyPlanTransportSource source(Map raw) {
    final plan = raw['plan_id'] as String? ?? '';
    if (plan.isNotEmpty) return planSource(plan);
    return (
      planId: '',
      address: raw['address'] as String,
      port: raw['port'] as int,
    );
  }

  return (
    planId: '',
    directions: (
      inboundId: directions['inbound_id'] as String,
      upload: source(directions['upload'] as Map),
      download: source(directions['download'] as Map),
    ),
  );
}

Map<String, Object> encodeOutboundTransport(MyPlanOutboundTransport transport) {
  Map<String, Object> source(MyPlanTransportSource value) =>
      value.planId.isNotEmpty
      ? {'plan_id': value.planId}
      : {'address': value.address, 'port': value.port};
  return {
    if (transport.directions case final directions?)
      'xhttp_directions': {
        'inbound_id': directions.inboundId,
        'upload': source(directions.upload),
        'download': source(directions.download),
      }
    else if (transport.planId.isNotEmpty)
      'entry_plan_id': transport.planId,
  };
}
