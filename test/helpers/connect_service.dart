import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:dio/dio.dart';
import 'package:fl_clash/my_plan/connect_access.dart';
import 'package:fl_clash/my_plan/connect_protocol.dart';
import 'package:flutter_test/flutter_test.dart';

const issuer = 'https://sub.example.com';

class TestConnectService implements HttpClientAdapter {
  String metadataIssuer = issuer;
  String version = 'a' * 64;
  final receipts = <String>[];
  final applied = Completer<void>();
  final ready = Completer<void>();
  bool waitForNodes = false;
  late Map<String, String> prepared;
  final calls = <String>[];

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    expect(options.uri.origin, issuer);
    expect(options.followRedirects, isFalse);
    final action = options.uri.pathSegments.last;
    calls.add(action);
    final wire = requestStream == null
        ? null
        : await utf8.decoder.bind(requestStream).join();
    final body = wire == null
        ? null
        : action == 'token'
        ? Uri.splitQueryString(wire)
        : (jsonDecode(wire) as Map).cast<String, String>();
    final result = <String, Object>{};
    switch (action) {
      case 'metadata':
        result.addAll({
          'version': 1,
          'issuer': metadataIssuer,
          'capabilities': ['profile', 'receipts'],
        });
      case 'prepare':
        prepared = body!;
        expect(prepared['state'], matches(r'^[\w-]{43}$'));
        expect(prepared['code_challenge_method'], 'S256');
        result['request'] = prepared['request'] ?? 'example';
        if (prepared['request'] != null) result['return_to_tab'] = true;
        if (!ready.isCompleted) ready.complete();
      case 'token':
        expect(options.contentType, Headers.formUrlEncodedContentType);
        if (body!['grant_type'] == 'authorization_code') {
          expect(body['code'], 'valid');
          expect(body['redirect_uri'], prepared['redirect_uri']);
          expect(
            base64Url
                .encode(
                  sha256.convert(ascii.encode(body['code_verifier']!)).bytes,
                )
                .replaceAll('=', ''),
            prepared['code_challenge'],
          );
        } else {
          expect(body['refresh_token'], 'fcr_initial');
        }
        result.addAll({
          'access_token': body['grant_type'] == 'authorization_code'
              ? 'fcs_initial'
              : 'fcs_example',
          'refresh_token': body['grant_type'] == 'authorization_code'
              ? 'fcr_initial'
              : 'fcr_rotated',
          'expires_in': body['grant_type'] == 'authorization_code' ? 10 : 600,
          'username': 'example',
          'account_id': 'a',
          'device_id': 'd',
          'token_type': 'Bearer',
        });
      case 'dashboard':
      case 'mihomo':
        expect(options.headers['Authorization'], 'Bearer fcs_example');
        if (action == 'mihomo') {
          expect(options.headers['X-Horizon-CF-Directions'], '1');
          if (waitForNodes) {
            waitForNodes = false;
            return ResponseBody.fromString(
              '',
              503,
              headers: {
                'retry-after': ['4'],
              },
            );
          }
          return ResponseBody.fromString(
            'mode: rule\nproxies: [{name: example, type: ss, server: example.com, port: 443}]\nproxy-groups: []\nrules: []\n',
            200,
            headers: {
              'x-horizon-subscription-version': [version],
              'x-horizon-profile-name': [Uri.encodeComponent('工作 + A')],
              'x-horizon-profile-mode': ['advanced'],
              'x-horizon-profile-source': ['device'],
            },
          );
        }
        result['ok'] = true;
      case 'expired':
        return ResponseBody.fromString('', 401);
      case 'redirect':
        return ResponseBody.fromString(
          '',
          302,
          headers: {
            'location': ['https://other.example.com'],
          },
        );
      case 'receipt':
      case 'revoke':
        expect(options.headers['Authorization'], 'Bearer fcs_example');
        if (action == 'receipt') {
          receipts.add(body!['status']!);
          if (body['status'] == 'applied' && !applied.isCompleted) {
            applied.complete();
          }
        }
        result['status'] = action == 'receipt' ? body!['status']! : 'revoked';
      default:
        fail('Unexpected endpoint');
    }
    return ResponseBody.fromString(
      jsonEncode(result),
      200,
      headers: {
        Headers.contentTypeHeader: [Headers.jsonContentType],
      },
    );
  }

  @override
  void close({bool force = false}) {}
}

Future<ConnectAccess> openTestDevice() async {
  final service = TestConnectService();
  final client = ConnectClient(
    adapter: service,
    openBrowser: (_) async {
      final redirect = Uri.parse(service.prepared['redirect_uri']!).replace(
        queryParameters: {
          'state': service.prepared['state']!,
          'iss': issuer,
          'code': 'valid',
        },
      );
      final http = HttpClient()..findProxy = (_) => 'DIRECT';
      try {
        final result = await (await http.getUrl(redirect)).close();
        await result.drain<void>();
        return result.statusCode == 200;
      } finally {
        http.close(force: true);
      }
    },
  );
  return ConnectAccess(
    client,
    await client.authorize(ConnectIntent.manual(issuer)),
    adapter: service,
  );
}
