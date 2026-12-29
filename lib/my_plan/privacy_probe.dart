import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:collection/collection.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'models.dart';

class StunServerEndpoint {
  final String host;
  final int port;

  const StunServerEndpoint(this.host, this.port);
}

const defaultDomesticStunHost = 'stun.miwifi.com';
const defaultDomesticStunFallbackHosts = <String>['stun.chat.bilibili.com'];
const defaultOverseasStunHost = 'stun.cloudflare.com';
const defaultStunPort = 3478;
const defaultOverseasIpv4StunEndpoints = <StunServerEndpoint>[
  StunServerEndpoint('162.159.207.0', 3478),
  StunServerEndpoint('74.125.250.129', 19302),
];
const defaultOverseasIpv6StunEndpoints = <StunServerEndpoint>[
  StunServerEndpoint('2606:4700:49::', 3478),
  StunServerEndpoint('2001:4860:4864:5:8000::1', 19302),
];
const defaultDnsCheckDomains = <String>[
  'www.google.com',
  'api.openai.com',
  'www.cloudflare.com',
];

const int stunHeaderSize = 20;
const int stunTransactionIdLength = 12;
const int stunMessageTypeBindingRequest = 0x0001;
const int stunMessageTypeBindingResponse = 0x0101;
const int stunMagicCookie = 0x2112A442;
const int stunAttrMappedAddress = 0x0001;
const int stunAttrXorMappedAddress = 0x0020;

const _magicCookieBytes = <int>[0x21, 0x12, 0xA4, 0x42];
const _stringListEq = ListEquality<String>();

enum PrivacyProbeStatus {
  pass,
  warn,
  fail;

  static PrivacyProbeStatus parse(Object? raw) {
    if (raw is String) {
      switch (raw.trim().toLowerCase()) {
        case 'pass':
          return PrivacyProbeStatus.pass;
        case 'fail':
          return PrivacyProbeStatus.fail;
        case 'warn':
          return PrivacyProbeStatus.warn;
      }
    }
    return PrivacyProbeStatus.warn;
  }

  String get wireName => name;

  static PrivacyProbeStatus worst(Iterable<PrivacyProbeStatus> statuses) {
    var current = PrivacyProbeStatus.pass;
    for (final status in statuses) {
      if (status == PrivacyProbeStatus.fail) {
        return PrivacyProbeStatus.fail;
      }
      if (status == PrivacyProbeStatus.warn) {
        current = PrivacyProbeStatus.warn;
      }
    }
    return current;
  }
}

enum StunEndpointOutcome {
  reachable,
  blocked,
  dnsFailed,
  error;

  static StunEndpointOutcome parse(Object? raw) {
    if (raw is String) {
      for (final value in StunEndpointOutcome.values) {
        if (value.name == raw.trim()) {
          return value;
        }
      }
    }
    return StunEndpointOutcome.error;
  }
}

class StunMappedEndpoint {
  final String ip;
  final int port;
  final InternetAddressType family;
  final bool isXorMapped;

  const StunMappedEndpoint({
    required this.ip,
    required this.port,
    required this.family,
    required this.isXorMapped,
  });

  @override
  bool operator ==(Object other) {
    return other is StunMappedEndpoint &&
        other.ip == ip &&
        other.port == port &&
        other.family == family &&
        other.isXorMapped == isXorMapped;
  }

  @override
  int get hashCode => Object.hash(ip, port, family, isXorMapped);
}

Uint8List generateStunTransactionId([Random? random]) {
  final rng = random ?? Random.secure();
  final out = Uint8List(stunTransactionIdLength);
  for (var i = 0; i < out.length; i++) {
    out[i] = rng.nextInt(256);
  }
  return out;
}

/// Builds a valid 20-byte RFC 5389 STUN Binding Request.
Uint8List buildStunBindingRequest({Uint8List? transactionId}) {
  final txnId = transactionId ?? generateStunTransactionId();
  if (txnId.length != stunTransactionIdLength) {
    throw ArgumentError.value(
      txnId.length,
      'transactionId',
      'STUN transaction ID must be $stunTransactionIdLength bytes',
    );
  }
  final packet = Uint8List(stunHeaderSize);
  final bd = ByteData.sublistView(packet);
  bd.setUint16(0, stunMessageTypeBindingRequest, Endian.big);
  bd.setUint16(2, 0, Endian.big);
  bd.setUint32(4, stunMagicCookie, Endian.big);
  packet.setRange(8, stunHeaderSize, txnId);
  return packet;
}

/// Parses an RFC 5389 Binding Response (`0x0101`), preferring
/// `XOR-MAPPED-ADDRESS` (`0x0020`) and falling back to `MAPPED-ADDRESS` (`0x0001`).
StunMappedEndpoint? parseStunBindingResponse(
  Uint8List packet, {
  required Uint8List expectedTransactionId,
}) {
  if (expectedTransactionId.length != stunTransactionIdLength ||
      packet.length < stunHeaderSize) {
    return null;
  }
  final bd = ByteData.sublistView(packet);
  final msgType = bd.getUint16(0, Endian.big);
  final msgLen = bd.getUint16(2, Endian.big);
  final cookie = bd.getUint32(4, Endian.big);
  if (msgType != stunMessageTypeBindingResponse ||
      cookie != stunMagicCookie ||
      msgLen % 4 != 0 ||
      stunHeaderSize + msgLen > packet.length) {
    return null;
  }
  for (var i = 0; i < stunTransactionIdLength; i++) {
    if (packet[8 + i] != expectedTransactionId[i]) {
      return null;
    }
  }

  final end = stunHeaderSize + msgLen;
  var offset = stunHeaderSize;
  StunMappedEndpoint? fallbackMapped;

  while (offset + 4 <= end) {
    final attrType = bd.getUint16(offset, Endian.big);
    final attrLen = bd.getUint16(offset + 2, Endian.big);
    final valueStart = offset + 4;
    final valueEnd = valueStart + attrLen;
    if (valueEnd > end) {
      return null;
    }
    if (attrType == stunAttrXorMappedAddress) {
      final xorEndpoint = _decodeStunAddressAttr(
        packet: packet,
        valueStart: valueStart,
        attrLen: attrLen,
        xorDecode: true,
        transactionId: expectedTransactionId,
      );
      if (xorEndpoint != null) {
        return xorEndpoint;
      }
    } else if (attrType == stunAttrMappedAddress && fallbackMapped == null) {
      fallbackMapped = _decodeStunAddressAttr(
        packet: packet,
        valueStart: valueStart,
        attrLen: attrLen,
        xorDecode: false,
        transactionId: expectedTransactionId,
      );
    }
    final paddedLen = (attrLen + 3) & ~3;
    offset = valueStart + paddedLen;
  }

  return fallbackMapped;
}

StunMappedEndpoint? _decodeStunAddressAttr({
  required Uint8List packet,
  required int valueStart,
  required int attrLen,
  required bool xorDecode,
  required Uint8List transactionId,
}) {
  if (attrLen < 8) {
    return null;
  }
  final familyCode = packet[valueStart + 1];
  final bd = ByteData.sublistView(packet);
  final rawPort = bd.getUint16(valueStart + 2, Endian.big);
  final port = xorDecode ? (rawPort ^ (stunMagicCookie >> 16)) : rawPort;

  if (familyCode == 0x01) {
    if (attrLen < 8) {
      return null;
    }
    final rawIp = Uint8List(4);
    for (var i = 0; i < 4; i++) {
      final b = packet[valueStart + 4 + i];
      rawIp[i] = xorDecode ? (b ^ _magicCookieBytes[i]) : b;
    }
    final addr = InternetAddress.fromRawAddress(
      rawIp,
      type: InternetAddressType.IPv4,
    );
    return StunMappedEndpoint(
      ip: addr.address,
      port: port,
      family: InternetAddressType.IPv4,
      isXorMapped: xorDecode,
    );
  }

  if (familyCode == 0x02) {
    if (attrLen < 20) {
      return null;
    }
    final rawIp = Uint8List(16);
    for (var i = 0; i < 16; i++) {
      final b = packet[valueStart + 4 + i];
      if (!xorDecode) {
        rawIp[i] = b;
      } else {
        final keyByte = i < 4 ? _magicCookieBytes[i] : transactionId[i - 4];
        rawIp[i] = b ^ keyByte;
      }
    }
    final addr = InternetAddress.fromRawAddress(
      rawIp,
      type: InternetAddressType.IPv6,
    );
    return StunMappedEndpoint(
      ip: addr.address,
      port: port,
      family: InternetAddressType.IPv6,
      isXorMapped: xorDecode,
    );
  }

  return null;
}

class StunProbeResult {
  final String label;
  final String host;
  final int port;
  final List<String> resolvedIps;
  final StunEndpointOutcome outcome;
  final PrivacyProbeStatus status;
  final String? mappedIp;
  final int? mappedPort;
  final int? latencyMs;
  final String summary;

  const StunProbeResult({
    required this.label,
    required this.host,
    required this.port,
    this.resolvedIps = const [],
    required this.outcome,
    required this.status,
    this.mappedIp,
    this.mappedPort,
    this.latencyMs,
    required this.summary,
  });

  bool get reachable => outcome == StunEndpointOutcome.reachable;

  Map<String, Object?> toJson() => {
    'label': label,
    'host': host,
    'port': port,
    'resolved_ips': resolvedIps,
    'outcome': outcome.name,
    'status': status.wireName,
    if (mappedIp != null) 'mapped_ip': mappedIp,
    if (mappedPort != null) 'mapped_port': mappedPort,
    if (latencyMs != null) 'latency_ms': latencyMs,
    'summary': summary,
  };

