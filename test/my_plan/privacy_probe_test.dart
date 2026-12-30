import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:fl_clash/models/clash_config.dart' show PatchClashConfig;
import 'package:fl_clash/providers/providers.dart'
    show patchClashConfigProvider;
import 'package:fl_clash/my_plan/api.dart';
import 'package:fl_clash/my_plan/models.dart';
import 'package:fl_clash/my_plan/plan_sections.dart';
import 'package:fl_clash/my_plan/privacy_probe.dart';
import 'package:fl_clash/my_plan/privacy_schedule.dart';
import 'package:fl_clash/my_plan/routing_sheets.dart';
import 'package:fl_clash/my_plan/state.dart';
import 'package:fl_clash/ui/ui.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../helpers/test_app.dart';

Uint8List _buildStunResponse({
  required Uint8List txnId,
  int msgType = stunMessageTypeBindingResponse,
  int magicCookie = stunMagicCookie,
  List<({int type, Uint8List value})> attributes = const [],
}) {
  var attrBytesLen = 0;
  for (final attr in attributes) {
    final padded = (attr.value.length + 3) & ~3;
    attrBytesLen += 4 + padded;
  }
  final packet = Uint8List(stunHeaderSize + attrBytesLen);
  final bd = ByteData.sublistView(packet);
  bd.setUint16(0, msgType, Endian.big);
  bd.setUint16(2, attrBytesLen, Endian.big);
  bd.setUint32(4, magicCookie, Endian.big);
  packet.setRange(8, stunHeaderSize, txnId);

  var offset = stunHeaderSize;
  for (final attr in attributes) {
    bd.setUint16(offset, attr.type, Endian.big);
    bd.setUint16(offset + 2, attr.value.length, Endian.big);
    packet.setRange(offset + 4, offset + 4 + attr.value.length, attr.value);
    offset += 4 + ((attr.value.length + 3) & ~3);
  }
  return packet;
}

Uint8List _encodeXorMappedIpv4(InternetAddress ip, int port) {
  final out = Uint8List(8);
  final bd = ByteData.sublistView(out);
  out[0] = 0x00;
  out[1] = 0x01;
  bd.setUint16(2, port ^ (stunMagicCookie >> 16), Endian.big);
  const cookie = <int>[0x21, 0x12, 0xA4, 0x42];
  for (var i = 0; i < 4; i++) {
    out[4 + i] = ip.rawAddress[i] ^ cookie[i];
  }
  return out;
}

Uint8List _encodeXorMappedIpv6(InternetAddress ip, int port, Uint8List txnId) {
  final out = Uint8List(20);
  final bd = ByteData.sublistView(out);
  out[0] = 0x00;
  out[1] = 0x02;
  bd.setUint16(2, port ^ (stunMagicCookie >> 16), Endian.big);
  const cookie = <int>[0x21, 0x12, 0xA4, 0x42];
  for (var i = 0; i < 16; i++) {
    final keyByte = i < 4 ? cookie[i] : txnId[i - 4];
    out[4 + i] = ip.rawAddress[i] ^ keyByte;
  }
  return out;
}

Uint8List _encodeMappedIpv4(InternetAddress ip, int port) {
  final out = Uint8List(8);
  final bd = ByteData.sublistView(out);
  out[0] = 0x00;
  out[1] = 0x01;
  bd.setUint16(2, port, Endian.big);
  out.setRange(4, 8, ip.rawAddress);
  return out;
}

class _ProbeFakeRepo implements MyPlanRepository {
  final savedRoutings = <MyPlanSmartRouting>[];
  var auditCalls = 0;
  var auditStatus = 'pass';

  @override
  Future<MyPlanSmartRouting> saveSmartRouting(
    MyPlanSession session,
    MyPlanSmartRouting routing, {
    CancelToken? cancelToken,
  }) async {
    savedRoutings.add(routing);
    return routing;
  }

  @override
  Future<MyPlanPrivacyAuditReport> runPrivacyAudit(
    MyPlanSession session, {
    CancelToken? cancelToken,
  }) async {
    auditCalls++;
    return MyPlanPrivacyAuditReport(
      id: 'pa_$auditCalls',
      hasReport: true,
      overallStatus: auditStatus,
      checkedAt: '2026-12-02T10:00:00Z',
      intervalHours: 24,
      hostedRulesReady: true,
      clientIpv6Enabled: false,
      stunPolicy: 'cn_direct_else_proxy',
      cnGeoipMode: 'standard',
      nodeCount: 2,
      checks: [
        if (auditStatus == 'fail')
          const MyPlanPrivacyAuditCheck(
            id: 'ai_fail_closed',
            title: 'AI 策略',
            status: 'fail',
            summary: 'AI-Others 缺少 REJECT',
          ),
        const MyPlanPrivacyAuditCheck(
          id: 'dns_leak_guard',
          title: 'DNS 防泄漏',
          status: 'pass',
          summary: 'OK',
        ),
      ],
    );
  }

