import 'dart:convert';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:fl_clash/common/common.dart';
import 'package:fl_clash/enum/enum.dart';
import 'package:fl_clash/models/models.dart';
import 'package:fl_clash/my_plan/bootstrap.dart';
import 'package:fl_clash/my_plan/cf_optimizer.dart';
import 'package:fl_clash/my_plan/connect_access.dart';
import 'package:fl_clash/my_plan/connect_protocol.dart';
import 'package:fl_clash/my_plan/models.dart';
import 'package:fl_clash/my_plan/state.dart';
import 'package:fl_clash/providers/providers.dart';
import 'package:fl_clash/state.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../helpers/test_profiles.dart';

class _RecordingAdapter implements HttpClientAdapter {
  _RecordingAdapter(this.handler);

  final Future<ResponseBody> Function(RequestOptions options) handler;
  final requests = <RequestOptions>[];

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    requests.add(options);
    return handler(options);
  }

  @override
  void close({bool force = false}) {}
}

ResponseBody _jsonResponse(Object body, [int status = 200]) {
  return ResponseBody.fromString(
    jsonEncode(body),
    status,
    headers: {
      Headers.contentTypeHeader: [Headers.jsonContentType],
    },
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  final session = MyPlanSession(
    server: Uri.parse('https://horizon.example:8443'),
    username: 'alice',
    userAccessToken: 'tok-secret-123',
    plan: null,
  );

  setUp(() {
    SharedPreferences.setMockInitialValues(const {});
    MyPlanCfHeaderCache.instance.clearMemory();
    globalState.packageInfo = PackageInfo(
      appName: 'FlClash',
      packageName: 'com.follow.clash',
      version: '0.9.5-horizon.2',
      buildNumber: '1',
    );
  });

  const official = {
    'tag_name': 'v0.9.5-horizon.10',
    'draft': false,
    'prerelease': false,
  };

  test('anonymous, account and device checks use the same public release', () async {
    final container = ProviderContainer(
      overrides: [profilesProvider.overrideWith(TestProfiles.new)],
    );
    addTearDown(container.dispose);
    await myPlanBootstrap(container);
    final grant = ConnectAccess(
      ConnectClient(),
      ConnectTokens.restore(
        '{"issuer":"https://panel.example","capabilities":["profile"],"refresh_token":"fcr_test","device_id":"device","username":"alice","account_id":"a"}',
      ),
    );
    addTearDown(grant.closeLocal);
    final previous = request.releaseDio.httpClientAdapter;
    addTearDown(() => request.releaseDio.httpClientAdapter = previous);
    final adapter = _RecordingAdapter(
      (_) async => _jsonResponse({
        ...official,
        'html_url': 'https://panel.example',
        'asset': {'download_url': 'https://panel.example/file'},
      }),
    );
    request.releaseDio.httpClientAdapter = adapter;
    for (final user in [
      null,
      session,
      MyPlanSession(
        grant: grant,
        server: Uri.parse(grant.issuer),
        username: grant.username,
        userAccessToken: '',
        plan: null,
      ),
    ]) {
      if (user != null) {
        container.read(myPlanSessionProvider.notifier).signIn(user);
      }
      final release = await request.checkForUpdate();
      expect(
        release?.page.toString(),
        'https://github.com/Axolotl65/Horizon_Flclash/releases/tag/v0.9.5-horizon.10',
      );
    }
    expect(adapter.requests, hasLength(3));
    for (final options in adapter.requests) {
      expect(
        options.uri.toString(),
        'https://api.github.com/repos/Axolotl65/Horizon_Flclash/releases/latest',
      );
      expect(options.followRedirects, isFalse);
      expect(
        options.headers.keys.map((name) => name.toLowerCase()),
        isNot(contains('authorization')),
      );
    }
  });

  test(
    'equal and older builds are skipped, invalid releases are errors',
    () async {
      final client = Request();
      for (final tag in [
        'v0.9.5-horizon.2',
        'v0.9.5-horizon.1',
        'v0.9.4-horizon.99',
      ]) {
        client.releaseDio.httpClientAdapter = _RecordingAdapter(
          (_) async => _jsonResponse({...official, 'tag_name': tag}),
        );
        expect(await client.checkForUpdate(), isNull);
      }
      for (final payload in [
        {...official, 'prerelease': true},
        {...official, 'draft': true},
        {'tag_name': 'v0.9.6-horizon.1'},
        for (final tag in [
          'v1.0.0',
          'v1.0.0-rs.1',
          'v1.0.0-horizon.1.local.1',
          'v1.0.0-horizon.1/../other',
        ])
          {...official, 'tag_name': tag},
      ]) {
        client.releaseDio.httpClientAdapter = _RecordingAdapter(
          (_) async => _jsonResponse(payload),
        );
        await expectLater(client.checkForUpdate(), throwsFormatException);
      }
    },
  );

  test('redirects and failures cannot trigger another source', () async {
    final client = Request();
    for (final status in [302, 403, 404, 500]) {
      final adapter = _RecordingAdapter(
        (_) async => _jsonResponse(official, status),
      );
      client.releaseDio.httpClientAdapter = adapter;
      await expectLater(client.checkForUpdate(), throwsA(isA<DioException>()));
      expect(adapter.requests, hasLength(1));
    }
  });

  test(
    'onProfileResponseHeaders hook and profilesProvider removal listener manage CF header cache',
    () async {
      const profile = Profile(
        id: 4242,
        type: ProfileType.url,
        label: 'Horizon',
        url: 'https://horizon.example/sub',
        autoUpdateDuration: defaultUpdateDuration,
      );
      final container = ProviderContainer(
        overrides: [
          profilesProvider.overrideWith(() => TestProfiles([profile])),
        ],
      );
      addTearDown(container.dispose);
      await myPlanBootstrap(container);

      expect(onProfileResponseHeaders, isNotNull);
      await onProfileResponseHeaders!(4242, 'https://horizon.example/sub', {
        'x-horizon-cf-mode': ['opt_in'],
        'x-horizon-cf-proxies': ['Edge-CF'],
      });

      expect(
        (await container.read(
          myPlanCfHeaderMetaProvider((
            profileId: 4242,
            url: 'https://horizon.example/sub',
          )).future,
        ))?.mode,
        'opt_in',
      );

      await container.read(profilesProvider.notifier).del(4242);
      await Future<void>.delayed(Duration.zero);
      expect(MyPlanCfHeaderCache.instance.getMemoryByProfileId(4242), isNull);
    },
  );
}