  factory StunProbeResult.fromJson(Map<String, Object?> json) {
    final rawIps = json['resolved_ips'];
    return StunProbeResult(
      label: json['label'] is String ? json['label'] as String : '',
      host: json['host'] is String ? json['host'] as String : '',
      port: json['port'] is int ? json['port'] as int : defaultStunPort,
      resolvedIps: rawIps is List
          ? List.unmodifiable([
              for (final ip in rawIps)
                if (ip is String) ip,
            ])
          : const [],
      outcome: StunEndpointOutcome.parse(json['outcome']),
      status: PrivacyProbeStatus.parse(json['status']),
      mappedIp: json['mapped_ip'] as String?,
      mappedPort: json['mapped_port'] as int?,
      latencyMs: json['latency_ms'] as int?,
      summary: json['summary'] is String ? json['summary'] as String : '',
    );
  }

  @override
  bool operator ==(Object other) {
    return other is StunProbeResult &&
        other.label == label &&
        other.host == host &&
        other.port == port &&
        _stringListEq.equals(other.resolvedIps, resolvedIps) &&
        other.outcome == outcome &&
        other.status == status &&
        other.mappedIp == mappedIp &&
        other.mappedPort == mappedPort &&
        other.latencyMs == latencyMs &&
        other.summary == summary;
  }

  @override
  int get hashCode => Object.hash(
    label,
    host,
    port,
    _stringListEq.hash(resolvedIps),
    outcome,
    status,
    mappedIp,
    mappedPort,
    latencyMs,
    summary,
  );
}

class DnsLeakResolverInfo {
  final String ip;
  final String country;
  final String countryName;
  final String asn;
  final String org;

  const DnsLeakResolverInfo({
    required this.ip,
    this.country = '',
    this.countryName = '',
    this.asn = '',
    this.org = '',
  });

  bool get isChinaMainland => country.trim().toLowerCase() == 'cn';

  Map<String, Object?> toJson() => {
    'ip': ip,
    if (country.isNotEmpty) 'country': country,
    if (countryName.isNotEmpty) 'country_name': countryName,
    if (asn.isNotEmpty) 'asn': asn,
    if (org.isNotEmpty) 'org': org,
  };

  factory DnsLeakResolverInfo.fromJson(Map<String, Object?> json) {
    return DnsLeakResolverInfo(
      ip: json['ip'] is String ? (json['ip'] as String).trim() : '',
      country: json['country'] is String
          ? (json['country'] as String).trim()
          : '',
      countryName: json['country_name'] is String
          ? (json['country_name'] as String).trim()
          : '',
      asn: json['asn'] is String ? (json['asn'] as String).trim() : '',
      org: json['org'] is String ? (json['org'] as String).trim() : '',
    );
  }
}

class DnsLeakApiCheckResult {
  final String provider;
  final PrivacyProbeStatus status;
  final String? exitIp;
  final String? exitCountry;
  final List<DnsLeakResolverInfo> resolvers;
  final bool cnResolverDetected;
  final String summary;

  const DnsLeakApiCheckResult({
    required this.provider,
    required this.status,
    this.exitIp,
    this.exitCountry,
    this.resolvers = const [],
    this.cnResolverDetected = false,
    required this.summary,
  });

  Map<String, Object?> toJson() => {
    'provider': provider,
    'status': status.wireName,
    if (exitIp != null && exitIp!.isNotEmpty) 'exit_ip': exitIp,
    if (exitCountry != null && exitCountry!.isNotEmpty)
      'exit_country': exitCountry,
    'resolvers': [for (final r in resolvers) r.toJson()],
    'cn_resolver_detected': cnResolverDetected,
    'summary': summary,
  };

  factory DnsLeakApiCheckResult.fromJson(Map<String, Object?> json) {
    final rawResolvers = json['resolvers'];
    return DnsLeakApiCheckResult(
      provider: json['provider'] is String ? json['provider'] as String : '',
      status: PrivacyProbeStatus.parse(json['status']),
      exitIp: json['exit_ip'] as String?,
      exitCountry: json['exit_country'] as String?,
      resolvers: rawResolvers is List
          ? List.unmodifiable([
              for (final item in rawResolvers)
                if (item is Map)
                  DnsLeakResolverInfo.fromJson(Map<String, Object?>.from(item)),
            ])
          : const [],
      cnResolverDetected: json['cn_resolver_detected'] == true,
      summary: json['summary'] is String ? json['summary'] as String : '',
    );
  }
}

class DnsLeakCheckResult {
  final PrivacyProbeStatus status;
  final List<String> domainsChecked;
  final Map<String, List<String>> resolvedIpsByDomain;
  final bool fakeIpDetected;
  final bool ipv4FakeIpDetected;
  final bool ipv6FakeIpDetected;
  final bool unexpectedIpv6Detected;
  final bool realPublicIpv4Detected;
  final bool realPublicIpv6Detected;
  final String ipv4Summary;
  final String ipv6Summary;
  final DnsLeakApiCheckResult? dnsLeakApi;
  final String summary;

  const DnsLeakCheckResult({
    required this.status,
    this.domainsChecked = const [],
    this.resolvedIpsByDomain = const {},
    this.fakeIpDetected = false,
    this.ipv4FakeIpDetected = false,
    this.ipv6FakeIpDetected = false,
    this.unexpectedIpv6Detected = false,
    this.realPublicIpv4Detected = false,
    this.realPublicIpv6Detected = false,
    this.ipv4Summary = '',
    this.ipv6Summary = '',
    this.dnsLeakApi,
    required this.summary,
  });

  Map<String, Object?> toJson() => {
    'status': status.wireName,
    'domains_checked': domainsChecked,
    'resolved_ips_by_domain': resolvedIpsByDomain,
    'fake_ip_detected': fakeIpDetected,
    'ipv4_fake_ip_detected': ipv4FakeIpDetected,
    'ipv6_fake_ip_detected': ipv6FakeIpDetected,
    'unexpected_ipv6_detected': unexpectedIpv6Detected,
    'real_public_ipv4_detected': realPublicIpv4Detected,
    'real_public_ipv6_detected': realPublicIpv6Detected,
    if (ipv4Summary.isNotEmpty) 'ipv4_summary': ipv4Summary,
    if (ipv6Summary.isNotEmpty) 'ipv6_summary': ipv6Summary,
    if (dnsLeakApi != null) 'dns_leak_api': dnsLeakApi!.toJson(),
    'summary': summary,
  };

  factory DnsLeakCheckResult.fromJson(Map<String, Object?> json) {
    final rawDomains = json['domains_checked'];
    final rawMap = json['resolved_ips_by_domain'];
    final parsedMap = <String, List<String>>{};
    if (rawMap is Map) {
      for (final entry in rawMap.entries) {
        if (entry.key is String && entry.value is List) {
          parsedMap[entry.key as String] = List.unmodifiable([
            for (final ip in entry.value as List)
              if (ip is String) ip,
          ]);
        }
      }
    }
    final rawApi = json['dns_leak_api'];
    final ipv4Fake = json['ipv4_fake_ip_detected'] == true;
    final ipv6Fake = json['ipv6_fake_ip_detected'] == true;
    return DnsLeakCheckResult(
      status: PrivacyProbeStatus.parse(json['status']),
      domainsChecked: rawDomains is List
          ? List.unmodifiable([
              for (final d in rawDomains)
                if (d is String) d,
            ])
          : const [],
      resolvedIpsByDomain: Map.unmodifiable(parsedMap),
      fakeIpDetected: json['fake_ip_detected'] == true || ipv4Fake || ipv6Fake,
      ipv4FakeIpDetected: ipv4Fake,
      ipv6FakeIpDetected: ipv6Fake,
      unexpectedIpv6Detected: json['unexpected_ipv6_detected'] == true,
      realPublicIpv4Detected: json['real_public_ipv4_detected'] == true,
      realPublicIpv6Detected: json['real_public_ipv6_detected'] == true,
      ipv4Summary: json['ipv4_summary'] is String
          ? json['ipv4_summary'] as String
          : '',
      ipv6Summary: json['ipv6_summary'] is String
          ? json['ipv6_summary'] as String
          : '',
      dnsLeakApi: rawApi is Map
          ? DnsLeakApiCheckResult.fromJson(Map<String, Object?>.from(rawApi))
          : null,
      summary: json['summary'] is String ? json['summary'] as String : '',
    );
  }
}

class LocalPrivacyProbeReport {
  final PrivacyProbeStatus status;
  final DateTime checkedAt;
  final String stunPolicy;
  final bool clientIpv6Enabled;
  final StunProbeResult domesticStun;
  final StunProbeResult overseasStun;
  final StunProbeResult? overseasIpv6Stun;
  final DnsLeakCheckResult dnsLeakCheck;
  final MyPlanPrivacyAuditReport? serverAudit;
  final String summary;

  const LocalPrivacyProbeReport({
    required this.status,
    required this.checkedAt,
    required this.stunPolicy,
    required this.clientIpv6Enabled,
    required this.domesticStun,
    required this.overseasStun,
    this.overseasIpv6Stun,
    required this.dnsLeakCheck,
    this.serverAudit,
    required this.summary,
  });

  Map<String, Object?> toJson() => {
    'status': status.wireName,
    'checked_at': checkedAt.toUtc().toIso8601String(),
    'stun_policy': stunPolicy,
    'client_ipv6_enabled': clientIpv6Enabled,
    'domestic_stun': domesticStun.toJson(),
    'overseas_stun': overseasStun.toJson(),
    if (overseasIpv6Stun != null)
      'overseas_ipv6_stun': overseasIpv6Stun!.toJson(),
    'dns_leak_check': dnsLeakCheck.toJson(),
    if (serverAudit != null) 'server_audit': serverAudit!.toJson(),
    'summary': summary,
  };

