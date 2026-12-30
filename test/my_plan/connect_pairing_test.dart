import 'dart:convert';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:fl_clash/my_plan/connect_access.dart';
import 'package:fl_clash/my_plan/connect_pairing.dart';
import 'package:fl_clash/my_plan/connect_protocol.dart';
import 'package:fl_clash/ui/ui.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

import '../helpers/connect_service.dart';
import '../helpers/test_app.dart';

final request = 'pair_${'A' * 43}';
Uri link(String origin, String id) => Uri(
  scheme: 'flclash-sub',
  host: 'connect',
  queryParameters: {'issuer': origin, 'request': id},
);
final intent = ConnectIntent.parse(link(issuer, request));

class _PairService extends TestConnectService {
  String expectedRequest = request;
  bool supported = true;
  int reuseStatus = 200;
  bool rejectCode = false;

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    expect(options.uri.origin, issuer);
    expect(options.followRedirects, false);
    final action = options.uri.pathSegments.last;
    if (action == 'token' &&
        (options.data as Map)['grant_type'] == 'refresh_token') {
      return super.fetch(options, requestStream, cancelFuture);
    }
    calls.add(action);
    final body = requestStream == null
        ? ''
        : await utf8.decoder.bind(requestStream).join();
    ResponseBody reply(Map<String, Object> data, [int status = 200]) =>
        ResponseBody.fromString(
          jsonEncode(data),
          status,
          headers: {
            Headers.contentTypeHeader: [Headers.jsonContentType],
          },
        );
    switch (action) {
      case 'metadata':
        expect(options.headers.containsKey('Authorization'), isFalse);
        return reply({
          'issuer': metadataIssuer,
          'version': 1,
          'capabilities': ['profile', 'receipts', if (supported) 'pairing'],
        });
      case 'reuse':
        expect(options.uri.path, '/api/v1/connect/pairings/reuse');
        expect(jsonDecode(body), {'request': request});
        expect(options.headers.containsKey('Authorization'), isTrue);
        if (reuseStatus == 401) {
          reuseStatus = 200;
          return reply({'error': 'invalid_token'}, 401);
        }
        if (reuseStatus == 400) return reply({'error': 'invalid_grant'}, 400);
        return reply({'device_id': 'd', 'plan_id': ''});
      case 'token':
        expect(options.contentType, Headers.formUrlEncodedContentType);
        expect(options.headers.containsKey('Authorization'), isFalse);
        final form = Uri.splitQueryString(body);
        expect(form.length, 6);
        expect(form['request'], expectedRequest);
        expect(form['grant_type'], 'urn:horizon:grant-type:pairing');
        expect(form['client_id'], 'flclash-sub');
        expect(form['name'], isNotEmpty);
        expect(form['platform'], isNotEmpty);
        expect(form['code'] == '012345', isTrue);
        if (rejectCode) return reply({'error': 'invalid_grant'}, 400);
        return reply({
          'device_id': 'd',
          'username': 'example',
          'account_id': 'a',
          'access_token': 'fcs_initial',
          'refresh_token': 'fcr_initial',
          'token_type': 'Bearer',
          'expires_in': 600,
        });
      default:
        fail('Unexpected endpoint');
    }
  }
}

void main() {
  test(
    'pairing links require canonical IDs, issuer and capability without callback fallback',
    () async {
      final service = _PairService()..supported = false;
      final client = ConnectClient(adapter: service);
      expect(ConnectIntent.tryParse(link(issuer, 'pair_short')), isNull);
      expect(ConnectIntent.tryParse(link(issuer, 'pair_${'A' * 42}B')), isNull);
      await expectLater(
        client.authorize(intent),
        throwsA(isA<ConnectException>()),
      );
      await expectLater(
        client.pair(intent, '012345'),
        throwsA(isA<ConnectException>()),
      );
      service
        ..supported = true
        ..metadataIssuer = 'https://other.example.com';
      await expectLater(
        client.pair(intent, '012345'),
        throwsA(isA<ConnectException>()),
      );
      expect(service.calls, ['metadata', 'metadata']);
    },
  );

  test(
    'reuse stays on the same issuer, refreshes once and preserves a different account',
    () async {
      final service = _PairService();
      final client = ConnectClient(adapter: service);
      final tokens = await client.pair(intent, '012345');
      final grant = ConnectAccess(client, tokens);
      service.calls.clear();
      expect(
        await grant.reusePairing(
          ConnectIntent.parse(link('https://other.example.com', request)),
        ),
        isFalse,
      );
      expect(service.calls, isEmpty);
      service.reuseStatus = 401;
      expect(await grant.reusePairing(intent), isTrue);
      expect(service.calls, ['metadata', 'reuse', 'token', 'reuse']);
      service.reuseStatus = 400;
      expect(await grant.reusePairing(intent), isFalse);
      expect(grant.closed, isFalse);
    },
  );

  testWidgets(
    'six digits preserve leading zeros, retry invalid grant, then return tokens',
    (tester) async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final service = _PairService()..rejectCode = true;
      final client = ConnectClient(adapter: service);
      await tester.pumpWidget(const TestApp(child: SizedBox(key: Key('home'))));
      final result = showFloatingDialog<ConnectTokens>(
        context: tester.element(find.byKey(const Key('home'))),
        dismissible: false,
        child: ConnectPairingDialog(intent: intent, client: client),
      );
      await tester.pumpAndSettle();
      expect(find.text(issuer), findsOneWidget);
      expect(service.calls, isEmpty);
      await tester.enterText(find.byType(EditableText), '01x2345');
      await tester.pump();
      for (var i = 0; i < 6; i++) {
        expect(find.text('$i'), findsOneWidget);
      }
      await tester.tap(find.text('确认配对'));
      await tester.pumpAndSettle();
      expect(find.textContaining('已失效'), findsOneWidget);
      service.rejectCode = false;
      service.expectedRequest = 'pair_${'B' * 42}A';
      tester
          .state<ConnectPairingDialogState>(find.byType(ConnectPairingDialog))
          .acceptResend(
            ConnectIntent.parse(link(issuer, service.expectedRequest)),
          );
      tester.view.physicalSize = const Size(820, 600);
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(EditableText), '012345');
      await tester.pump();
      await tester.tap(find.text('确认配对'));
      await tester.pumpAndSettle();
      expect((await result)?.deviceId, 'd');
      expect(service.calls, ['metadata', 'token', 'metadata', 'token']);
    },
  );
}
