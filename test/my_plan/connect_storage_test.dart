import 'dart:convert';

import 'package:dio/dio.dart';
import 'package:fl_clash/my_plan/connect_protocol.dart';
import 'package:fl_clash/my_plan/connect_storage.dart';
import 'package:fl_clash/my_plan/device_trust.dart';
import 'package:fl_clash/my_plan/state.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../helpers/connect_service.dart';

class _Storage implements ConnectStorage {
  String? record;
  bool locked = false;

  @override
  Future<String?> read() async {
    if (locked) throw Exception('locked');
    return record;
  }

  @override
  Future<void> write(String value) async {
    if (locked) throw Exception('locked');
    record = value;
  }

  @override
  Future<void> delete() async {
    if (locked) throw Exception('locked');
    record = null;
  }
}

void main() {
  late _Storage secure;
  late SharedPreferences prefs;
  MyPlanDeviceTrustStore store() => MyPlanDeviceTrustStore(
    secureStorage: secure,
    prefsProvider: () async => prefs,
  );

  setUp(() async {
    secure = _Storage();
    SharedPreferences.setMockInitialValues({});
    prefs = await SharedPreferences.getInstance();
  });

  test('legacy credentials never restore or trigger a request', () async {
    const saved =
        '{"server":"https://panel.example","username":"demo","userAccessToken":"retired"}';
    await prefs.setBool(myPlanTrustedDevicePrefKey, true);
    await prefs.setString(myPlanSavedSessionPrefKey, saved);
    final service = TestConnectService();
    expect(
      await store().restoreConnectedSession(
        client: ConnectClient(adapter: service),
      ),
      isNull,
    );
    expect(prefs.getString(myPlanSavedSessionPrefKey), isNull);
    expect(service.calls, isEmpty);
    final grant = await openTestDevice();
    addTearDown(grant.closeLocal);
    final trust = store();
    expect(await trust.saveConnectedSession(grant), isTrue);
    expect(prefs.getString(myPlanSavedSessionPrefKey), '{"device":true}');
    expect((await trust.restoreConnectedSession())?.grant, same(grant));
  });

  test('restart restores binding, rotates once and clears on 401', () async {
    final initial = await openTestDevice();
    expect(await store().saveConnectedSession(initial), isTrue);
    expect(secure.record, isNot(contains('fcs_')));
    expect(jsonDecode(secure.record!)['refresh_token'], 'fcr_initial');
    expect(prefs.getString(myPlanSavedSessionPrefKey), '{"device":true}');

    final restored = store();
    final service = TestConnectService();
    final session = await restored.restoreConnectedSession(
      client: ConnectClient(adapter: service),
    );
    final grant = session!.grant!;
    grant.dio.httpClientAdapter = service;
    expect(grant.profileUrl, initial.profileUrl);
    final container = ProviderContainer();
    addTearDown(container.dispose);
    await container
        .read(myPlanSessionProvider.notifier)
        .restoreConnectedSession(restored);
    expect(container.read(myPlanSessionProvider)?.grant, same(grant));
    expect(service.calls, isEmpty);

    await Future.wait([
      grant.download(grant.profileUrl),
      grant.download(grant.profileUrl),
    ]);
    expect(service.calls, ['token', 'mihomo', 'mihomo']);
    expect(jsonDecode(secure.record!)['refresh_token'], 'fcr_rotated');
    expect(secure.record, isNot(contains('fcs_')));
    await expectLater(
      grant.dio.get<Object>(
        '$issuer/api/v1/user/expired',
        options: Options(extra: {'connectDevice': grant.deviceId}),
      ),
      throwsA(isA<DioException>()),
    );
    expect(container.read(myPlanSessionProvider), isNull);
    expect(secure.record, isNull);
    expect(await store().restoreConnectedSession(), isNull);
  });

  test('untrusted devices and replacement grants stay separate', () async {
    final trust = store();
    final first = await openTestDevice();
    final second = await openTestDevice();
    expect(await trust.saveConnectedSession(first), isTrue);
    final request = first.download(first.profileUrl);
    expect(await trust.saveConnectedSession(second), isTrue);
    await request;
    expect(await first.revoke(), isTrue);
    expect(jsonDecode(secure.record!)['refresh_token'], 'fcr_initial');
    expect((await trust.restoreConnectedSession())?.grant, same(second));

    await trust.clearSavedSession();
    expect(secure.record, isNull);
    await second.download(second.profileUrl);
    expect(await second.revoke(), isTrue);
    expect(await store().restoreConnectedSession(), isNull);

    final third = await openTestDevice();
    expect(await trust.saveConnectedSession(third), isTrue);
    await trust.markUntrustedSession();
    expect(secure.record, isNull);
    expect(await trust.saveConnectedSession(third), isFalse);
    expect((await trust.load()).wipePending, isTrue);
  });

  test(
    'locked storage falls back to memory, revoked credentials cannot reappear',
    () async {
      final trust = store();
      final grant = await openTestDevice();
      secure.locked = true;
      expect(await trust.saveConnectedSession(grant), isFalse);
      expect(prefs.getKeys(), isEmpty);
      expect(secure.record, isNull);
      secure.locked = false;
      expect(await trust.saveConnectedSession(grant), isTrue);
      secure.locked = true;
      await grant.download(grant.profileUrl);
      expect(grant.closed, isFalse);
      expect(prefs.getKeys(), isEmpty);
      secure.locked = false;
      expect(await store().restoreConnectedSession(), isNull);
      expect(await trust.saveConnectedSession(grant), isTrue);
      expect(await grant.revoke(), isTrue);
      expect(secure.record, isNull);
      expect(prefs.getKeys(), isEmpty);
    },
  );

  test('a mismatched refresh cannot replace the restored account', () async {
    final grant = await openTestDevice();
    expect(await store().saveConnectedSession(grant), isTrue);
    final data = jsonDecode(secure.record!) as Map<String, dynamic>;
    data['account_id'] = 'another';
    secure.record = jsonEncode(data);
    final service = TestConnectService();
    final restored = await store().restoreConnectedSession(
      client: ConnectClient(adapter: service),
    );
    expect(await restored!.grant!.report('applied', '1'), isFalse);
    expect(service.calls, ['token']);
    expect(restored.grant!.closed, isTrue);
    expect(secure.record, isNull);
    expect(prefs.getKeys(), isEmpty);
  });

  test('sign out stops local recovery even if secure deletion fails', () async {
    final grant = await openTestDevice();
    final trust = store();
    expect(await trust.saveConnectedSession(grant), isTrue);
    final container = ProviderContainer();
    addTearDown(container.dispose);
    final login = container.read(myPlanSessionProvider.notifier);
    await login.restoreConnectedSession(trust);
    secure.locked = true;
    login.signOut();
    await trust.flush();
    secure.locked = false;
    expect(grant.closed, isTrue);
    expect(secure.record, isNotNull);
    expect(prefs.getKeys(), isEmpty);
    expect(await store().restoreConnectedSession(), isNull);
  });

  test('corrupted or misdirected records cannot start a request', () async {
    final grant = await openTestDevice();
    expect(await store().saveConnectedSession(grant), isTrue);
    secure.record = secure.record!.replaceFirst(issuer, 'http://127.0.0.1');
    expect(await store().restoreConnectedSession(), isNull);
    expect(secure.record, isNull);
    expect(prefs.getKeys(), isEmpty);
  });
}