  factory LocalPrivacyProbeReport.fromJson(Map<String, Object?> json) {
    final rawServer = json['server_audit'];
    final rawOverseasV6 = json['overseas_ipv6_stun'];
    return LocalPrivacyProbeReport(
      status: PrivacyProbeStatus.parse(json['status']),
      checkedAt:
          DateTime.tryParse(json['checked_at']?.toString() ?? '')?.toUtc() ??
          DateTime.fromMillisecondsSinceEpoch(0, isUtc: true),
      stunPolicy: MyPlanSmartRouting.normalizeStunPolicy(json['stun_policy']),
      clientIpv6Enabled: json['client_ipv6_enabled'] == true,
      domesticStun: StunProbeResult.fromJson(
        Map<String, Object?>.from((json['domestic_stun'] as Map?) ?? const {}),
      ),
      overseasStun: StunProbeResult.fromJson(
        Map<String, Object?>.from((json['overseas_stun'] as Map?) ?? const {}),
      ),
      overseasIpv6Stun: rawOverseasV6 is Map
          ? StunProbeResult.fromJson(Map<String, Object?>.from(rawOverseasV6))
          : null,
      dnsLeakCheck: DnsLeakCheckResult.fromJson(
        Map<String, Object?>.from((json['dns_leak_check'] as Map?) ?? const {}),
      ),
      serverAudit: rawServer is Map
          ? MyPlanPrivacyAuditReport.fromJson(
              Map<String, Object?>.from(rawServer),
            )
          : null,
      summary: json['summary'] is String ? json['summary'] as String : '',
    );
  }
}

class PrivacyProbeScheduler {
  const PrivacyProbeScheduler._();

  static bool isIntervalEnabled(int intervalHours) {
    return intervalHours > 0 &&
        myPlanPrivacyCheckIntervals.contains(intervalHours);
  }

  static bool isDue({
    required int intervalHours,
    required DateTime? lastCheckedAt,
    DateTime? now,
  }) {
    if (!isIntervalEnabled(intervalHours)) {
      return false;
    }
    if (lastCheckedAt == null) {
      return true;
    }
    final current = (now ?? DateTime.now()).toUtc();
    return current.difference(lastCheckedAt.toUtc()) >=
        Duration(hours: intervalHours);
  }

  static Duration? nextDelay({
    required int intervalHours,
    required DateTime? lastCheckedAt,
    DateTime? now,
  }) {
    if (!isIntervalEnabled(intervalHours)) {
      return null;
    }
    if (lastCheckedAt == null) {
      return Duration.zero;
    }
    final current = (now ?? DateTime.now()).toUtc();
    final elapsed = current.difference(lastCheckedAt.toUtc());
    final remaining = Duration(hours: intervalHours) - elapsed;
    return remaining.isNegative ? Duration.zero : remaining;
  }
}

typedef MyPlanDnsLookupFn = Future<List<InternetAddress>> Function(String host);
typedef MyPlanDnsLookupByTypeFn =
    Future<List<InternetAddress>> Function(
      String host,
      InternetAddressType type,
    );
typedef MyPlanLocalIpv6AddressesFn = Future<List<InternetAddress>> Function();
typedef MyPlanUdpStunExchangeFn =
    Future<Uint8List?> Function(
      InternetAddress address,
      int port,
      Uint8List requestPacket,
      Duration timeout,
    );
typedef MyPlanServerPrivacyAuditFn =
    Future<MyPlanPrivacyAuditReport?> Function();
typedef MyPlanDnsLeakApiCheckFn =
    Future<DnsLeakApiCheckResult?> Function(Duration timeout);

/// Parses `https://bash.ws/dnsleak/test/<id>?json` response rows into a
/// structured [DnsLeakApiCheckResult].
DnsLeakApiCheckResult parseBashWsDnsLeakJson(
  String rawJson, {
  String provider = 'bash.ws',
}) {
  return _parseBashWsRows(jsonDecode(rawJson), provider);
}

const _bashWsNoResolvers = 'No DNS servers found. Try again...';

DnsLeakApiCheckResult _parseBashWsRows(Object? decoded, String provider) {
  if (decoded is! List) {
    return DnsLeakApiCheckResult(
      provider: provider,
      status: PrivacyProbeStatus.warn,
      summary: '上游 DNS 校验响应格式无效',
    );
  }
  String? exitIp;
  String? exitCountry;
  final seenIps = <String>{};
  final resolvers = <DnsLeakResolverInfo>[];
  var incomplete = false;
  for (final item in decoded) {
    if (item is! Map) {
      continue;
    }
    final map = Map<String, Object?>.from(item);
    final type = (map['type']?.toString() ?? '').trim().toLowerCase();
    if (type == 'ip') {
      final ip = (map['ip']?.toString() ?? '').trim();
      final country = (map['country']?.toString() ?? '').trim().toLowerCase();
      if (ip.isNotEmpty) {
        exitIp = ip;
        if (country.isNotEmpty) {
          exitCountry = country.toUpperCase();
        }
      }
    } else if (type == 'dns') {
      final info = DnsLeakResolverInfo.fromJson(map);
      if (InternetAddress.tryParse(info.ip) == null ||
          !RegExp(r'^[A-Za-z]{2}$').hasMatch(info.country) ||
          ['XX', 'ZZ'].contains(info.country.toUpperCase())) {
        incomplete = true;
      }
      if (info.ip.isNotEmpty && seenIps.add(info.ip)) {
        resolvers.add(info);
      }
    }
  }

  final cnResolvers = [
    for (final r in resolvers)
      if (r.isChinaMainland) r,
  ];
  if (cnResolvers.isNotEmpty) {
    final desc = cnResolvers
        .take(2)
        .map((r) => r.org.isNotEmpty ? '${r.ip} (${r.org})' : r.ip)
        .join(', ');
    return DnsLeakApiCheckResult(
      provider: provider,
      status: PrivacyProbeStatus.fail,
      exitIp: exitIp,
      exitCountry: exitCountry,
      resolvers: List.unmodifiable(resolvers),
      cnResolverDetected: true,
      summary: '上游 DNS 校验：观测到中国大陆解析器，请核对分流（$desc）',
    );
  }
  if (resolvers.isEmpty) {
    return DnsLeakApiCheckResult(
      provider: provider,
      status: PrivacyProbeStatus.warn,
      exitIp: exitIp,
      exitCountry: exitCountry,
      summary: '上游 DNS 校验：未观测到解析器记录（$provider）',
    );
  }
  if (incomplete) {
    return DnsLeakApiCheckResult(
      provider: provider,
      status: PrivacyProbeStatus.warn,
      resolvers: List.unmodifiable(resolvers),
      exitIp: exitIp,
      exitCountry: exitCountry,
      summary: '上游 DNS 解析器地址或地区信息不完整',
    );
  }
  final orgs = <String>[];
  for (final r in resolvers) {
    final label = r.org.isNotEmpty
        ? r.org
        : (r.country.isNotEmpty ? r.country.toUpperCase() : r.ip);
    if (label.isNotEmpty && !orgs.contains(label)) {
      orgs.add(label);
    }
  }
  final countries = <String>{
    for (final r in resolvers)
      if (r.country.isNotEmpty) r.country.toUpperCase(),
  };
  final orgText = orgs.take(2).join(' / ');
  final countryText = countries.isNotEmpty
      ? ' / ${countries.take(3).join('/')}'
      : '';
  return DnsLeakApiCheckResult(
    provider: provider,
    status: PrivacyProbeStatus.pass,
    exitIp: exitIp,
    exitCountry: exitCountry,
    resolvers: List.unmodifiable(resolvers),
    cnResolverDetected: false,
    summary:
        '上游 DNS 校验：${resolvers.length} 个解析器（$orgText$countryText），本次未观测到国内解析器',
  );
}

DnsLeakApiCheckResult _dnsWarning(String reason) => DnsLeakApiCheckResult(
  provider: 'bash.ws',
  status: PrivacyProbeStatus.warn,
  summary: '上游 DNS 校验未完成（$reason）',
);

String _dnsFailure(Object error) => switch (error) {
  TimeoutException() => '超时',
  TlsException() => 'TLS 握手失败',
  SocketException() when error.address == null => '解析或连接失败',
  SocketException() => '连接失败',
  HttpException() => 'HTTP 通信失败',
  FormatException() => '响应格式无效',
  _ => '检测失败',
};

