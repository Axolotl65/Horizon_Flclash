import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:fl_clash/my_plan/connect_access.dart';
import 'package:fl_clash/my_plan/connect_entry.dart';
import 'package:fl_clash/my_plan/connect_protocol.dart';
import 'package:flutter_test/flutter_test.dart';

import '../helpers/connect_service.dart';

class _ExpiredClient extends ConnectClient {
  final attempts = <ConnectIntent>[];
  @override
  Future<ConnectTokens> authorize(ConnectIntent intent, {String? name}) async {
    attempts.add(intent);
    throw ConnectException(attempts.length == 1 ? 'timeout' : 'browser_failed');
  }
}

class _ModeService extends TestConnectService {
  int status = 200;
  Object versionReply = 8;
  String modeReply = 'advanced';

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    if (options.uri.path.endsWith('/token')) {
      return super.fetch(options, requestStream, cancelFuture);
    }
    calls.add('device-mode');
    expect(options.uri.toString(), '$issuer/api/v1/connect/device-mode');
    expect(options.followRedirects, isFalse);
    expect(options.method, 'POST');
    expect(options.headers['Authorization'], 'Bearer fcs_example');
    expect(jsonDecode(await utf8.decoder.bind(requestStream!).join()), {
      'mode': 'advanced',
      'version': 7,
    });
    return ResponseBody.fromString(
      jsonEncode({'mode': modeReply, 'version': versionReply}),
      status,
      headers: {
        Headers.contentTypeHeader: [Headers.jsonContentType],
      },
    );
  }
}