  @override
  Future<MyPlanPrivacyAuditReport> latestPrivacyAudit(
    MyPlanSession session, {
    CancelToken? cancelToken,
  }) async => const MyPlanPrivacyAuditReport();

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues(const {});
    MyPlanPrivacyProbeCache.instance.clearMemory();
  });

  group('RFC 5389 STUN packet encoding and decoding', () {
    test(
      'builds valid 20-byte Binding Request with magic cookie and txnId',
      () {
        final txnId = Uint8List.fromList(List.generate(12, (i) => i + 1));
        final packet = buildStunBindingRequest(transactionId: txnId);
        expect(packet.length, 20);
        final bd = ByteData.sublistView(packet);
        expect(bd.getUint16(0, Endian.big), 0x0001);
        expect(bd.getUint16(2, Endian.big), 0x0000);
        expect(bd.getUint32(4, Endian.big), 0x2112A442);
        expect(packet.sublist(8, 20), txnId);

        expect(
          () => buildStunBindingRequest(transactionId: Uint8List(4)),
          throwsArgumentError,
        );
      },
    );

    test(
      'decodes IPv4 and IPv6 XOR-MAPPED-ADDRESS and falls back to MAPPED-ADDRESS',
      () {
        final txnId = Uint8List.fromList([
          0x10,
          0x22,
          0x33,
          0x44,
          0x55,
          0x66,
          0x77,
          0x88,
          0x99,
          0xAA,
          0xBB,
          0xCC,
        ]);

        final ipv4Resp = _buildStunResponse(
          txnId: txnId,
          attributes: [
            (
              type: stunAttrMappedAddress,
              value: _encodeMappedIpv4(InternetAddress('198.51.100.1'), 12345),
            ),
            (
              type: stunAttrXorMappedAddress,
              value: _encodeXorMappedIpv4(
                InternetAddress('203.0.113.42'),
                54321,
              ),
            ),
          ],
        );
        final parsedV4 = parseStunBindingResponse(
          ipv4Resp,
          expectedTransactionId: txnId,
        );
        expect(parsedV4, isNotNull);
        expect(parsedV4!.ip, '203.0.113.42');
        expect(parsedV4.port, 54321);
        expect(parsedV4.family, InternetAddressType.IPv4);
        expect(parsedV4.isXorMapped, isTrue);

        final v6Addr = InternetAddress('2001:db8:85a3::8a2e:370:7334');
        final ipv6Resp = _buildStunResponse(
          txnId: txnId,
          attributes: [
            (
              type: stunAttrXorMappedAddress,
              value: _encodeXorMappedIpv6(v6Addr, 48879, txnId),
            ),
          ],
        );
        final parsedV6 = parseStunBindingResponse(
          ipv6Resp,
          expectedTransactionId: txnId,
        );
        expect(parsedV6, isNotNull);
        expect(parsedV6!.ip, v6Addr.address);
        expect(parsedV6.port, 48879);
        expect(parsedV6.family, InternetAddressType.IPv6);
        expect(parsedV6.isXorMapped, isTrue);

        final mappedOnlyResp = _buildStunResponse(
          txnId: txnId,
          attributes: [
            (
              type: stunAttrMappedAddress,
              value: _encodeMappedIpv4(InternetAddress('192.0.2.9'), 34780),
            ),
          ],
        );
        final parsedMapped = parseStunBindingResponse(
          mappedOnlyResp,
          expectedTransactionId: txnId,
        );
        expect(parsedMapped?.ip, '192.0.2.9');
        expect(parsedMapped?.port, 34780);
        expect(parsedMapped?.isXorMapped, isFalse);

        // Rejects mismatched transaction ID or bad cookie or error msg type.
        expect(
          parseStunBindingResponse(
            ipv4Resp,
            expectedTransactionId: Uint8List(12),
          ),
          isNull,
        );
        expect(
          parseStunBindingResponse(
            _buildStunResponse(txnId: txnId, magicCookie: 0x11223344),
            expectedTransactionId: txnId,
          ),
          isNull,
        );
        expect(
          parseStunBindingResponse(
            _buildStunResponse(txnId: txnId, msgType: 0x0111),
            expectedTransactionId: txnId,
          ),
          isNull,
        );
      },
    );
  });

  group('Local DNS & UDP STUN probe evaluation', () {
    final fixedTxn = Uint8List.fromList(List.filled(12, 0x5A));

    test(
      'reports pass when domestic WAN IP differs from proxy STUN IP and DNS uses Fake-IP',
      () async {
        final runner = MyPlanPrivacyProbeRunner(
          transactionIdGenerator: () => fixedTxn,
          now: () => DateTime.utc(2026, 12, 2, 12, 0),
          dnsLookup: (host) async {
            if (host == defaultDomesticStunHost) {
              return [InternetAddress('192.0.2.101')];
            }
            return [InternetAddress('198.18.0.10')];
          },
          udpExchange: (addr, port, req, _) async {
            expect(port, defaultStunPort);
            final txn = req.sublist(8, 20);
            if (addr.address == '192.0.2.101') {
              return _buildStunResponse(
                txnId: txn,
                attributes: [
                  (
                    type: stunAttrXorMappedAddress,
                    value: _encodeXorMappedIpv4(
                      InternetAddress('203.0.113.9'),
                      40001,
                    ),
                  ),
                ],
              );
            }
            return _buildStunResponse(
              txnId: txn,
              attributes: [
                (
                  type: stunAttrXorMappedAddress,
                  value: _encodeXorMappedIpv4(
                    InternetAddress('198.51.100.77'),
                    50002,
                  ),
                ),
              ],
            );
          },
        );

        final report = await runner.runProbe(
          stunPolicy: 'cn_direct_else_proxy',
          clientIpv6Enabled: false,
        );
        expect(report.status, PrivacyProbeStatus.pass);
        expect(report.domesticStun.mappedIp, '203.0.113.9');
        expect(report.overseasStun.mappedIp, '198.51.100.77');
        expect(report.overseasStun.status, PrivacyProbeStatus.pass);
        expect(report.dnsLeakCheck.fakeIpDetected, isTrue);
        expect(report.dnsLeakCheck.status, PrivacyProbeStatus.pass);
      },
    );

    test(
      'reports fail when overseas STUN leaks same domestic public IP',
      () async {
        final runner = MyPlanPrivacyProbeRunner(
          transactionIdGenerator: () => fixedTxn,
          dnsLookup: (host) async {
            if (host == defaultDomesticStunHost) {
              return [InternetAddress('192.0.2.101')];
            }
            if (host == defaultOverseasStunHost) {
              return [InternetAddress('162.159.207.0')];
            }
            return [InternetAddress('198.18.0.12')];
          },
          udpExchange: (addr, port, req, _) async {
            final txn = req.sublist(8, 20);
            return _buildStunResponse(
              txnId: txn,
              attributes: [
                (
                  type: stunAttrXorMappedAddress,
                  value: _encodeXorMappedIpv4(
                    InternetAddress('203.0.113.9'),
                    41111,
                  ),
                ),
              ],
            );
          },
        );

        final report = await runner.runProbe(
          stunPolicy: 'cn_direct_else_proxy',
          clientIpv6Enabled: false,
        );
        expect(report.status, PrivacyProbeStatus.fail);
        expect(report.overseasStun.status, PrivacyProbeStatus.fail);
        expect(report.overseasStun.summary, contains('203.0.113.9'));
      },
    );

    test(
      'distinguishes blocked vs reachable under cn_direct_else_reject and direct_all',
      () async {
        final blockedRunner = MyPlanPrivacyProbeRunner(
          transactionIdGenerator: () => fixedTxn,
          dnsLookup: (host) async => [InternetAddress('198.18.0.15')],
          udpExchange: (addr, port, req, _) async {
            if (addr.address == '198.18.0.15' && port == defaultStunPort) {
              // Simulate domestic reachable and overseas blocked if distinguished by call order
            }
            return null;
          },
        );
        final blockedReport = await blockedRunner.runProbe(
          stunPolicy: 'cn_direct_else_reject',
        );
        expect(blockedReport.overseasStun.outcome, StunEndpointOutcome.blocked);
        expect(blockedReport.overseasStun.status, PrivacyProbeStatus.pass);

        final directAllReport = await blockedRunner.runProbe(
          stunPolicy: 'direct_all',
        );
        expect(directAllReport.overseasStun.status, PrivacyProbeStatus.warn);

        // Reachable overseas STUN under cn_direct_else_reject is a policy violation (fail).
        final rejectBypassRunner = MyPlanPrivacyProbeRunner(
          transactionIdGenerator: () => fixedTxn,
          dnsLookup: (host) async => [InternetAddress('198.18.0.15')],
          udpExchange: (addr, port, req, _) async => _buildStunResponse(
            txnId: req.sublist(8, 20),
            attributes: [
              (
                type: stunAttrXorMappedAddress,
                value: _encodeXorMappedIpv4(
                  InternetAddress('198.51.100.88'),
                  3478,
                ),
              ),
            ],
          ),
        );
        final rejectViolation = await rejectBypassRunner.runProbe(
          stunPolicy: 'cn_direct_else_reject',
        );
        expect(rejectViolation.status, PrivacyProbeStatus.fail);
        expect(rejectViolation.overseasStun.status, PrivacyProbeStatus.fail);
      },
    );

    test(
      'detects unexpected public IPv6 DNS response when clientIpv6Enabled is false',
      () async {
        final runner = MyPlanPrivacyProbeRunner(
          transactionIdGenerator: () => fixedTxn,
          dnsLookup: (host) async {
            if (host == 'www.google.com') {
              return [InternetAddress('2607:f8b0:4005:80b::2004')];
            }
            return [InternetAddress('198.18.0.22')];
          },
          udpExchange: (_, _, _, _) async => null,
        );

        final report = await runner.runProbe(
          stunPolicy: 'cn_direct_else_reject',
          clientIpv6Enabled: false,
        );
        expect(report.dnsLeakCheck.unexpectedIpv6Detected, isTrue);
        expect(report.dnsLeakCheck.status, PrivacyProbeStatus.fail);
        expect(report.status, PrivacyProbeStatus.fail);
      },
    );

    test(
      'falls back to secondary domestic STUN host when primary fails',
      () async {
        final runner = MyPlanPrivacyProbeRunner(
          transactionIdGenerator: () => fixedTxn,
          dnsLookupByType: (host, type) async {
            if (type != InternetAddressType.IPv4) {
              return const [];
            }
            if (host == defaultDomesticStunHost) {
              throw const SocketException('primary unreachable');
            }
            if (host == 'stun.chat.bilibili.com') {
              return [InternetAddress('192.0.2.102')];
            }
            if (host == defaultOverseasStunHost) {
              return [InternetAddress('192.0.2.200')];
            }
            return [InternetAddress('198.18.0.30')];
          },
          udpExchange: (addr, port, req, _) async {
            final txn = req.sublist(8, 20);
            final ip = addr.address == '192.0.2.102'
                ? '203.0.113.9'
                : '198.51.100.77';
            return _buildStunResponse(
              txnId: txn,
              attributes: [
                (
                  type: stunAttrXorMappedAddress,
                  value: _encodeXorMappedIpv4(InternetAddress(ip), 3478),
                ),
              ],
            );
          },
        );

        final report = await runner.runProbe(
          stunPolicy: 'cn_direct_else_proxy',
          clientIpv6Enabled: false,
        );
        expect(report.domesticStun.outcome, StunEndpointOutcome.reachable);
        expect(report.domesticStun.host, 'stun.chat.bilibili.com');
        expect(report.domesticStun.mappedIp, '203.0.113.9');
        expect(report.domesticStun.status, PrivacyProbeStatus.pass);
        expect(report.domesticStun.summary, contains('stun.chat.bilibili.com'));
        expect(report.overseasStun.status, PrivacyProbeStatus.pass);
        expect(report.status, PrivacyProbeStatus.pass);
      },
    );

    test(
      'handles unreachable domestic STUN gracefully while still flagging direct_all',
      () async {
        final runner = MyPlanPrivacyProbeRunner(
          transactionIdGenerator: () => fixedTxn,
          dnsLookupByType: (host, type) async {
            if (type != InternetAddressType.IPv4) {
              return const [];
            }
            if (host == defaultDomesticStunHost ||
                defaultDomesticStunFallbackHosts.contains(host)) {
              return const [];
            }
            if (host == defaultOverseasStunHost) {
              return [InternetAddress('192.0.2.200')];
            }
            return [InternetAddress('198.18.0.31')];
          },
          udpExchange: (addr, port, req, _) async => _buildStunResponse(
            txnId: req.sublist(8, 20),
            attributes: [
              (
                type: stunAttrXorMappedAddress,
                value: _encodeXorMappedIpv4(
                  InternetAddress('198.51.100.77'),
                  3478,
                ),
              ),
            ],
          ),
        );

        final proxyReport = await runner.runProbe(
          stunPolicy: 'cn_direct_else_proxy',
          clientIpv6Enabled: false,
        );
        expect(proxyReport.domesticStun.mappedIp, isNull);
        expect(proxyReport.domesticStun.summary, contains('跳过本机 IPv4 同源比对'));
        expect(proxyReport.overseasStun.status, PrivacyProbeStatus.warn);

        final directReport = await runner.runProbe(
          stunPolicy: 'direct_all',
          clientIpv6Enabled: false,
        );
        expect(directReport.overseasStun.status, PrivacyProbeStatus.warn);
        expect(directReport.overseasStun.summary, contains('direct_all'));
      },
    );

    test(
      'fails when overseas IPv6 STUN returns public IPv6 while clientIpv6Enabled is false',
      () async {
        final runner = MyPlanPrivacyProbeRunner(
          transactionIdGenerator: () => fixedTxn,
          localIpv6Addresses: () async => const [],
          dnsLookupByType: (host, type) async {
            if (host == defaultDomesticStunHost &&
                type == InternetAddressType.IPv4) {
              return [InternetAddress('192.0.2.101')];
            }
            if (host == defaultOverseasStunHost) {
              return type == InternetAddressType.IPv6
                  ? [InternetAddress('2001:db8:cafe::1')]
                  : [InternetAddress('192.0.2.200')];
            }
            if (type == InternetAddressType.IPv4) {
              return [InternetAddress('198.18.0.10')];
            }
            return const [];
          },
          udpExchange: (addr, port, req, _) async {
            final txn = req.sublist(8, 20);
            if (addr.type == InternetAddressType.IPv6) {
              return _buildStunResponse(
                txnId: txn,
                attributes: [
                  (
                    type: stunAttrXorMappedAddress,
                    value: _encodeXorMappedIpv6(
                      InternetAddress('2001:db8:aaaa:bbbb::42'),
                      45000,
                      txn,
                    ),
                  ),
                ],
              );
            }
            final ip = addr.address == '192.0.2.101'
                ? '203.0.113.9'
                : '198.51.100.77';
            return _buildStunResponse(
              txnId: txn,
              attributes: [
                (
                  type: stunAttrXorMappedAddress,
                  value: _encodeXorMappedIpv4(InternetAddress(ip), 3478),
                ),
              ],
            );
          },
        );

        final report = await runner.runProbe(
          stunPolicy: 'cn_direct_else_proxy',
          clientIpv6Enabled: false,
        );
        expect(report.overseasIpv6Stun, isNotNull);
        expect(report.overseasIpv6Stun!.status, PrivacyProbeStatus.fail);
        expect(
          report.overseasIpv6Stun!.summary,
          contains('客户端 IPv6 已关闭，但海外 IPv6 STUN 仍返回公网地址'),
        );
        expect(
          report.overseasIpv6Stun!.summary,
          contains('2001:db8:aaaa:bbbb::42'),
        );
        expect(report.status, PrivacyProbeStatus.fail);
      },
    );

    test(
      'fails IPv6 STUN on macOS-style /64 prefix match against local global unicast IPv6',
      () async {
        final runner = MyPlanPrivacyProbeRunner(
          transactionIdGenerator: () => fixedTxn,
          localIpv6Addresses: () async => [
            // Non-global addresses must be ignored.
            InternetAddress('fe80::1234'),
            InternetAddress('::1'),
            InternetAddress('fd00::1'),
            InternetAddress('ff02::1'),
            // Local global unicast IPv6 with privacy-rotated lower 64 bits.
            InternetAddress('2001:db8:1234:5678:aaaa:bbbb:cccc:1111'),
          ],
          dnsLookupByType: (host, type) async {
            if (host == defaultDomesticStunHost ||
                defaultDomesticStunFallbackHosts.contains(host)) {
              return type == InternetAddressType.IPv4 &&
                      host == defaultDomesticStunHost
                  ? [InternetAddress('192.0.2.101')]
                  : const [];
            }
            if (host == defaultOverseasStunHost) {
              return type == InternetAddressType.IPv6
                  ? [InternetAddress('2001:db8:cafe::1')]
                  : [InternetAddress('192.0.2.200')];
            }
            return type == InternetAddressType.IPv4
                ? [InternetAddress('198.18.0.10')]
                : [InternetAddress('fdfe:dcba:9876::1')];
          },
          udpExchange: (addr, port, req, _) async {
            final txn = req.sublist(8, 20);
            if (addr.type == InternetAddressType.IPv6) {
              // Same /64 prefix, different interface identifier (RFC 4941).
              return _buildStunResponse(
                txnId: txn,
                attributes: [
                  (
                    type: stunAttrXorMappedAddress,
                    value: _encodeXorMappedIpv6(
                      InternetAddress('2001:db8:1234:5678:9999:8888:7777:2222'),
                      45001,
                      txn,
                    ),
                  ),
                ],
              );
            }
            final ip = addr.address == '192.0.2.101'
                ? '203.0.113.9'
                : '198.51.100.77';
            return _buildStunResponse(
              txnId: txn,
              attributes: [
                (
                  type: stunAttrXorMappedAddress,
                  value: _encodeXorMappedIpv4(InternetAddress(ip), 3478),
                ),
              ],
            );
          },
        );

        final report = await runner.runProbe(
          stunPolicy: 'cn_direct_else_proxy',
          clientIpv6Enabled: true,
        );
        expect(report.overseasIpv6Stun!.status, PrivacyProbeStatus.fail);
        expect(report.overseasIpv6Stun!.summary, contains('同前缀 /64'));
        expect(report.status, PrivacyProbeStatus.fail);
      },
    );

    test(
      'passes IPv6 STUN when overseas mapped IPv6 uses a different /64 prefix',
      () async {
        final runner = MyPlanPrivacyProbeRunner(
          transactionIdGenerator: () => fixedTxn,
          localIpv6Addresses: () async => [
            InternetAddress('2001:db8:1234:5678::1111'),
          ],
          dnsLookupByType: (host, type) async {
            if (host == defaultDomesticStunHost ||
                defaultDomesticStunFallbackHosts.contains(host)) {
              return type == InternetAddressType.IPv4 &&
                      host == defaultDomesticStunHost
                  ? [InternetAddress('192.0.2.101')]
                  : const [];
            }
            if (host == defaultOverseasStunHost) {
              return type == InternetAddressType.IPv6
                  ? [InternetAddress('2001:db8:cafe::1')]
                  : [InternetAddress('192.0.2.200')];
            }
            return type == InternetAddressType.IPv4
                ? [InternetAddress('198.18.0.10')]
                : [InternetAddress('fdfe:dcba:9876::1')];
          },
          udpExchange: (addr, port, req, _) async {
            final txn = req.sublist(8, 20);
            if (addr.type == InternetAddressType.IPv6) {
              return _buildStunResponse(
                txnId: txn,
                attributes: [
                  (
                    type: stunAttrXorMappedAddress,
                    value: _encodeXorMappedIpv6(
                      InternetAddress('2001:db8:ffff:9999::77'),
                      45002,
                      txn,
                    ),
                  ),
                ],
              );
            }
            final ip = addr.address == '192.0.2.101'
                ? '203.0.113.9'
                : '198.51.100.77';
            return _buildStunResponse(
              txnId: txn,
              attributes: [
                (
                  type: stunAttrXorMappedAddress,
                  value: _encodeXorMappedIpv4(InternetAddress(ip), 3478),
                ),
              ],
            );
          },
        );

        final report = await runner.runProbe(
          stunPolicy: 'cn_direct_else_proxy',
          clientIpv6Enabled: true,
        );
        expect(report.overseasIpv6Stun!.status, PrivacyProbeStatus.pass);
        expect(report.overseasIpv6Stun!.summary, contains('代理出口'));
        expect(report.dnsLeakCheck.ipv4FakeIpDetected, isTrue);
        expect(report.dnsLeakCheck.ipv6FakeIpDetected, isTrue);
        expect(report.dnsLeakCheck.status, PrivacyProbeStatus.pass);
        expect(report.status, PrivacyProbeStatus.pass);
      },
    );

    test(
      'evaluates dual-stack DNS A/AAAA for IPv6-off leak, IPv6-on Fake-IPv6, and IPv6-on bypass',
      () async {
        MyPlanPrivacyProbeRunner buildDnsRunner(
          List<InternetAddress> Function(String host, InternetAddressType type)
          lookup,
        ) {
          return MyPlanPrivacyProbeRunner(
            transactionIdGenerator: () => fixedTxn,
            dnsLookupByType: (host, type) async => lookup(host, type),
            udpExchange: (_, _, _, _) async => null,
          );
        }

        // IPv6 off + real AAAA -> fail.
        final ipv6OffLeak = await buildDnsRunner(
          (host, type) => type == InternetAddressType.IPv4
              ? [InternetAddress('198.18.0.10')]
              : [InternetAddress('2001:db8:4005:80b::2004')],
        ).checkOverseasDns(clientIpv6Enabled: false);
        expect(ipv6OffLeak.status, PrivacyProbeStatus.fail);
        expect(ipv6OffLeak.unexpectedIpv6Detected, isTrue);
        expect(ipv6OffLeak.realPublicIpv6Detected, isTrue);
        expect(ipv6OffLeak.ipv4FakeIpDetected, isTrue);

        // IPv6 on + Fake-IPv6 (fdfe:dcba:9876::1) -> pass.
        final ipv6OnFake = await buildDnsRunner(
          (host, type) => type == InternetAddressType.IPv4
              ? [InternetAddress('198.18.0.10')]
              : [InternetAddress('fdfe:dcba:9876::1')],
        ).checkOverseasDns(clientIpv6Enabled: true);
        expect(ipv6OnFake.status, PrivacyProbeStatus.pass);
        expect(ipv6OnFake.ipv4FakeIpDetected, isTrue);
        expect(ipv6OnFake.ipv6FakeIpDetected, isTrue);
        expect(ipv6OnFake.realPublicIpv6Detected, isFalse);

        // IPv6 on + real AAAA -> warn mentioning AAAA bypass.
        final ipv6OnBypass = await buildDnsRunner(
          (host, type) => type == InternetAddressType.IPv4
              ? [InternetAddress('198.18.0.10')]
              : [InternetAddress('2001:db8:4005:80b::2004')],
        ).checkOverseasDns(clientIpv6Enabled: true);
        expect(ipv6OnBypass.status, PrivacyProbeStatus.warn);
        expect(ipv6OnBypass.realPublicIpv6Detected, isTrue);
        expect(ipv6OnBypass.ipv6FakeIpDetected, isFalse);
        expect(ipv6OnBypass.summary, contains('AAAA 绕过 Fake-IPv6'));
      },
    );

    test(
      'round-trips LocalPrivacyProbeReport JSON and keeps v1 backward compatibility',
      () {
        // Legacy v1 JSON payload without overseas_ipv6_stun or dual-stack DNS flags.
        final legacyJson = <String, Object?>{
          'status': 'pass',
          'checked_at': '2026-12-01T00:00:00.000Z',
          'stun_policy': 'cn_direct_else_proxy',
          'client_ipv6_enabled': false,
          'domestic_stun': {
            'label': 'domestic',
            'host': 'stun.miwifi.com',
            'port': 3478,
            'resolved_ips': ['192.0.2.10'],
            'outcome': 'reachable',
            'status': 'pass',
            'mapped_ip': '203.0.113.9',
            'summary': 'ok',
          },
          'overseas_stun': {
            'label': 'overseas',
            'host': 'stun.cloudflare.com',
            'port': 3478,
            'resolved_ips': ['192.0.2.20'],
            'outcome': 'reachable',
            'status': 'pass',
            'mapped_ip': '198.51.100.77',
            'summary': 'ok',
          },
          'dns_leak_check': {
            'status': 'pass',
            'domains_checked': ['www.google.com'],
            'resolved_ips_by_domain': {
              'www.google.com': ['198.18.0.10'],
            },
            'fake_ip_detected': true,
            'unexpected_ipv6_detected': false,
            'summary': 'ok',
          },
          'summary': 'ok',
        };
        final legacyReport = LocalPrivacyProbeReport.fromJson(legacyJson);
        expect(legacyReport.overseasIpv6Stun, isNull);
        expect(legacyReport.dnsLeakCheck.fakeIpDetected, isTrue);
        expect(legacyReport.dnsLeakCheck.ipv4FakeIpDetected, isFalse);
        expect(legacyReport.dnsLeakCheck.ipv6FakeIpDetected, isFalse);

        // New dual-stack JSON round-trip.
        final modernReport = LocalPrivacyProbeReport(
          status: PrivacyProbeStatus.pass,
          checkedAt: DateTime.utc(2026, 12, 2, 12, 0),
          stunPolicy: 'cn_direct_else_proxy',
          clientIpv6Enabled: true,
          domesticStun: legacyReport.domesticStun,
          overseasStun: legacyReport.overseasStun,
          overseasIpv6Stun: const StunProbeResult(
            label: 'overseas_ipv6',
            host: 'stun.cloudflare.com',
            port: 3478,
            resolvedIps: ['2001:db8:cafe::1'],
            outcome: StunEndpointOutcome.reachable,
            status: PrivacyProbeStatus.pass,
            mappedIp: '2001:db8:ffff:9999::77',
            summary: 'ok v6',
          ),
          dnsLeakCheck: const DnsLeakCheckResult(
            status: PrivacyProbeStatus.pass,
            domainsChecked: ['www.google.com'],
            resolvedIpsByDomain: {
              'www.google.com': ['198.18.0.10', 'fdfe:dcba:9876::1'],
            },
            fakeIpDetected: true,
            ipv4FakeIpDetected: true,
            ipv6FakeIpDetected: true,
            realPublicIpv4Detected: false,
            realPublicIpv6Detected: false,
            ipv4Summary: 'IPv4 A：全部命中 Fake-IP',
            ipv6Summary: 'IPv6 AAAA：命中 Fake-IPv6',
            summary: 'dual ok',
          ),
          summary: 'all good',
        );
        final roundTrip = LocalPrivacyProbeReport.fromJson(
          modernReport.toJson(),
        );
        expect(roundTrip.overseasIpv6Stun, modernReport.overseasIpv6Stun);
        expect(roundTrip.dnsLeakCheck.ipv4FakeIpDetected, isTrue);
        expect(roundTrip.dnsLeakCheck.ipv6FakeIpDetected, isTrue);
        expect(roundTrip.dnsLeakCheck.ipv4Summary, 'IPv4 A：全部命中 Fake-IP');
        expect(roundTrip.dnsLeakCheck.ipv6Summary, 'IPv6 AAAA：命中 Fake-IPv6');
      },
    );
  });

  group('PrivacyProbeScheduler', () {
    test('evaluates due state and next delay across supported intervals', () {
      final now = DateTime.utc(2026, 12, 2, 12, 0);
      expect(
        PrivacyProbeScheduler.isDue(
          intervalHours: 0,
          lastCheckedAt: null,
          now: now,
        ),
        isFalse,
      );
      expect(
        PrivacyProbeScheduler.nextDelay(
          intervalHours: 0,
          lastCheckedAt: null,
          now: now,
        ),
        isNull,
      );

      expect(
        PrivacyProbeScheduler.isDue(
          intervalHours: 24,
          lastCheckedAt: null,
          now: now,
        ),
        isTrue,
      );
      expect(
        PrivacyProbeScheduler.nextDelay(
          intervalHours: 24,
          lastCheckedAt: null,
          now: now,
        ),
        Duration.zero,
      );

      final twoHoursAgo = now.subtract(const Duration(hours: 2));
      expect(
        PrivacyProbeScheduler.isDue(
          intervalHours: 6,
          lastCheckedAt: twoHoursAgo,
          now: now,
        ),
        isFalse,
      );
      expect(
        PrivacyProbeScheduler.nextDelay(
          intervalHours: 6,
          lastCheckedAt: twoHoursAgo,
          now: now,
        ),
        const Duration(hours: 4),
      );

      final eightDaysAgo = now.subtract(const Duration(days: 8));
      expect(
        PrivacyProbeScheduler.isDue(
          intervalHours: 168,
          lastCheckedAt: eightDaysAgo,
          now: now,
        ),
        isTrue,
      );
      expect(
        PrivacyProbeScheduler.nextDelay(
          intervalHours: 168,
          lastCheckedAt: eightDaysAgo,
          now: now,
        ),
        Duration.zero,
      );
    });
  });

  group('Advanced custom privacy UI & probe wiring', () {
    final session = MyPlanSession(
      server: Uri.parse('https://panel.example'),
      username: 'alice',
      plan: null,
    );

    testWidgets('one timer survives tab changes and manual checks reset it', (
      tester,
    ) async {
      final repo = _ProbeFakeRepo();
      final container = ProviderContainer.test(
        overrides: [
          myPlanRepositoryProvider.overrideWithValue(repo),
          myPlanPrivacyProbeAutoStartProvider.overrideWithValue(true),
          myPlanPrivacyProbeRunnerProvider.overrideWithValue(
            MyPlanPrivacyProbeRunner(
              localIpv6Addresses: () async => const [],
              dnsLookup: (_) async => const [],
              udpExchange: (_, _, _, _) async =>
                  throw const SocketException('offline'),
            ),
          ),
        ],
      );
      const routing = MyPlanSmartRouting(privacyCheckIntervalHours: 6);
      final provider = privacyScheduleFor(session, routing);
      final workspace = container.listen(provider.notifier, (_, _) {});
      final privacy = container.listen(
        privacyScheduleFor(session, routing),
        (_, _) {},
      );
      await tester.pump();
      await tester.pump(const Duration(seconds: 1));
      expect(repo.auditCalls, 1);
      privacy.close();
      await tester.pump(const Duration(hours: 2));
      final reopened = container.listen(
        privacyScheduleFor(session, routing),
        (_, _) {},
      );
      final scheduler = workspace.read();
      await Future.wait([
        scheduler.run(manual: true),
        scheduler.run(manual: true),
      ]);
      expect(repo.auditCalls, 2);
      expect(reopened.read().running, isFalse);
      reopened.close();
      await tester.pump(const Duration(hours: 4));
      expect(repo.auditCalls, 2);
      await tester.pump(const Duration(hours: 2));
      expect(repo.auditCalls, 3);
      workspace.close();
      await tester.pump();
      await tester.pump(const Duration(hours: 6));
      expect(repo.auditCalls, 3);
    });

    testWidgets(
      'shows shared privacy guidance, triggers auto-due & manual 立即检测 probe, and saves client_ipv6_enabled',
      (tester) async {
        final fakeRepo = _ProbeFakeRepo()..auditStatus = 'fail';
        var probeRuns = 0;
        final fakeRunner = MyPlanPrivacyProbeRunner(
          now: () => DateTime.utc(2026, 12, 2, 14, 30),
          localIpv6Addresses: () async => const [],
          dnsLookup: (host) async {
            if (host == defaultDomesticStunHost) {
              return [InternetAddress('192.0.2.101')];
            }
            return [InternetAddress('198.18.0.10')];
          },
          udpExchange: (addr, port, req, _) async {
            probeRuns++;
            final txn = req.sublist(8, 20);
            final ip = addr.address == '192.0.2.101'
                ? '203.0.113.9'
                : '198.51.100.77';
            return _buildStunResponse(
              txnId: txn,
              attributes: [
                (
                  type: stunAttrXorMappedAddress,
                  value: _encodeXorMappedIpv4(InternetAddress(ip), 3478),
                ),
              ],
            );
          },
        );

        var currentRouting = const MyPlanSmartRouting(
          privacyCheckIntervalHours: 6,
          clientIpv6Enabled: false,
        );

        await tester.pumpWidget(
          ProviderScope(
            overrides: [
              myPlanRepositoryProvider.overrideWithValue(fakeRepo),
              myPlanPrivacyProbeRunnerProvider.overrideWithValue(fakeRunner),
              patchClashConfigProvider.overrideWithBuild(
                (_, _) => const PatchClashConfig(ipv6: false),
              ),
              myPlanPrivacyProbeAutoStartProvider.overrideWithValue(true),
            ],
            child: TestApp(
              locale: const Locale('zh'),
              child: Scaffold(
                title: 'Test',
                body: StatefulBuilder(
                  builder: (context, setState) => ListView(
                    children: [
                      MyPlanAdvancedPrivacySection(
                        session: session,
                        routing: currentRouting,
                        onSaveRouting: (next) async {
                          await fakeRepo.saveSmartRouting(session, next);
                          setState(() => currentRouting = next);
                          return true;
                        },
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.textContaining('可降低 IP 和域名泄漏风险'), findsOneWidget);
        expect(find.textContaining('业务 IPv6 不影响与节点的连接'), findsOneWidget);
        expect(find.text('立即检测'), findsOneWidget);

        // Auto-due probe ran on initial mount when cache had no report.
        expect(probeRuns, greaterThanOrEqualTo(2));
        expect(fakeRepo.auditCalls, 1);
        expect(
          find.byKey(const ValueKey('my_plan_probe_overall')),
          findsOneWidget,
        );
        expect(find.textContaining('AI-Others 缺少 REJECT'), findsOneWidget);
        expect(find.text('异常泄漏'), findsNothing);
        fakeRepo.auditStatus = 'pass';
        await tester.tap(find.byKey(const ValueKey('my_plan_probe_details')));
        await tester.pumpAndSettle();
        expect(
          find.byKey(const ValueKey('my_plan_probe_domestic_stun')),
          findsOneWidget,
        );
        expect(find.text('国内 STUN（IPv4 对照）'), findsOneWidget);
        expect(
          find.byKey(const ValueKey('my_plan_probe_overseas_stun')),
          findsOneWidget,
        );
        expect(find.text('海外 STUN（IPv4）'), findsOneWidget);
        expect(
          find.byKey(const ValueKey('my_plan_probe_overseas_ipv6_stun')),
          findsOneWidget,
        );
        expect(find.text('海外 STUN（IPv6）'), findsOneWidget);
        expect(
          find.byKey(const ValueKey('my_plan_probe_dns_check')),
          findsOneWidget,
        );
        expect(find.text('海外域名 DNS（IPv4 / IPv6）'), findsOneWidget);
        expect(
          find.byKey(const ValueKey('my_plan_probe_server_audit')),
          findsOneWidget,
        );
        expect(find.text('云端订阅审计'), findsOneWidget);

        // Manual 立即检测 button triggers another run cleanly.
        final runsBeforeManual = probeRuns;
        final probeBtn = find.byKey(
          const ValueKey('my_plan_privacy_probe_btn'),
        );
        await tester.ensureVisible(probeBtn);
        await tester.pumpAndSettle();
        await tester.tap(probeBtn);
        await tester.pumpAndSettle();
        expect(probeRuns, greaterThan(runsBeforeManual));
        expect(fakeRepo.auditCalls, 2);

        // Toggling client_ipv6_enabled persists extended routing field.
        final ipv6Toggle = find.byKey(
          const ValueKey('my_plan_adv_client_ipv6_toggle'),
        );
        await tester.ensureVisible(ipv6Toggle);
        await tester.pumpAndSettle();
        await tester.tap(ipv6Toggle);
        await tester.pumpAndSettle();
        expect(fakeRepo.savedRoutings.single.clientIpv6Enabled, isTrue);
      },
    );

    testWidgets(
      'MyPlanGlobalSmartRoutingSheet edits and saves proxy_entries and privacy fields',
      (tester) async {
        final fakeRepo = _ProbeFakeRepo();
        await tester.pumpWidget(
          ProviderScope(
            overrides: [myPlanRepositoryProvider.overrideWithValue(fakeRepo)],
            child: TestApp(
              locale: const Locale('zh'),
              child: MyPlanGlobalSmartRoutingSheet(
                session: session,
                initialRouting: const MyPlanSmartRouting(
                  clientIpv6Enabled: false,
                ),
                nodes: const [],
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        final sheetScrollable = find.byType(Scrollable).first;
        final proxyField = find.byKey(
          const ValueKey('my_plan_global_proxy_entries'),
        );
        await tester.scrollUntilVisible(
          proxyField,
          120,
          scrollable: sheetScrollable,
        );
        await tester.pumpAndSettle();
        await tester.enterText(proxyField, 'special.example.com:8443');

        final ipv6Toggle = find.byKey(
          const ValueKey('my_plan_global_client_ipv6_toggle'),
        );
        await tester.scrollUntilVisible(
          ipv6Toggle,
          120,
          scrollable: sheetScrollable,
        );
        await tester.pumpAndSettle();
        await tester.tap(ipv6Toggle);
        await tester.pumpAndSettle();

        await tester.tap(find.byTooltip('保存'));
        await tester.pumpAndSettle();

        expect(fakeRepo.savedRoutings, hasLength(1));
        expect(fakeRepo.savedRoutings.single.proxyEntries, [
          'special.example.com:8443',
        ]);
        expect(fakeRepo.savedRoutings.single.clientIpv6Enabled, isTrue);
      },
    );
  });

  test(
    'retry only the result read once with the original DNS query id',
    () async {
      const leak = '[{"type":"dns","ip":"192.0.2.17","country":"cn"}]';
      for (final first in <Object>[
        (200, '[]'),
        (200, '{"error":"No DNS servers found. Try again..."}'),
        (503, ''),
        const SocketException('unreachable'),
        TimeoutException('timeout'),
      ]) {
        final triggered = <String>[];
        final reads = <Uri>[];
        final report = await defaultMyPlanBashWsDnsLeakCheck(
          const Duration(seconds: 3),
          trigger: (id) async {
            triggered.add(id);
            return [null];
          },
          readResult: (url) async {
            reads.add(url);
            if (reads.length > 1) return (200, leak);
            if (first is Exception) throw first;
            return first as (int, String);
          },
        );
        expect(reads, hasLength(2));
        expect(reads.first, reads.last);
        expect(reads.first.pathSegments.last, triggered.single);
        expect(triggered.single, matches(r'^[0-9a-f]{16}$'));
        expect(report?.status, PrivacyProbeStatus.fail);
      }
    },
  );

  test('persistent service errors stop after the second read', () async {
    for (final (response, reason) in <(Object, String)>[
      ((503, ''), 'HTTP 503'),
      (TimeoutException('private diagnostic'), '超时'),
      ((200, '{"error":"No DNS servers found. Try again..."}'), '未观测到解析器记录'),
    ]) {
      var reads = 0;
      final report = await defaultMyPlanBashWsDnsLeakCheck(
        const Duration(seconds: 3),
        trigger: (_) async => [null],
        readResult: (_) async {
          reads++;
          if (response is Exception) throw response;
          return response as (int, String);
        },
      );
      expect(reads, 2);
      expect(report?.status, PrivacyProbeStatus.warn);
      expect(report?.summary, contains(reason));
      expect(report?.summary, isNot(contains('private diagnostic')));
    }
  });

  test(
    'a failed trigger connection still reads authoritative DNS records',
    () async {
      final report = await defaultMyPlanBashWsDnsLeakCheck(
        const Duration(seconds: 3),
        trigger: (_) async => throw const HandshakeException('probe name'),
        readResult: (_) async =>
            (200, '[{"type":"dns","ip":"192.0.2.17","country":"sg"}]'),
      );
      expect(report?.status, PrivacyProbeStatus.pass);
      expect(report?.resolvers.single.country.toUpperCase(), 'SG');
    },
  );

  test('a resolver sighting, TLS, format or client error is final', () async {
    const leak = '[{"type":"dns","ip":"192.0.2.17","country":"cn"}]';
    for (final first in <Object>[
      (200, leak),
      (200, 'not json'),
      (200, '{}'),
      (429, ''),
      const HandshakeException('TLS failed'),
    ]) {
      var reads = 0;
      final report = await defaultMyPlanBashWsDnsLeakCheck(
        const Duration(seconds: 3),
        trigger: (_) async => [null],
        readResult: (url) async {
          reads++;
          if (first is Exception) throw first;
          return first as (int, String);
        },
      );
      expect(reads, 1);
      expect(
        report?.status,
        first == (200, leak)
            ? PrivacyProbeStatus.fail
            : PrivacyProbeStatus.warn,
      );
    }
  });

  test(
    'unavailable upstream DNS keeps a local Fake-IP result inconclusive',
    () async {
      final runner = MyPlanPrivacyProbeRunner(
        dnsLookup: (host) async => [InternetAddress('198.18.0.21')],
        udpExchange: (addr, port, packet, timeout) async => null,
        localIpv6Addresses: () async => [],
        dnsLeakApiCheck: (_) async =>
            throw const FormatException('sensitive body'),
      );
      final report = await runner.runProbe(
        stunPolicy: 'cn_direct_else_proxy',
        clientIpv6Enabled: false,
      );
      expect(report.dnsLeakCheck.ipv4FakeIpDetected, isTrue);
      expect(report.dnsLeakCheck.status, PrivacyProbeStatus.warn);
      expect(report.dnsLeakCheck.summary, contains('响应格式无效'));
      expect(report.dnsLeakCheck.summary, isNot(contains('sensitive')));
    },
  );

  group('Literal STUN endpoints, family guard, and bash.ws DNS Leak API', () {
    test(
      'literal overseas STUN endpoints bypass DNS, fall back on timeout, and guard address family',
      () async {
        final txnId = Uint8List.fromList(List.generate(12, (i) => i + 31));
        final dnsQueriedHosts = <String>[];
        final contacted = <String>[];

        final runner = MyPlanPrivacyProbeRunner(
          transactionIdGenerator: () => txnId,
          overseasIpv4Endpoints: const [
            StunServerEndpoint('162.159.207.0', 3478),
            StunServerEndpoint('74.125.250.129', 19302),
          ],
          overseasIpv6Endpoints: const [
            StunServerEndpoint('2606:4700:49::', 3478),
          ],
          dnsLookupByType: (host, type) async {
            dnsQueriedHosts.add(host);
            if (host == defaultDomesticStunHost &&
                type == InternetAddressType.IPv4) {
              return [InternetAddress('192.0.2.41')];
            }
            if (defaultDnsCheckDomains.contains(host)) {
              return [
                type == InternetAddressType.IPv6
                    ? InternetAddress('fdfe:dcba:9876::10')
                    : InternetAddress('198.18.0.10'),
              ];
            }
            return const [];
          },
          localIpv6Addresses: () async => [
            InternetAddress('2001:db8:1111:2222::10'),
          ],
          udpExchange: (addr, port, req, timeout) async {
            contacted.add('${addr.address}:$port');
            if (addr.address == '192.0.2.41') {
              return _buildStunResponse(
                txnId: txnId,
                attributes: [
                  (
                    type: stunAttrXorMappedAddress,
                    value: _encodeXorMappedIpv4(
                      InternetAddress('198.51.100.42'),
                      40001,
                    ),
                  ),
                ],
              );
            }
            // Primary literal IPv4 STUN times out; fallback succeeds with pure IPv4.
            if (addr.address == '162.159.207.0') {
              return null;
            }
            if (addr.address == '74.125.250.129') {
              return _buildStunResponse(
                txnId: txnId,
                attributes: [
                  (
                    type: stunAttrXorMappedAddress,
                    value: _encodeXorMappedIpv4(
                      InternetAddress('198.51.100.77'),
                      40002,
                    ),
                  ),
                ],
              );
            }
            if (addr.address == '2606:4700:49::') {
              return _buildStunResponse(
                txnId: txnId,
                attributes: [
                  (
                    type: stunAttrXorMappedAddress,
                    value: _encodeXorMappedIpv6(
                      InternetAddress('2001:db8:9999:1::55'),
                      40003,
                      txnId,
                    ),
                  ),
                ],
              );
            }
            return null;
          },
        );

        final report = await runner.runProbe(
          stunPolicy: 'cn_direct_else_proxy',
          clientIpv6Enabled: true,
        );

        expect(dnsQueriedHosts, isNot(contains('162.159.207.0')));
        expect(dnsQueriedHosts, isNot(contains('74.125.250.129')));
        expect(dnsQueriedHosts, isNot(contains('2606:4700:49::')));
        expect(
          contacted,
          containsAll(<String>[
            '162.159.207.0:3478',
            '74.125.250.129:19302',
            '2606:4700:49:::3478',
          ]),
        );
        expect(report.overseasStun.status, PrivacyProbeStatus.pass);
        expect(report.overseasStun.mappedIp, '198.51.100.77');
        expect(report.overseasIpv6Stun?.status, PrivacyProbeStatus.pass);
        expect(report.overseasIpv6Stun?.mappedIp, '2001:db8:9999:1::55');

        // Family guard: IPv4 probe receiving an IPv6 XOR-MAPPED-ADDRESS must NOT pass.
        final mismatchRunner = MyPlanPrivacyProbeRunner(
          transactionIdGenerator: () => txnId,
          overseasIpv4Endpoints: const [
            StunServerEndpoint('162.159.207.0', 3478),
          ],
          dnsLookupByType: (host, type) async {
            if (host == defaultDomesticStunHost &&
                type == InternetAddressType.IPv4) {
              return [InternetAddress('192.0.2.41')];
            }
            if (defaultDnsCheckDomains.contains(host) &&
                type == InternetAddressType.IPv4) {
              return [InternetAddress('198.18.0.10')];
            }
            return const [];
          },
          udpExchange: (addr, port, req, timeout) async {
            if (addr.address == '192.0.2.41') {
              return _buildStunResponse(
                txnId: txnId,
                attributes: [
                  (
                    type: stunAttrXorMappedAddress,
                    value: _encodeXorMappedIpv4(
                      InternetAddress('198.51.100.42'),
                      40001,
                    ),
                  ),
                ],
              );
            }
            if (addr.address == '162.159.207.0') {
              return _buildStunResponse(
                txnId: txnId,
                attributes: [
                  (
                    type: stunAttrXorMappedAddress,
                    value: _encodeXorMappedIpv6(
                      InternetAddress('2001:db8:9999:1::55'),
                      40004,
                      txnId,
                    ),
                  ),
                ],
              );
            }
            return null;
          },
        );

        final mismatchReport = await mismatchRunner.runProbe(
          stunPolicy: 'cn_direct_else_proxy',
          clientIpv6Enabled: false,
        );
        expect(mismatchReport.overseasStun.outcome, StunEndpointOutcome.error);
        expect(mismatchReport.overseasStun.status, PrivacyProbeStatus.warn);
        expect(mismatchReport.overseasStun.mappedIp, isNull);
      },
    );

    test(
      'parseBashWsDnsLeakJson distinguishes clean overseas resolvers from CN leak',
      () {
        const cleanJson = '''
[
  {"type":"ip","ip":"198.51.100.10","country":"us","country_name":"United States","asn":"Cloudflare"},
  {"type":"dns","ip":"172.71.1.1","country":"us","country_name":"United States","asn":"CloudFlare"},
  {"type":"dns","ip":"172.71.1.2","country":"sg","country_name":"Singapore","asn":"Google LLC"},
  {"type":"conclusion","ip":"DNS is not leaking."}
]
''';
        final clean = parseBashWsDnsLeakJson(cleanJson);
        expect(clean.status, PrivacyProbeStatus.pass);
        expect(clean.cnResolverDetected, isFalse);
        expect(clean.exitIp, '198.51.100.10');
        expect(clean.exitCountry, 'US');
        expect(clean.resolvers, hasLength(2));
        expect(clean.summary, contains('未观测到国内解析器'));
        expect(
          parseBashWsDnsLeakJson('[{"type":"dns","ip":"192.0.2.23"}]').status,
          PrivacyProbeStatus.warn,
        );

        const leakedJson = '''
[
  {"type":"ip","ip":"198.51.100.10","country":"us","country_name":"United States","asn":"Cloudflare"},
  {"type":"dns","ip":"223.5.5.5","country":"cn","country_name":"China","asn":"Alibaba"},
  {"type":"dns","ip":"172.71.1.1","country":"us","country_name":"United States","asn":"CloudFlare"},
  {"type":"conclusion","ip":"DNS may be leaking."}
]
''';
        final leaked = parseBashWsDnsLeakJson(leakedJson);
        expect(leaked.status, PrivacyProbeStatus.fail);
        expect(leaked.cnResolverDetected, isTrue);
        expect(leaked.resolvers, hasLength(2));
        expect(leaked.summary, contains('观测到中国大陆解析器'));
        expect(leaked.summary, contains('223.5.5.5'));
      },
    );

    test(
      'runner upgrades DNS and overall status to fail when DNS Leak API detects CN resolver',
      () async {
        final txnId = Uint8List.fromList(List.generate(12, (i) => i + 51));
        final runner = MyPlanPrivacyProbeRunner(
          transactionIdGenerator: () => txnId,
          overseasIpv4Endpoints: const [
            StunServerEndpoint('162.159.207.0', 3478),
          ],
          dnsLookupByType: (host, type) async {
            if (host == defaultDomesticStunHost &&
                type == InternetAddressType.IPv4) {
              return [InternetAddress('192.0.2.41')];
            }
            if (defaultDnsCheckDomains.contains(host) &&
                type == InternetAddressType.IPv4) {
              return [InternetAddress('198.18.0.21')];
            }
            return const [];
          },
          udpExchange: (addr, port, req, timeout) async {
            if (addr.address == '192.0.2.41') {
              return _buildStunResponse(
                txnId: txnId,
                attributes: [
                  (
                    type: stunAttrXorMappedAddress,
                    value: _encodeXorMappedIpv4(
                      InternetAddress('198.51.100.42'),
                      40001,
                    ),
                  ),
                ],
              );
            }
            if (addr.address == '162.159.207.0') {
              return _buildStunResponse(
                txnId: txnId,
                attributes: [
                  (
                    type: stunAttrXorMappedAddress,
                    value: _encodeXorMappedIpv4(
                      InternetAddress('198.51.100.77'),
                      40002,
                    ),
                  ),
                ],
              );
            }
            return null;
          },
          dnsLeakApiCheck: (timeout) async => const DnsLeakApiCheckResult(
            provider: 'bash.ws',
            status: PrivacyProbeStatus.fail,
            exitIp: '198.51.100.77',
            exitCountry: 'us',
            resolvers: [
              DnsLeakResolverInfo(
                ip: '223.5.5.5',
                country: 'cn',
                countryName: 'China',
                org: 'Alibaba',
              ),
            ],
            cnResolverDetected: true,
            summary: 'bash.ws 实测命中中国大陆解析器（223.5.5.5），存在 DNS 泄露风险',
          ),
        );

        final report = await runner.runProbe(
          stunPolicy: 'cn_direct_else_proxy',
          clientIpv6Enabled: false,
        );
        expect(report.dnsLeakCheck.ipv4FakeIpDetected, isTrue);
        expect(report.dnsLeakCheck.dnsLeakApi?.cnResolverDetected, isTrue);
        expect(report.dnsLeakCheck.status, PrivacyProbeStatus.fail);
        expect(report.status, PrivacyProbeStatus.fail);

        // JSON serialization round-trip preserves dns_leak_api payload.
        final roundTripped = LocalPrivacyProbeReport.fromJson(report.toJson());
        expect(roundTripped.dnsLeakCheck.dnsLeakApi?.provider, 'bash.ws');
        expect(
          roundTripped.dnsLeakCheck.dnsLeakApi?.cnResolverDetected,
          isTrue,
        );
        expect(
          roundTripped.dnsLeakCheck.dnsLeakApi?.resolvers.single.ip,
          '223.5.5.5',
        );
      },
    );
  });
}