Future<DnsLeakApiCheckResult?> defaultMyPlanBashWsDnsLeakCheck(
  Duration timeout, {
  Future<List<String?>> Function(String id)? trigger,
  Future<(int, String)> Function(Uri url)? readResult,
}) async {
  final budget = timeout < const Duration(seconds: 4)
      ? const Duration(seconds: 4)
      : timeout;
  final random = Random.secure();
  final rid = List.generate(
    8,
    (_) => random.nextInt(256).toRadixString(16).padLeft(2, '0'),
  ).join();
  final client = HttpClient()
    ..connectionTimeout = budget
    ..badCertificateCallback = null;
  final elapsed = Stopwatch()..start();
  var stage = '触发查询';
  Future<List<String?>> triggerQueries(String rid) async {
    // A local lookup may only return a Fake-IP. Connecting to the probe name
    // also triggers resolution through the app's normal proxy path. The probe
    // names can fail certificate verification after DNS has already run.
    return Future.wait([
      for (var i = 1; i <= 3; i++)
        () async {
          final host = '$i.$rid.bash.ws';
          final lookup = InternetAddress.lookup(host)
              .timeout(const Duration(seconds: 2))
              .then((ips) => ips.isNotEmpty, onError: (_) => false);
          try {
            final req = await client.getUrl(Uri.https(host, '/'));
            req.followRedirects = false;
            req.headers.set(HttpHeaders.userAgentHeader, 'FlClash/privacy');
            final response = await req.close();
            await response.listen(null).cancel();
            await lookup;
            return null;
          } on Exception catch (error) {
            return await lookup ? _dnsFailure(error) : '本地解析和连接失败';
          }
        }(),
    ]);
  }

  Future<(int, String)> fetch(Uri url) async {
    final req = await client.getUrl(url);
    req.followRedirects = false;
    req.headers.set(HttpHeaders.acceptHeader, 'application/json');
    req.headers.set(HttpHeaders.cacheControlHeader, 'no-cache');
    req.headers.set(HttpHeaders.userAgentHeader, 'FlClash/privacy');
    final response = await req.close();
    final status = response.statusCode;
    if (status < 200 || status >= 300) {
      await response.listen(null).cancel();
      return (status, '');
    }
    return (status, await utf8.decoder.bind(response).join());
  }

  Future<DnsLeakApiCheckResult> check() async {
    final attempts = await Future.sync(() => (trigger ?? triggerQueries)(rid))
        .timeout(const Duration(milliseconds: 2500))
        .onError<Exception>((error, _) => [_dnsFailure(error)]);
    final url = Uri.parse('https://bash.ws/dnsleak/test/$rid?json');
    for (var attempt = 0; ; attempt++) {
      var delay = const Duration(milliseconds: 300);
      bool canRetry() => attempt == 0 && elapsed.elapsed + delay < budget * 3;
      try {
        stage = '读取结果';
        final (status, body) = await (readResult ?? fetch)(url).timeout(budget);
        if (status < 200 || status >= 300) {
          if (status < 500 || status >= 600 || !canRetry()) {
            return _dnsWarning('HTTP $status');
          }
        } else {
          stage = '解析结果';
          final decoded = jsonDecode(body);
          // bash.ws uses an error object while the authority has no records.
          final rows = decoded is Map && decoded['error'] == _bashWsNoResolvers
              ? const []
              : decoded;
          final result = _parseBashWsRows(rows, 'bash.ws');
          // Only an empty observation can be delayed. Never replace a
          // resolver sighting or a malformed response with a later sample.
          if (result.resolvers.isNotEmpty ||
              rows is! List ||
              rows.any(
                (row) =>
                    row is! Map ||
                    !const ['ip', 'conclusion'].contains(row['type']),
              )) {
            return result;
          }
          delay = const Duration(milliseconds: 1500);
          if (!canRetry()) {
            if (attempts.isNotEmpty && !attempts.contains(null)) {
              return _dnsWarning('未观测到解析器，触发查询时${attempts.first}');
            }
            return result;
          }
        }
      } on Exception catch (error) {
        if (!canRetry() ||
            error is TlsException ||
            error is! SocketException && error is! TimeoutException) {
          rethrow;
        }
      }
      await Future<void>.delayed(delay);
    }
  }

  try {
    return await check().timeout(budget * 3);
  } on Exception catch (error) {
    return _dnsWarning('$stage · ${_dnsFailure(error)}');
  } finally {
    client.close(force: true);
  }
}

Future<List<InternetAddress>> defaultMyPlanDnsLookup(String host) {
  return InternetAddress.lookup(host).timeout(const Duration(seconds: 3));
}

Future<List<InternetAddress>> defaultMyPlanDnsLookupByType(
  String host,
  InternetAddressType type,
) {
  return InternetAddress.lookup(
    host,
    type: type,
  ).timeout(const Duration(seconds: 3));
}

Future<List<InternetAddress>> defaultMyPlanLocalIpv6Addresses() async {
  try {
    final interfaces = await NetworkInterface.list(
      type: InternetAddressType.IPv6,
      includeLinkLocal: false,
      includeLoopback: false,
    );
    final out = <InternetAddress>[];
    for (final iface in interfaces) {
      for (final addr in iface.addresses) {
        if (_isPublicUnicastIpv6(addr)) {
          out.add(addr);
        }
      }
    }
    return out;
  } catch (_) {
    return const [];
  }
}

Future<Uint8List?> defaultMyPlanUdpStunExchange(
  InternetAddress address,
  int port,
  Uint8List requestPacket,
  Duration timeout,
) async {
  RawDatagramSocket? socket;
  final completer = Completer<Uint8List?>();
  StreamSubscription<RawSocketEvent>? subscription;
  Timer? timer;
  try {
    final bindAddr = address.type == InternetAddressType.IPv6
        ? InternetAddress.anyIPv6
        : InternetAddress.anyIPv4;
    socket = await RawDatagramSocket.bind(bindAddr, 0).timeout(timeout);
    subscription = socket.listen(
      (event) {
        if (event == RawSocketEvent.read && !completer.isCompleted) {
          final datagram = socket?.receive();
          if (datagram != null && datagram.data.isNotEmpty) {
            completer.complete(Uint8List.fromList(datagram.data));
          }
        }
      },
      onError: (_) {
        if (!completer.isCompleted) {
          completer.complete(null);
        }
      },
      onDone: () {
        if (!completer.isCompleted) {
          completer.complete(null);
        }
      },
    );
    timer = Timer(timeout, () {
      if (!completer.isCompleted) {
        completer.complete(null);
      }
    });
    final sent = socket.send(requestPacket, address, port);
    if (sent <= 0 && !completer.isCompleted) {
      completer.complete(null);
    }
    return await completer.future;
  } catch (_) {
    return null;
  } finally {
    timer?.cancel();
    await subscription?.cancel();
    socket?.close();
  }
}

bool isMihomoFakeIpV4(InternetAddress address) {
  if (address.type != InternetAddressType.IPv4) {
    return false;
  }
  final raw = address.rawAddress;
  return raw.length == 4 && raw[0] == 198 && (raw[1] == 18 || raw[1] == 19);
}

bool isMihomoFakeIpV6(InternetAddress address) {
  if (address.type != InternetAddressType.IPv6) {
    return false;
  }
  final raw = address.rawAddress;
  return raw.length == 16 && (raw[0] & 0xFE) == 0xFC;
}

bool _isLoopbackOrUnspecified(InternetAddress address) {
  if (address.isLoopback) {
    return true;
  }
  return address.rawAddress.every((b) => b == 0);
}

bool _isPublicUnicastIpv6(InternetAddress address) {
  if (address.type != InternetAddressType.IPv6) {
    return false;
  }
  final raw = address.rawAddress;
  if (raw.length != 16) {
    return false;
  }
  if (_isLoopbackOrUnspecified(address) ||
      address.isLinkLocal ||
      address.isMulticast ||
      isMihomoFakeIpV6(address)) {
    return false;
  }
  // Exclude IPv4-mapped IPv6 addresses (::ffff:0:0/96).
  var isV4Mapped = true;
  for (var i = 0; i < 10; i++) {
    if (raw[i] != 0) {
      isV4Mapped = false;
      break;
    }
  }
  if (isV4Mapped && raw[10] == 0xFF && raw[11] == 0xFF) {
    return false;
  }
  return true;
}

/// Returns true when [a] and [b] are both IPv6 addresses sharing identical raw bytes.
bool _sameIpv6Bytes(InternetAddress a, InternetAddress b) {
  if (a.type != InternetAddressType.IPv6 ||
      b.type != InternetAddressType.IPv6) {
    return false;
  }
  final rawA = a.rawAddress;
  final rawB = b.rawAddress;
  if (rawA.length != 16 || rawB.length != 16) {
    return false;
  }
  for (var i = 0; i < 16; i++) {
    if (rawA[i] != rawB[i]) {
      return false;
    }
  }
  return true;
}

/// Returns true when [a] and [b] are both IPv6 addresses sharing the same `/64` prefix.
bool sameIpv6Prefix64(InternetAddress a, InternetAddress b) {
  if (a.type != InternetAddressType.IPv6 ||
      b.type != InternetAddressType.IPv6) {
    return false;
  }
  final rawA = a.rawAddress;
  final rawB = b.rawAddress;
  if (rawA.length != 16 || rawB.length != 16) {
    return false;
  }
  for (var i = 0; i < 8; i++) {
    if (rawA[i] != rawB[i]) {
      return false;
    }
  }
  return true;
}

InternetAddress? _tryParseIpv6(String? ip) {
  if (ip == null || ip.isEmpty) {
    return null;
  }
  final parsed = InternetAddress.tryParse(ip);
  if (parsed == null || parsed.type != InternetAddressType.IPv6) {
    return null;
  }
  return parsed;
}

class MyPlanPrivacyProbeRunner {
  final MyPlanDnsLookupFn dnsLookup;
  final MyPlanDnsLookupByTypeFn? dnsLookupByType;
  final MyPlanLocalIpv6AddressesFn localIpv6Addresses;
  final MyPlanUdpStunExchangeFn udpExchange;
  final MyPlanDnsLeakApiCheckFn? dnsLeakApiCheck;
  final DateTime Function() now;
  final Uint8List Function() transactionIdGenerator;
  final Duration timeout;
  final String domesticStunHost;
  final List<String> domesticStunFallbackHosts;
  final String overseasStunHost;
  final List<StunServerEndpoint>? overseasIpv4Endpoints;
  final List<StunServerEndpoint>? overseasIpv6Endpoints;
  final int stunPort;
  final List<String> dnsCheckDomains;

  const MyPlanPrivacyProbeRunner({
    this.dnsLookup = defaultMyPlanDnsLookup,
    this.dnsLookupByType,
    this.localIpv6Addresses = defaultMyPlanLocalIpv6Addresses,
    this.udpExchange = defaultMyPlanUdpStunExchange,
    this.dnsLeakApiCheck,
    this.now = _defaultNowUtc,
    this.transactionIdGenerator = generateStunTransactionId,
    this.timeout = const Duration(seconds: 3),
    this.domesticStunHost = defaultDomesticStunHost,
    this.domesticStunFallbackHosts = defaultDomesticStunFallbackHosts,
    this.overseasStunHost = defaultOverseasStunHost,
    this.overseasIpv4Endpoints,
    this.overseasIpv6Endpoints,
    this.stunPort = defaultStunPort,
    this.dnsCheckDomains = defaultDnsCheckDomains,
  });