void main() {
  test(
    'device mode checks versions and never replays a failed write',
    () async {
      final service = _ModeService();
      final access = ConnectAccess(
        ConnectClient(adapter: service),
        ConnectTokens.restore(
          jsonEncode({
            'issuer': issuer,
            'capabilities': ['profile'],
            'refresh_token': 'fcr_initial',
            'device_id': 'd',
            'username': 'example',
            'account_id': 'a',
          }),
        ),
        adapter: service,
      );
      addTearDown(access.closeLocal);
      Future<int> send() =>
          access.switchDeviceMode(mode: 'advanced', version: 7);
      Matcher fails(String code) =>
          throwsA(isA<ConnectException>().having((e) => e.code, 'code', code));
      await expectLater(
        access.switchDeviceMode(mode: 'basic', version: 0),
        fails('invalid_request'),
      );
      expect(service.calls, isEmpty);
      expect(await send(), 8);
      service.versionReply = 7;
      expect(await send(), 7);
      service.versionReply = 9;
      await expectLater(send(), fails('invalid_response'));
      service.versionReply = 8;
      service.modeReply = 'basic';
      await expectLater(send(), fails('invalid_response'));
      service.status = 409;
      await expectLater(send(), fails('version_conflict'));
      service.status = 404;
      await expectLater(send(), fails('unsupported'));
      expect(service.calls, ['token', ...List.filled(6, 'device-mode')]);
      expect(access.closed, isFalse);
    },
  );

  test(
    'web launch waits for original tab without reopening the browser',
    () async {
      final service = TestConnectService();
      final client = ConnectClient(
        adapter: service,
        openBrowser: (_) async => fail('second browser launch'),
      );
      final pending = client.authorize(
        ConnectIntent.parse(
          Uri(
            scheme: 'flclash-sub',
            host: 'connect',
            queryParameters: {'issuer': issuer, 'request': 'tab_example'},
          ),
        ),
      );
      await service.ready.future;
      final http = HttpClient()..findProxy = (_) => 'DIRECT';
      addTearDown(() => http.close(force: true));
      final uri = Uri.parse(service.prepared['redirect_uri']!).replace(
        queryParameters: {
          'iss': issuer,
          'state': service.prepared['state']!,
          'code': 'valid',
        },
      );
      final response = await (await http.getUrl(uri)).close();
      await response.drain<void>();
      expect(response.statusCode, 200);
      expect((await pending).deviceId, 'd');
      expect(service.calls, ['metadata', 'prepare', 'token']);
    },
  );

  test(
    'retry starts a fresh transaction only after explicit confirmation',
    () async {
      final client = _ExpiredClient();
      final original = ConnectIntent.parse(
        Uri.parse(
          'flclash-sub://connect?issuer=https%3A%2F%2Fsub.example.com&request=original',
        ),
      );
      final errors = <String>[];
      final result = await authorizeWithRetry(
        client,
        original,
        retry: (code) async {
          errors.add(code);
          return errors.length == 1;
        },
      );
      expect(result, isNull);
      expect(errors, ['timeout', 'browser_failed']);
      expect(client.attempts.map((e) => e.request), ['original', null]);
      expect(client.attempts.last.issuer, original.issuer);
    },
  );

  test(
    'direct targets reject local, mapped and reserved addresses on both stacks',
    () {
      for (final ip in [
        '0.0.0.0',
        '127.0.0.1',
        '10.0.0.1',
        '100.64.0.2',
        '169.254.0.1',
        '172.31.1.2',
        '192.168.1.1',
        '192.0.2.1',
        '198.51.100.1',
        '203.0.113.1',
        '224.0.0.1',
        '::',
        '::1',
        '::ffff:127.0.0.1',
        'fc00::1',
        'fe80::1',
        'ff02::1',
        '64:ff9b::a00:1',
        '2001:db8::1',
        '3fff:fff::1',
        '2002:7f00:1::',
      ]) {
        expect(connectAddressAllowed(InternetAddress(ip)), isFalse, reason: ip);
      }
      expect(connectAddressAllowed(InternetAddress('198.18.0.7')), isTrue);
      for (final firstByte in [32, 48]) {
        final bytes = Uint8List(16)..first = firstByte;
        expect(
          connectAddressAllowed(InternetAddress.fromRawAddress(bytes)),
          isTrue,
        );
      }
    },
  );

  test(
    'device requests retain local proxy tunnelling without resolving the issuer first',
    () async {
      final proxy = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
      final http = HttpClient()
        ..findProxy = (_) => 'PROXY localhost:${proxy.port}';
      final tunnel = proxy.first.then((socket) async {
        final head = await ascii.decoder
            .bind(socket)
            .transform(const LineSplitter())
            .first;
        socket.write(
          'HTTP/1.1 403 Forbidden\r\nContent-Length: 0\r\nConnection: close\r\n\r\n',
        );
        await socket.close();
        return head;
      });
      try {
        await HttpOverrides.runZoned(() async {
          final dio = createConnectDio();
          expect(dio.options.followRedirects, isFalse);
          await expectLater(
            dio.get<Object>('https://sub.invalid/api'),
            throwsA(isA<DioException>()),
          );
          dio.close(force: true);
        }, createHttpClient: (_) => http);
        expect(
          await tunnel.timeout(const Duration(seconds: 2)),
          startsWith('CONNECT sub.invalid:443 '),
        );
      } finally {
        await proxy.close();
        http.close(force: true);
      }
    },
  );

  test('rejects non-origin, local and ambiguous input before discovery', () {
    for (final origin in [
      'http://sub.example.com',
      'https://localhost',
      'https://127.1',
      'https://[::1]',
      'https://router.local',
      'https://user@sub.example.com',
      'https://sub.example.com:65536',
      '$issuer/path',
      '$issuer#',
    ]) {
      expect(() => ConnectIntent.manual(origin), throwsFormatException);
    }
    expect(
      ConnectIntent.manual('https://SUB.example.com:8443').issuer,
      '$issuer:8443',
    );
  });

  test(
    'metadata mismatch stops before prepare and launching browser',
    () async {
      final service = TestConnectService()
        ..metadataIssuer = 'https://other.example.com';
      final client = ConnectClient(adapter: service);
      await expectLater(
        client.authorize(ConnectIntent.manual(issuer)),
        throwsA(isA<ConnectException>()),
      );
      expect(service.calls, ['metadata']);
    },
  );

  test(
    'loopback validates state and issuer before PKCE exchange and rotating refresh',
    () async {
      final service = TestConnectService();
      final client = ConnectClient(
        adapter: service,
        openBrowser: (uri) async {
          expect(
            uri.toString(),
            '$issuer/app/workspace/overview?connect=example',
          );
          final redirect = Uri.parse(service.prepared['redirect_uri']!);
          expect(redirect.host, '127.0.0.1');
          final http = HttpClient()..findProxy = (_) => 'DIRECT';
          try {
            for (final override in [
              {'state': 'wrong'},
              {'iss': 'https://other.example.com'},
              <String, String>{},
            ]) {
              final callback = redirect.replace(
                queryParameters: {
                  'state': service.prepared['state']!,
                  'iss': issuer,
                  'code': 'valid',
                  ...override,
                },
              );
              final response = await (await http.getUrl(callback)).close();
              final page = await utf8.decoder.bind(response).join();
              expect(response.statusCode, override.isEmpty ? 200 : 400);
              expect(response.headers.contentType?.mimeType, 'text/html');
              expect(response.headers.value('referrer-policy'), 'no-referrer');
              expect(page, contains('href="flclash-sub://return"'));
              expect(page, contains(override.isEmpty ? '已收到授权' : '连接请求无效'));
              expect(page, isNot(contains(service.prepared['state']!)));
              expect(page, isNot(contains('code=')));
            }
          } finally {
            http.close(force: true);
          }
          return true;
        },
      );
      final tokens = await client.authorize(ConnectIntent.manual(issuer));
      final grant = ConnectAccess(client, tokens, adapter: service);
      const dashboard = '$issuer/api/v1/user/dashboard';
      final options = Options(extra: {'connectDevice': grant.deviceId});
      for (final request in [
        grant.dio.get<Object>(dashboard),
        grant.dio.get<Object>(
          dashboard,
          options: Options(extra: {'connectDevice': 'other'}),
        ),
        grant.dio.get<Object>(
          dashboard,
          options: options.copyWith(followRedirects: true),
        ),
        grant.dio.get<Object>(
          'https://other.example.com/api/v1/user/dashboard',
          options: options,
        ),
        grant.dio.get<Object>('${grant.profileUrl}?extra=1'),
        grant.dio.post<Object>(grant.profileUrl),
        grant.dio.put<Object>(
          '$issuer/api/v1/user/preferences/local-router-dns',
          options: options,
        ),
        grant.dio.patch<Object>(
          '$issuer/api/v1/user/routing-tree',
          options: options,
        ),
        grant.dio.post<Object>(
          '$issuer/api/v1/user/routing-tree/preview?plan=other',
          options: options,
        ),
      ]) {
        await expectLater(request, throwsA(isA<DioException>()));
      }
      await expectLater(
        grant.download('$issuer/api/v1/connect/profiles/other/mihomo'),
        throwsA(isA<ConnectException>()),
      );
      expect(service.calls, ['metadata', 'prepare', 'token']);
      await Future.wait([
        grant.dio.get<Object>(dashboard, options: options),
        grant.download(grant.profileUrl),
      ]);
      await expectLater(
        grant.dio.get<Object>('$issuer/api/v1/user/redirect', options: options),
        throwsA(isA<DioException>()),
      );
      expect(await grant.report('downloaded', '1'), isTrue);
      expect(await grant.revoke(), isTrue);
      expect(await grant.report('applied', '1'), isFalse);
      expect(service.calls, [
        'metadata',
        'prepare',
        'token',
        'token',
        'dashboard',
        'mihomo',
        'redirect',
        'receipt',
        'revoke',
      ]);
    },
  );

  test('managed YAML rejects additional control, file, and listening surfaces', () {
    const base =
        'mode: rule\nproxies: [{type: ss}]\nproxy-groups: []\nrules: [MATCH]\n';
    void check(String yaml) =>
        validateConnectedProfile((utf8.encode(yaml), issuer));
    expect(
      () => check(base.replaceFirst('[{type: ss}]', '[]')),
      throwsA(
        isA<ConnectException>().having((e) => e.code, 'code', 'nodes_pending'),
      ),
    );
    check('${base}x-horizon-routes: [{name: example, entry: a, exit: b}]');
    check('${base}listeners: [{type: mixed, listen: 127.0.0.1, port: 8888}]');
    for (final extra in [
      'external-controller: 0.0.0.0:9090',
      'dns: {listen: "0.0.0.0:53"}',
      'listeners: [{type: mixed, listen: 0.0.0.0, port: 8888}]',
      'listeners: [{type: tunnel, listen: 127.0.0.1}]',
      'rule-providers: {x: {type: inline, path: ../extra}}',
      'rule-providers: {x: {type: http, url: "https://other.example.com/rules.mrs", path: ./rulesets/x.mrs}}',
      'rule-providers: {x: {type: http, url: "$issuer/rules.mrs", path: ../extra.mrs}}',
      'bad: [',
    ]) {
      expect(() => check('$base$extra'), throwsFormatException);
    }
    expect(
      () => check(
        base.replaceFirst(
          'proxies: [{type: ss}]',
          'proxies: [{type: ss, plugin: script}]',
        ),
      ),
      throwsFormatException,
    );
  });

  test('cancelling the browser wait does not redeem credentials', () async {
    final service = TestConnectService();
    late ConnectClient client;
    client = ConnectClient(
      adapter: service,
      openBrowser: (uri) async {
        client.cancel();
        return true;
      },
    );
    await expectLater(
      client.authorize(ConnectIntent.manual(issuer)),
      throwsA(
        isA<ConnectException>().having((e) => e.code, 'code', 'cancelled'),
      ),
    );
    expect(service.calls, ['metadata', 'prepare']);
  });
}