  static DateTime _defaultNowUtc() => DateTime.now().toUtc();

  bool get _isRealNetworkRuntime =>
      identical(dnsLookup, defaultMyPlanDnsLookup) &&
      dnsLookupByType == null &&
      identical(udpExchange, defaultMyPlanUdpStunExchange);

  bool get _useLiteralOverseasDefaults =>
      identical(dnsLookup, defaultMyPlanDnsLookup) &&
      dnsLookupByType == null &&
      overseasStunHost == defaultOverseasStunHost;

  List<String> get _domesticHostCandidates {
    final hosts = <String>[domesticStunHost];
    for (final host in domesticStunFallbackHosts) {
      if (host.isNotEmpty && !hosts.contains(host)) {
        hosts.add(host);
      }
    }
    return hosts;
  }

  Future<List<InternetAddress>> _lookupByFamily(
    String host,
    InternetAddressType type,
  ) async {
    final typedLookup = dnsLookupByType;
    if (typedLookup != null) {
      return typedLookup(host, type);
    }
    if (identical(dnsLookup, defaultMyPlanDnsLookup)) {
      return defaultMyPlanDnsLookupByType(host, type);
    }
    final all = await dnsLookup(host);
    return [
      for (final addr in all)
        if (addr.type == type) addr,
    ];
  }

  Future<LocalPrivacyProbeReport> runProbe({
    String stunPolicy = 'cn_direct_else_proxy',
    bool clientIpv6Enabled = false,
    MyPlanServerPrivacyAuditFn? runServerAudit,
  }) async {
    final normalizedPolicy = MyPlanSmartRouting.normalizeStunPolicy(stunPolicy);
    final domesticFuture = _probeDomesticIpv4Stun();
    final domesticIpv6Future = clientIpv6Enabled
        ? _probeDomesticIpv6Baseline()
        : Future<List<InternetAddress>>.value(const []);
    final localIpv6Future = clientIpv6Enabled
        ? localIpv6Addresses().catchError((_) => const <InternetAddress>[])
        : Future<List<InternetAddress>>.value(const []);
    final overseasFuture = _probeOverseasStunByFamily(
      label: 'overseas',
      addressType: InternetAddressType.IPv4,
      literalEndpoints:
          overseasIpv4Endpoints ??
          (_useLiteralOverseasDefaults
              ? defaultOverseasIpv4StunEndpoints
              : null),
    );
    final overseasIpv6Future = _probeOverseasStunByFamily(
      label: 'overseas_ipv6',
      addressType: InternetAddressType.IPv6,
      literalEndpoints:
          overseasIpv6Endpoints ??
          (_useLiteralOverseasDefaults
              ? defaultOverseasIpv6StunEndpoints
              : null),
    );
    final dnsFuture = checkOverseasDns(clientIpv6Enabled: clientIpv6Enabled);
    final effectiveDnsLeakApi =
        dnsLeakApiCheck ??
        (_isRealNetworkRuntime ? defaultMyPlanBashWsDnsLeakCheck : null);
    final dnsLeakApiFuture = effectiveDnsLeakApi != null
        ? Future.sync(() => effectiveDnsLeakApi(timeout)).then(
            (result) => result ?? _dnsWarning('未返回结果'),
            onError: (Object error) => _dnsWarning(_dnsFailure(error)),
          )
        : Future<DnsLeakApiCheckResult?>.value(null);
    final serverAuditFuture = runServerAudit != null
        ? runServerAudit().catchError((_) => null)
        : Future<MyPlanPrivacyAuditReport?>.value(null);

    final domesticRaw = await domesticFuture;
    final domesticIpv6Baseline = await domesticIpv6Future;
    final localInterfaceIpv6s = await localIpv6Future;
    final overseasRaw = await overseasFuture;
    final overseasIpv6Raw = await overseasIpv6Future;
    final localDnsCheck = await dnsFuture;
    final dnsLeakApi = await dnsLeakApiFuture;
    final dnsLeakCheck = _mergeDnsLeakApiResult(localDnsCheck, dnsLeakApi);
    final serverAudit = await serverAuditFuture;

    final localGlobalIpv6s = _mergeGlobalIpv6Baselines(
      localInterfaceIpv6s,
      domesticIpv6Baseline,
    );

    final evaluatedDomestic = _evaluateDomesticStun(domesticRaw);
    final evaluatedOverseas = _evaluateOverseasStun(
      overseasRaw,
      domesticMappedIp: evaluatedDomestic.mappedIp,
      stunPolicy: normalizedPolicy,
    );
    final evaluatedOverseasIpv6 = _evaluateOverseasIpv6Stun(
      overseasIpv6Raw,
      localGlobalIpv6s: localGlobalIpv6s,
      stunPolicy: normalizedPolicy,
      clientIpv6Enabled: clientIpv6Enabled,
    );

    final serverStatus = switch (serverAudit?.overallStatus) {
      'fail' => PrivacyProbeStatus.fail,
      'warn' => PrivacyProbeStatus.warn,
      _ => PrivacyProbeStatus.pass,
    };

    final overall = PrivacyProbeStatus.worst([
      evaluatedDomestic.status,
      evaluatedOverseas.status,
      evaluatedOverseasIpv6.status,
      dnsLeakCheck.status,
      if (serverAudit != null && serverAudit.hasReport) serverStatus,
    ]);

    final summary = _buildReportSummary(
      overall: overall,
      overseas: evaluatedOverseas,
      overseasIpv6: evaluatedOverseasIpv6,
      dns: dnsLeakCheck,
      serverAudit: serverAudit,
    );

    return LocalPrivacyProbeReport(
      status: overall,
      checkedAt: now().toUtc(),
      stunPolicy: normalizedPolicy,
      clientIpv6Enabled: clientIpv6Enabled,
      domesticStun: evaluatedDomestic,
      overseasStun: evaluatedOverseas,
      overseasIpv6Stun: evaluatedOverseasIpv6,
      dnsLeakCheck: dnsLeakCheck,
      serverAudit: serverAudit,
      summary: summary,
    );
  }

  List<InternetAddress> _mergeGlobalIpv6Baselines(
    List<InternetAddress> interfaceAddrs,
    List<InternetAddress> domesticStunAddrs,
  ) {
    final seen = <String>{};
    final out = <InternetAddress>[];
    for (final addr in [...interfaceAddrs, ...domesticStunAddrs]) {
      if (_isPublicUnicastIpv6(addr) && seen.add(addr.address)) {
        out.add(addr);
      }
    }
    return out;
  }

  Future<StunProbeResult> _probeDomesticIpv4Stun() async {
    final candidates = _domesticHostCandidates;
    StunProbeResult? lastResult;
    for (final host in candidates) {
      final result = await _probeSingleStun(
        label: 'domestic',
        host: host,
        port: stunPort,
        addressType: InternetAddressType.IPv4,
      );
      if (result.outcome == StunEndpointOutcome.reachable) {
        return result;
      }
      lastResult = result;
    }
    return lastResult ??
        StunProbeResult(
          label: 'domestic',
          host: domesticStunHost,
          port: stunPort,
          outcome: StunEndpointOutcome.dnsFailed,
          status: PrivacyProbeStatus.warn,
          summary: '未配置国内 STUN 对照节点',
        );
  }

  Future<List<InternetAddress>> _probeDomesticIpv6Baseline() async {
    final out = <InternetAddress>[];
    for (final host in _domesticHostCandidates) {
      final result = await _probeSingleStun(
        label: 'domestic_ipv6',
        host: host,
        port: stunPort,
        addressType: InternetAddressType.IPv6,
      );
      if (result.outcome == StunEndpointOutcome.reachable) {
        final addr = _tryParseIpv6(result.mappedIp);
        if (addr != null && _isPublicUnicastIpv6(addr)) {
          out.add(addr);
          break;
        }
      }
    }
    return out;
  }

  Future<StunProbeResult> _probeOverseasStunByFamily({
    required String label,
    required InternetAddressType addressType,
    List<StunServerEndpoint>? literalEndpoints,
  }) async {
    if (literalEndpoints != null && literalEndpoints.isNotEmpty) {
      StunProbeResult? lastResult;
      for (final endpoint in literalEndpoints) {
        final result = await _probeSingleStun(
          label: label,
          host: endpoint.host,
          port: endpoint.port,
          addressType: addressType,
        );
        if (result.outcome == StunEndpointOutcome.reachable) {
          return result;
        }
        lastResult = result;
      }
      return lastResult!;
    }
    return _probeSingleStun(
      label: label,
      host: overseasStunHost,
      port: stunPort,
      addressType: addressType,
    );
  }

  DnsLeakCheckResult _mergeDnsLeakApiResult(
    DnsLeakCheckResult local,
    DnsLeakApiCheckResult? api,
  ) {
    if (api == null) {
      return local;
    }
    final nextStatus = PrivacyProbeStatus.worst([local.status, api.status]);
    final nextSummary =
        api.status != PrivacyProbeStatus.pass &&
            local.status != PrivacyProbeStatus.fail
        ? api.summary
        : local.summary;
    return DnsLeakCheckResult(
      status: nextStatus,
      domainsChecked: local.domainsChecked,
      resolvedIpsByDomain: local.resolvedIpsByDomain,
      fakeIpDetected: local.fakeIpDetected,
      ipv4FakeIpDetected: local.ipv4FakeIpDetected,
      ipv6FakeIpDetected: local.ipv6FakeIpDetected,
      unexpectedIpv6Detected: local.unexpectedIpv6Detected,
      realPublicIpv4Detected: local.realPublicIpv4Detected,
      realPublicIpv6Detected: local.realPublicIpv6Detected,
      ipv4Summary: local.ipv4Summary,
      ipv6Summary: local.ipv6Summary,
      dnsLeakApi: api,
      summary: nextSummary,
    );
  }

  Future<StunProbeResult> _probeSingleStun({
    required String label,
    required String host,
    required int port,
    required InternetAddressType addressType,
  }) async {
    final literalAddr = InternetAddress.tryParse(host);
    late final List<InternetAddress> addresses;
    if (literalAddr != null && literalAddr.type == addressType) {
      addresses = [literalAddr];
    } else {
      try {
        addresses = await _lookupByFamily(host, addressType);
      } catch (_) {
        return StunProbeResult(
          label: label,
          host: host,
          port: port,
          outcome: StunEndpointOutcome.dnsFailed,
          status: PrivacyProbeStatus.warn,
          summary: addressType == InternetAddressType.IPv6
              ? 'IPv6 DNS 解析失败'
              : 'DNS 解析失败',
        );
      }
    }
    if (addresses.isEmpty) {
      return StunProbeResult(
        label: label,
        host: host,
        port: port,
        outcome: StunEndpointOutcome.dnsFailed,
        status: PrivacyProbeStatus.warn,
        summary: addressType == InternetAddressType.IPv6
            ? '未解析到可用 IPv6 地址'
            : '未解析到可用 IPv4 地址',
      );
    }
    final resolvedIps = List<String>.unmodifiable([
      for (final addr in addresses) addr.address,
    ]);
    final targetAddr = addresses.firstWhere(
      (addr) => addr.type == addressType,
      orElse: () => addresses.first,
    );
    final txnId = transactionIdGenerator();
    final reqPacket = buildStunBindingRequest(transactionId: txnId);
    final sw = Stopwatch()..start();
    final respBytes = await udpExchange(targetAddr, port, reqPacket, timeout);
    sw.stop();
    if (respBytes == null) {
      return StunProbeResult(
        label: label,
        host: host,
        port: port,
        resolvedIps: resolvedIps,
        outcome: StunEndpointOutcome.blocked,
        status: PrivacyProbeStatus.warn,
        latencyMs: sw.elapsedMilliseconds,
        summary: 'UDP STUN 请求已超时或被拦截',
      );
    }
    final endpoint = parseStunBindingResponse(
      respBytes,
      expectedTransactionId: txnId,
    );
    if (endpoint == null) {
      return StunProbeResult(
        label: label,
        host: host,
        port: port,
        resolvedIps: resolvedIps,
        outcome: StunEndpointOutcome.error,
        status: PrivacyProbeStatus.warn,
        latencyMs: sw.elapsedMilliseconds,
        summary: 'STUN 响应格式无效',
      );
    }
    if (endpoint.family != addressType) {
      final expectedName = addressType == InternetAddressType.IPv6
          ? 'IPv6'
          : 'IPv4';
      return StunProbeResult(
        label: label,
        host: host,
        port: port,
        resolvedIps: resolvedIps,
        outcome: StunEndpointOutcome.error,
        status: PrivacyProbeStatus.warn,
        mappedIp: endpoint.ip,
        mappedPort: endpoint.port,
        latencyMs: sw.elapsedMilliseconds,
        summary: 'STUN 响应地址族不匹配（期望 $expectedName，实际返回 ${endpoint.ip}）',
      );
    }
    return StunProbeResult(
      label: label,
      host: host,
      port: port,
      resolvedIps: resolvedIps,
      outcome: StunEndpointOutcome.reachable,
      status: PrivacyProbeStatus.pass,
      mappedIp: endpoint.ip,
      mappedPort: endpoint.port,
      latencyMs: sw.elapsedMilliseconds,
      summary: '返回映射地址 ${endpoint.ip}:${endpoint.port}',
    );
  }

  StunProbeResult _evaluateDomesticStun(StunProbeResult raw) {
    if (raw.outcome == StunEndpointOutcome.reachable) {
      final usedFallback = raw.host != domesticStunHost;
      return StunProbeResult(
        label: raw.label,
        host: raw.host,
        port: raw.port,
        resolvedIps: raw.resolvedIps,
        outcome: raw.outcome,
        status: PrivacyProbeStatus.pass,
        mappedIp: raw.mappedIp,
        mappedPort: raw.mappedPort,
        latencyMs: raw.latencyMs,
        summary: usedFallback
            ? '国内 STUN 可达（备用 ${raw.host}，参考 IP ${raw.mappedIp}）'
            : '国内 STUN 可达（公网参考 IP ${raw.mappedIp}）',
      );
    }
    return StunProbeResult(
      label: raw.label,
      host: raw.host,
      port: raw.port,
      resolvedIps: raw.resolvedIps,
      outcome: raw.outcome,
      status: PrivacyProbeStatus.warn,
      latencyMs: raw.latencyMs,
      summary: '当前网络无法连接国内 STUN 对照服务器，跳过本机 IPv4 同源比对',
    );
  }

  StunProbeResult _evaluateOverseasStun(
    StunProbeResult raw, {
    required String? domesticMappedIp,
    required String stunPolicy,
  }) {
    if (raw.outcome == StunEndpointOutcome.reachable) {
      final mapped = raw.mappedIp;
      if (domesticMappedIp != null &&
          mapped != null &&
          mapped == domesticMappedIp) {
        return StunProbeResult(
          label: raw.label,
          host: raw.host,
          port: raw.port,
          resolvedIps: raw.resolvedIps,
          outcome: raw.outcome,
          status: PrivacyProbeStatus.fail,
          mappedIp: mapped,
          mappedPort: raw.mappedPort,
          latencyMs: raw.latencyMs,
          summary: '检测到真实公网 IP 泄漏（海外 STUN 返回本机公网 IP $mapped）',
        );
      }
      if (stunPolicy == 'cn_direct_else_reject') {
        return StunProbeResult(
          label: raw.label,
          host: raw.host,
          port: raw.port,
          resolvedIps: raw.resolvedIps,
          outcome: raw.outcome,
          status: PrivacyProbeStatus.fail,
          mappedIp: mapped,
          mappedPort: raw.mappedPort,
          latencyMs: raw.latencyMs,
          summary: '策略为拦截海外 STUN，但仍收到响应（$mapped）',
        );
      }
      if (stunPolicy == 'direct_all') {
        return StunProbeResult(
          label: raw.label,
          host: raw.host,
          port: raw.port,
          resolvedIps: raw.resolvedIps,
          outcome: raw.outcome,
          status: PrivacyProbeStatus.warn,
          mappedIp: mapped,
          mappedPort: raw.mappedPort,
          latencyMs: raw.latencyMs,
          summary: '当前 STUN 策略为全部直连（direct_all），返回 $mapped',
        );
      }
      if (domesticMappedIp == null) {
        return StunProbeResult(
          label: raw.label,
          host: raw.host,
          port: raw.port,
          resolvedIps: raw.resolvedIps,
          outcome: raw.outcome,
          status: PrivacyProbeStatus.warn,
          mappedIp: mapped,
          mappedPort: raw.mappedPort,
          latencyMs: raw.latencyMs,
          summary: '海外 STUN 返回 $mapped（当前无法连接国内对照 STUN，请核实是否为代理出口）',
        );
      }
      return StunProbeResult(
        label: raw.label,
        host: raw.host,
        port: raw.port,
        resolvedIps: raw.resolvedIps,
        outcome: raw.outcome,
        status: PrivacyProbeStatus.pass,
        mappedIp: mapped,
        mappedPort: raw.mappedPort,
        latencyMs: raw.latencyMs,
        summary: '海外 STUN 已走代理出口（$mapped，与本机 IP 不同）',
      );
    }

    if (raw.outcome == StunEndpointOutcome.blocked) {
      if (stunPolicy == 'direct_all') {
        return StunProbeResult(
          label: raw.label,
          host: raw.host,
          port: raw.port,
          resolvedIps: raw.resolvedIps,
          outcome: raw.outcome,
          status: PrivacyProbeStatus.warn,
          latencyMs: raw.latencyMs,
          summary: '海外 STUN 请求超时，但策略仍为 direct_all',
        );
      }
      return StunProbeResult(
        label: raw.label,
        host: raw.host,
        port: raw.port,
        resolvedIps: raw.resolvedIps,
        outcome: raw.outcome,
        status: PrivacyProbeStatus.pass,
        latencyMs: raw.latencyMs,
        summary: stunPolicy == 'cn_direct_else_reject'
            ? '海外 IPv4 STUN 已被策略拦截，未发生 IP 泄漏'
            : '海外 IPv4 STUN 未收到回包（未发现直连泄漏，当前节点可能未转发 IPv4 UDP）',
      );
    }

    if (raw.outcome == StunEndpointOutcome.dnsFailed &&
        stunPolicy == 'cn_direct_else_reject') {
      return StunProbeResult(
        label: raw.label,
        host: raw.host,
        port: raw.port,
        resolvedIps: raw.resolvedIps,
        outcome: raw.outcome,
        status: PrivacyProbeStatus.pass,
        latencyMs: raw.latencyMs,
        summary: '海外 STUN 未直连放行',
      );
    }

    return StunProbeResult(
      label: raw.label,
      host: raw.host,
      port: raw.port,
      resolvedIps: raw.resolvedIps,
      outcome: raw.outcome,
      status: PrivacyProbeStatus.warn,
      latencyMs: raw.latencyMs,
      summary: '海外 STUN 检测未完成（${raw.summary}）',
    );
  }

  StunProbeResult _evaluateOverseasIpv6Stun(
    StunProbeResult raw, {
    required List<InternetAddress> localGlobalIpv6s,
    required String stunPolicy,
    required bool clientIpv6Enabled,
  }) {
    if (raw.outcome == StunEndpointOutcome.reachable) {
      final mapped = raw.mappedIp;
      final mappedAddr = _tryParseIpv6(mapped);
      final isPublic = mappedAddr != null && _isPublicUnicastIpv6(mappedAddr);

      if (!clientIpv6Enabled && isPublic) {
        return StunProbeResult(
          label: raw.label,
          host: raw.host,
          port: raw.port,
          resolvedIps: raw.resolvedIps,
          outcome: raw.outcome,
          status: PrivacyProbeStatus.fail,
          mappedIp: mapped,
          mappedPort: raw.mappedPort,
          latencyMs: raw.latencyMs,
          summary: '客户端 IPv6 已关闭，但海外 IPv6 STUN 仍返回公网地址 $mapped，存在 IPv6 泄漏',
        );
      }

      if (stunPolicy == 'cn_direct_else_reject') {
        return StunProbeResult(
          label: raw.label,
          host: raw.host,
          port: raw.port,
          resolvedIps: raw.resolvedIps,
          outcome: raw.outcome,
          status: PrivacyProbeStatus.fail,
          mappedIp: mapped,
          mappedPort: raw.mappedPort,
          latencyMs: raw.latencyMs,
          summary: '策略为拦截海外 STUN，但 IPv6 STUN 仍收到响应（$mapped）',
        );
      }

      if (clientIpv6Enabled && isPublic && localGlobalIpv6s.isNotEmpty) {
        final exactMatch = localGlobalIpv6s.any(
          (local) => _sameIpv6Bytes(local, mappedAddr),
        );
        final prefixMatch =
            exactMatch ||
            localGlobalIpv6s.any(
              (local) => sameIpv6Prefix64(local, mappedAddr),
            );
        if (prefixMatch) {
          return StunProbeResult(
            label: raw.label,
            host: raw.host,
            port: raw.port,
            resolvedIps: raw.resolvedIps,
            outcome: raw.outcome,
            status: PrivacyProbeStatus.fail,
            mappedIp: mapped,
            mappedPort: raw.mappedPort,
            latencyMs: raw.latencyMs,
            summary: exactMatch
                ? '检测到真实公网 IPv6 泄漏（海外 IPv6 STUN 返回本机公网 IPv6：$mapped）'
                : '检测到真实公网 IPv6 泄漏（海外 IPv6 STUN 与本机公网 IPv6 同前缀 /64：$mapped）',
          );
        }
        if (stunPolicy == 'direct_all') {
          return StunProbeResult(
            label: raw.label,
            host: raw.host,
            port: raw.port,
            resolvedIps: raw.resolvedIps,
            outcome: raw.outcome,
            status: PrivacyProbeStatus.warn,
            mappedIp: mapped,
            mappedPort: raw.mappedPort,
            latencyMs: raw.latencyMs,
            summary: '当前 STUN 策略为全部直连（direct_all），返回 $mapped',
          );
        }
        return StunProbeResult(
          label: raw.label,
          host: raw.host,
          port: raw.port,
          resolvedIps: raw.resolvedIps,
          outcome: raw.outcome,
          status: PrivacyProbeStatus.pass,
          mappedIp: mapped,
          mappedPort: raw.mappedPort,
          latencyMs: raw.latencyMs,
          summary: '海外 IPv6 STUN 已走代理出口（$mapped，与本机 /64 前缀不同）',
        );
      }

      if (stunPolicy == 'direct_all') {
        return StunProbeResult(
          label: raw.label,
          host: raw.host,
          port: raw.port,
          resolvedIps: raw.resolvedIps,
          outcome: raw.outcome,
          status: PrivacyProbeStatus.warn,
          mappedIp: mapped,
          mappedPort: raw.mappedPort,
          latencyMs: raw.latencyMs,
          summary: '当前 STUN 策略为全部直连（direct_all），返回 $mapped',
        );
      }

      if (isPublic && localGlobalIpv6s.isEmpty) {
        return StunProbeResult(
          label: raw.label,
          host: raw.host,
          port: raw.port,
          resolvedIps: raw.resolvedIps,
          outcome: raw.outcome,
          status: PrivacyProbeStatus.warn,
          mappedIp: mapped,
          mappedPort: raw.mappedPort,
          latencyMs: raw.latencyMs,
          summary: '海外 IPv6 STUN 返回 $mapped（缺少本机 IPv6 对照，请核实是否为代理出口）',
        );
      }

      return StunProbeResult(
        label: raw.label,
        host: raw.host,
        port: raw.port,
        resolvedIps: raw.resolvedIps,
        outcome: raw.outcome,
        status: PrivacyProbeStatus.pass,
        mappedIp: mapped,
        mappedPort: raw.mappedPort,
        latencyMs: raw.latencyMs,
        summary: '海外 IPv6 STUN 未返回真实公网地址（$mapped）',
      );
    }

    if (raw.outcome == StunEndpointOutcome.blocked) {
      if (stunPolicy == 'direct_all') {
        return StunProbeResult(
          label: raw.label,
          host: raw.host,
          port: raw.port,
          resolvedIps: raw.resolvedIps,
          outcome: raw.outcome,
          status: PrivacyProbeStatus.warn,
          latencyMs: raw.latencyMs,
          summary: '海外 IPv6 STUN 请求超时，但策略仍为 direct_all',
        );
      }
      return StunProbeResult(
        label: raw.label,
        host: raw.host,
        port: raw.port,
        resolvedIps: raw.resolvedIps,
        outcome: raw.outcome,
        status: PrivacyProbeStatus.pass,
        latencyMs: raw.latencyMs,
        summary: stunPolicy == 'cn_direct_else_reject'
            ? '海外 IPv6 STUN 已被策略拦截，未发生 IPv6 泄漏'
            : (!clientIpv6Enabled
                  ? '客户端 IPv6 已关闭，海外 IPv6 STUN 已阻断，未发现 IPv6 泄漏'
                  : '海外 IPv6 STUN 未收到回包（未发现直连泄漏，当前节点可能未转发 IPv6 UDP）'),
      );
    }

    if (raw.outcome == StunEndpointOutcome.dnsFailed) {
      if (stunPolicy == 'direct_all') {
        return StunProbeResult(
          label: raw.label,
          host: raw.host,
          port: raw.port,
          resolvedIps: raw.resolvedIps,
          outcome: raw.outcome,
          status: PrivacyProbeStatus.warn,
          latencyMs: raw.latencyMs,
          summary: '海外 IPv6 STUN 未解析到 IPv6 地址（当前策略为 direct_all）',
        );
      }
      return StunProbeResult(
        label: raw.label,
        host: raw.host,
        port: raw.port,
        resolvedIps: raw.resolvedIps,
        outcome: raw.outcome,
        status: PrivacyProbeStatus.pass,
        latencyMs: raw.latencyMs,
        summary: !clientIpv6Enabled
            ? '客户端 IPv6 已关闭，未解析到海外 IPv6 STUN 地址'
            : '未解析到可用海外 IPv6 STUN 地址，未发现 IPv6 泄漏',
      );
    }

    return StunProbeResult(
      label: raw.label,
      host: raw.host,
      port: raw.port,
      resolvedIps: raw.resolvedIps,
      outcome: raw.outcome,
      status: PrivacyProbeStatus.warn,
      latencyMs: raw.latencyMs,
      summary: '海外 IPv6 STUN 检测未完成（${raw.summary}）',
    );
  }

  Future<DnsLeakCheckResult> checkOverseasDns({
    required bool clientIpv6Enabled,
  }) async {
    final resolvedMap = <String, List<String>>{};
    var ipv4FakeIpSeen = false;
    var ipv6FakeIpSeen = false;
    var unexpectedIpv6 = false;
    var realPublicIpv4 = false;
    var realPublicIpv6 = false;
    var v4Loopback = false;
    var v6Loopback = false;
    var v4ResolvedDomains = 0;
    var allFailedDomains = 0;

    final useTypedLookup =
        dnsLookupByType != null || identical(dnsLookup, defaultMyPlanDnsLookup);

    for (final domain in dnsCheckDomains) {
      final v4Addrs = <InternetAddress>[];
      final v6Addrs = <InternetAddress>[];
      var v4Ok = false;
      var v6Ok = false;

      if (useTypedLookup) {
        try {
          final res = await _lookupByFamily(domain, InternetAddressType.IPv4);
          v4Addrs.addAll(res);
          v4Ok = res.isNotEmpty;
        } catch (_) {
          v4Ok = false;
        }
        try {
          final res = await _lookupByFamily(domain, InternetAddressType.IPv6);
          v6Addrs.addAll(res);
          v6Ok = res.isNotEmpty;
        } catch (_) {
          v6Ok = false;
        }
      } else {
        try {
          final all = await dnsLookup(domain);
          for (final addr in all) {
            if (addr.type == InternetAddressType.IPv4) {
              v4Addrs.add(addr);
            } else if (addr.type == InternetAddressType.IPv6) {
              v6Addrs.add(addr);
            }
          }
          v4Ok = v4Addrs.isNotEmpty;
          v6Ok = v6Addrs.isNotEmpty;
        } catch (_) {
          v4Ok = false;
          v6Ok = false;
        }
      }

      if (!v4Ok && !v6Ok) {
        allFailedDomains++;
        resolvedMap[domain] = const [];
        continue;
      }

      if (v4Ok) {
        v4ResolvedDomains++;
      }

      final seenIps = <String>{};
      final combinedIps = <String>[];
      for (final addr in [...v4Addrs, ...v6Addrs]) {
        if (seenIps.add(addr.address)) {
          combinedIps.add(addr.address);
        }
      }
      resolvedMap[domain] = List.unmodifiable(combinedIps);

      for (final addr in v4Addrs) {
        if (_isLoopbackOrUnspecified(addr)) {
          v4Loopback = true;
        } else if (isMihomoFakeIpV4(addr)) {
          ipv4FakeIpSeen = true;
        } else {
          realPublicIpv4 = true;
        }
      }

      for (final addr in v6Addrs) {
        if (addr.isLoopback) {
          v6Loopback = true;
        } else if (_isLoopbackOrUnspecified(addr)) {
          // Unspecified :: is commonly used to sinkhole AAAA queries safely.
          if (clientIpv6Enabled) {
            v6Loopback = true;
          }
        } else if (isMihomoFakeIpV6(addr)) {
          ipv6FakeIpSeen = true;
        } else if (_isPublicUnicastIpv6(addr)) {
          realPublicIpv6 = true;
          if (!clientIpv6Enabled) {
            unexpectedIpv6 = true;
          }
        }
      }
    }

    final fakeIpSeen = ipv4FakeIpSeen || ipv6FakeIpSeen;
    final ipv4Summary = _buildDnsIpv4Summary(
      totalDomains: dnsCheckDomains.length,
      v4ResolvedDomains: v4ResolvedDomains,
      ipv4FakeIpDetected: ipv4FakeIpSeen,
      realPublicIpv4Detected: realPublicIpv4,
      v4Loopback: v4Loopback,
    );
    final ipv6Summary = _buildDnsIpv6Summary(
      clientIpv6Enabled: clientIpv6Enabled,
      ipv6FakeIpDetected: ipv6FakeIpSeen,
      realPublicIpv6Detected: realPublicIpv6,
      unexpectedIpv6Detected: unexpectedIpv6,
      v6Loopback: v6Loopback,
    );

    DnsLeakCheckResult makeResult(PrivacyProbeStatus status, String summary) {
      return DnsLeakCheckResult(
        status: status,
        domainsChecked: List.unmodifiable(dnsCheckDomains),
        resolvedIpsByDomain: Map.unmodifiable(resolvedMap),
        fakeIpDetected: fakeIpSeen,
        ipv4FakeIpDetected: ipv4FakeIpSeen,
        ipv6FakeIpDetected: ipv6FakeIpSeen,
        unexpectedIpv6Detected: unexpectedIpv6,
        realPublicIpv4Detected: realPublicIpv4,
        realPublicIpv6Detected: realPublicIpv6,
        ipv4Summary: ipv4Summary,
        ipv6Summary: ipv6Summary,
        summary: summary,
      );
    }

    if (unexpectedIpv6) {
      return makeResult(
        PrivacyProbeStatus.fail,
        '已关闭 IPv6，海外域名仍返回公网 AAAA 地址',
      );
    }
    if (clientIpv6Enabled && realPublicIpv6) {
      return makeResult(
        PrivacyProbeStatus.warn,
        '检测到海外域名 AAAA 绕过 Fake-IPv6 返回真实公网 IPv6，请核对 Fake-IPv6 配置',
      );
    }
    if (v4Loopback || v6Loopback) {
      return makeResult(
        PrivacyProbeStatus.warn,
        '部分海外域名解析到回环或无效地址，可能受到本地 DNS 污染或拦截',
      );
    }
    if (allFailedDomains == dnsCheckDomains.length) {
      return makeResult(
        PrivacyProbeStatus.warn,
        '海外域名本地 DNS 探针均未能解析（可能处于离线或无路由状态）',
      );
    }
    if (realPublicIpv4) {
      return makeResult(
        PrivacyProbeStatus.warn,
        '检测到海外域名直接返回真实 IP（未使用 Fake-IP 接管，请确认当前代理内核已开启）',
      );
    }
    if (clientIpv6Enabled &&
        ipv6FakeIpSeen &&
        ipv4FakeIpSeen &&
        v4ResolvedDomains == dnsCheckDomains.length) {
      return makeResult(
        PrivacyProbeStatus.pass,
        'IPv4 命中 Fake-IP、IPv6 命中 Fake-IPv6（fc00::/7）',
      );
    }
    if (clientIpv6Enabled &&
        ipv6FakeIpSeen &&
        !realPublicIpv4 &&
        v4ResolvedDomains == 0 &&
        allFailedDomains == 0) {
      return makeResult(
        PrivacyProbeStatus.pass,
        '海外域名 AAAA 均命中 Fake-IPv6（fc00::/7）',
      );
    }
    if (ipv4FakeIpSeen &&
        !realPublicIpv4 &&
        v4ResolvedDomains == dnsCheckDomains.length) {
      return makeResult(
        PrivacyProbeStatus.pass,
        clientIpv6Enabled
            ? 'IPv4 命中 Fake-IP（198.18.0.0/15），未返回真实公网 AAAA'
            : '海外域名均命中 Fake-IP 接管（198.18.0.0/15）',
      );
    }
    return makeResult(PrivacyProbeStatus.warn, '部分海外域名解析未完成，建议核对服务端防泄漏审计');
  }

  String _buildDnsIpv4Summary({
    required int totalDomains,
    required int v4ResolvedDomains,
    required bool ipv4FakeIpDetected,
    required bool realPublicIpv4Detected,
    required bool v4Loopback,
  }) {
    if (realPublicIpv4Detected) {
      return 'IPv4 A：返回真实公网 IP（绕过 Fake-IP）';
    }
    if (v4Loopback) {
      return 'IPv4 A：返回回环或无效地址';
    }
    if (ipv4FakeIpDetected && v4ResolvedDomains == totalDomains) {
      return 'IPv4 A：全部命中 Fake-IP（198.18.0.0/15）';
    }
    if (ipv4FakeIpDetected) {
      return 'IPv4 A：部分命中 Fake-IP';
    }
    if (v4ResolvedDomains == 0) {
      return 'IPv4 A：未解析到地址';
    }
    return 'IPv4 A：部分域名未解析';
  }

  String _buildDnsIpv6Summary({
    required bool clientIpv6Enabled,
    required bool ipv6FakeIpDetected,
    required bool realPublicIpv6Detected,
    required bool unexpectedIpv6Detected,
    required bool v6Loopback,
  }) {
    if (!clientIpv6Enabled) {
      if (unexpectedIpv6Detected) {
        return 'IPv6 AAAA：已关闭 IPv6，仍返回公网地址';
      }
      if (v6Loopback) {
        return 'IPv6 AAAA：返回回环地址';
      }
      return 'IPv6 AAAA：无公网地址（已隔离）';
    }
    if (realPublicIpv6Detected) {
      return 'IPv6 AAAA：AAAA 绕过 Fake-IPv6 返回真实公网地址';
    }
    if (ipv6FakeIpDetected) {
      return 'IPv6 AAAA：命中 Fake-IPv6（fc00::/7）';
    }
    if (v6Loopback) {
      return 'IPv6 AAAA：返回回环地址';
    }
    return 'IPv6 AAAA：未返回地址';
  }

  String _buildReportSummary({
    required PrivacyProbeStatus overall,
    required StunProbeResult overseas,
    StunProbeResult? overseasIpv6,
    required DnsLeakCheckResult dns,
    required MyPlanPrivacyAuditReport? serverAudit,
  }) {
    if (overall == PrivacyProbeStatus.fail) {
      if (overseas.status == PrivacyProbeStatus.fail) {
        return overseas.summary;
      }
      if (overseasIpv6 != null &&
          overseasIpv6.status == PrivacyProbeStatus.fail) {
        return overseasIpv6.summary;
      }
      if (dns.status == PrivacyProbeStatus.fail) {
        return dns.summary;
      }
      return '服务端隐私配置审计发现高风险项，请检查明细';
    }
    if (overall == PrivacyProbeStatus.warn) {
      if (overseas.status == PrivacyProbeStatus.warn) {
        return overseas.summary;
      }
      if (overseasIpv6 != null &&
          overseasIpv6.status == PrivacyProbeStatus.warn) {
        return overseasIpv6.summary;
      }
      if (dns.status == PrivacyProbeStatus.warn) {
        return dns.summary;
      }
      if (serverAudit != null && serverAudit.overallStatus == 'warn') {
        return '云端隐私策略存在告警项，建议切回更严格的 STUN/GeoIP 策略';
      }
      return '存在告警项，建议检查明细';
    }
    return '本地双栈 DNS 与 UDP STUN 隐私检测均通过';
  }
}

class MyPlanPrivacyProbeCache {
  MyPlanPrivacyProbeCache._();

  static final MyPlanPrivacyProbeCache instance = MyPlanPrivacyProbeCache._();

  final Map<String, LocalPrivacyProbeReport> _memory = {};

  static String _prefsKey(String scopeKey) =>
      'my_plan_privacy_probe_v1_$scopeKey';

  LocalPrivacyProbeReport? getMemory(String scopeKey) => _memory[scopeKey];

  Future<LocalPrivacyProbeReport?> load(String scopeKey) async {
    if (_memory[scopeKey] case final hit?) {
      return hit;
    }
    try {
      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getString(_prefsKey(scopeKey));
      if (raw == null || raw.isEmpty) {
        return null;
      }
      final decoded = jsonDecode(raw);
      if (decoded is Map) {
        final report = LocalPrivacyProbeReport.fromJson(
          Map<String, Object?>.from(decoded),
        );
        _memory[scopeKey] = report;
        return report;
      }
    } catch (_) {
      // Best-effort persistence in constrained/test environments.
    }
    return null;
  }

  Future<void> save(String scopeKey, LocalPrivacyProbeReport report) async {
    _memory[scopeKey] = report;
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(_prefsKey(scopeKey), jsonEncode(report.toJson()));
    } catch (_) {
      // Best-effort persistence in constrained/test environments.
    }
  }

  void clearMemory() {
    _memory.clear();
  }
}
