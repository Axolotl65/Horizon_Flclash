import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:crypto/crypto.dart';
import 'package:dio/dio.dart';
import 'package:dio/io.dart';
import 'package:flutter/foundation.dart' show visibleForTesting;
import 'package:url_launcher/url_launcher.dart';

final _opaque = RegExp(r'^[a-zA-Z0-9_-]{1,512}$');
final _domain = RegExp(
  r'^https://(?:[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?\.)+[a-z]{2,63}(?::[0-9]{1,5})?$',
);

Map<String, String>? _uniqueQuery(Uri uri) {
  try {
    final query = uri.queryParametersAll;
    if (query.values.any((v) => v.length != 1) ||
        query.length != uri.query.split('&').length) {
      return null;
    }
    return query.map((key, values) => MapEntry(key, values.single));
  } on FormatException {
    return null;
  } on ArgumentError {
    return null;
  }
}

/// Parsing and displaying an untrusted link must never contact the issuer.
class ConnectIntent {
  final String issuer;
  final String? request;
  const ConnectIntent._(this.issuer, this.request);

  bool get pairing => request?.startsWith('pair_') == true;

  static bool _validOrigin(String value) {
    if (!_domain.hasMatch(value)) return false;
    final uri = Uri.tryParse(value);
    return uri != null &&
        uri.host.length <= 253 &&
        !const {
          'localhost',
          'local',
          'internal',
          'lan',
          'home',
          'arpa',
          'onion',
        }.contains(uri.host.split('.').last) &&
        uri.port > 0 &&
        uri.port <= 65535 &&
        value == uri.origin;
  }

  factory ConnectIntent.manual(String origin) {
    final value = origin.trim().toLowerCase();
    if (!_validOrigin(value)) throw const FormatException('Invalid issuer');
    return ConnectIntent._(value, null);
  }

  static ConnectIntent? tryParse(Uri uri) {
    if (uri.scheme != 'flclash-sub' ||
        uri.authority != 'connect' ||
        uri.path.isNotEmpty ||
        uri.hasFragment) {
      return null;
    }
    final query = _uniqueQuery(uri);
    final origin = query?['issuer'];
    final request = query?['request'];
    if (query?.length != 2 ||
        origin == null ||
        !_validOrigin(origin) ||
        request == null ||
        !_opaque.hasMatch(request)) {
      return null;
    }
    // Canonical unpadded base64url of 32 bytes, as minted by the issuer.
    if (request.startsWith('pair_') &&
        !RegExp(
          r'^pair_[a-zA-Z0-9_-]{42}[AEIMQUYcgkosw048]$',
        ).hasMatch(request)) {
      return null;
    }
    return ConnectIntent._(origin, request);
  }

  factory ConnectIntent.parse(Uri uri) =>
      tryParse(uri) ?? (throw const FormatException('Invalid connection link'));
}

class ConnectException implements Exception {
  final String code;
  const ConnectException(this.code);
  @override
  String toString() => 'ConnectException($code)';
}

const _invalid = ConnectException('invalid_response');

class ConnectTokens {
  final String issuer, accessToken, refreshToken, deviceId, username, accountId;
  final DateTime expiresAt;
  final Set<String> capabilities;

  const ConnectTokens._(
    this.issuer,
    this.capabilities,
    this.accessToken,
    this.refreshToken,
    this.deviceId,
    this.username,
    this.accountId,
    this.expiresAt,
  );

  // The access token never survives a process restart.
  String encodeForSecureStorage() => jsonEncode({
    'issuer': issuer,
    'capabilities': capabilities.toList(),
    'refresh_token': refreshToken,
    'device_id': deviceId,
    'username': username,
    'account_id': accountId,
  });

  factory ConnectTokens.restore(String record) {
    if (jsonDecode(record)
        case {
          'issuer': final String origin,
          'capabilities': final List caps,
          'refresh_token': final String refresh,
          'device_id': final String device,
          'username': final String user,
          'account_id': final String account,
        }
        when ConnectIntent._validOrigin(origin) &&
            caps.every((c) => c is String) &&
            caps.contains('profile') &&
            _validRefresh(refresh) &&
            _opaque.hasMatch(device) &&
            user.trim().isNotEmpty &&
            account.trim().isNotEmpty) {
      return ConnectTokens._(
        origin,
        Set.unmodifiable(caps.cast<String>()),
        '',
        refresh,
        device,
        user,
        account,
        DateTime.fromMillisecondsSinceEpoch(0, isUtc: true),
      );
    }
    throw const FormatException('Invalid device credentials');
  }
}

bool _validRefresh(String value) =>
    value.startsWith('fcr_') && value.length > 4 && _opaque.hasMatch(value);

String _base64(List<int> bytes) => base64Url.encode(bytes).replaceAll('=', '');

String _secret() {
  final random = Random.secure();
  return _base64(List.generate(32, (_) => random.nextInt(256)));
}

// Only the default IPv4 Fake-IP range is delegated to the TUN resolver.
// IPv6 ULA cannot be distinguished from private addresses and stays blocked.
@visibleForTesting
bool connectAddressAllowed(InternetAddress address) {
  final b = address.rawAddress;
  if (address.type == InternetAddressType.IPv6) {
    // Global unicast, excluding special-use, documentation and 6to4.
    return (b[0] & 0xe0) == 0x20 &&
        !(b[0] == 0x20 &&
            b[1] == 0x01 &&
            (b[2] < 2 || (b[2] == 0x0d && b[3] == 0xb8))) &&
        !(b[0] == 0x20 && b[1] == 0x02) &&
        !(b[0] == 0x3f && b[1] == 0xff && b[2] < 0x10);
  }
  if (address.type != InternetAddressType.IPv4) return false;
  return switch (b[0]) {
    0 || 10 || 127 || >= 224 => false,
    100 => b[1] < 64 || b[1] >= 128,
    169 => b[1] != 254,
    172 => b[1] < 16 || b[1] >= 32,
    192 =>
      b[1] != 168 &&
          !(b[1] == 0 && (b[2] == 0 || b[2] == 2)) &&
          !(b[1] == 88 && b[2] == 99),
    198 => !(b[1] == 51 && b[2] == 100),
    203 => !(b[1] == 0 && b[2] == 113),
    _ => true,
  };
}

Future<ConnectionTask<Socket>> _connectSocket(
  Uri uri,
  String? proxyHost,
  int? proxyPort,
) async {
  if (uri.scheme != 'https' ||
      uri.userInfo.isNotEmpty ||
      !ConnectIntent._validOrigin(uri.origin)) {
    throw const SocketException('Invalid service origin');
  }
  if (proxyHost != null) {
    // Preserve the local core's remote DNS policy. HttpClient performs
    // CONNECT and verifies TLS against the original hostname.
    if ((proxyHost != 'localhost' && proxyHost != '127.0.0.1') ||
        proxyPort == null) {
      throw const SocketException('Unsupported proxy');
    }
    return Socket.startConnect(InternetAddress.loopbackIPv4, proxyPort);
  }

  final resolved = await InternetAddress.lookup(
    uri.host,
  ).timeout(const Duration(seconds: 8));
  final targets = resolved.where(connectAddressAllowed).toList();
  if (targets.isEmpty) throw const SocketException('No public service address');
  ConnectionTask<Socket>? active;
  var cancelled = false;
  Future<Socket> dial() async {
    for (final target in targets) {
      if (cancelled) break;
      try {
        final task = active = await Socket.startConnect(target, uri.port);
        if (cancelled) task.cancel();
        final tcp = await task.socket.timeout(
          const Duration(seconds: 4),
          onTimeout: () {
            task.cancel();
            throw const SocketException('Connection timed out');
          },
        );
        // A custom HttpClient connection factory must do its own direct TLS.
        // Pin the checked IP while preserving the issuer for SNI and validation.
        return await SecureSocket.secure(tcp, host: uri.host);
      } on SocketException {
        if (target == targets.last) rethrow;
      }
    }
    throw const SocketException('Connection cancelled');
  }

  return ConnectionTask.fromSocket(dial(), () {
    cancelled = true;
    active?.cancel();
  });
}

Dio createConnectDio() {
  final dio = Dio(
    BaseOptions(
      followRedirects: false,
      connectTimeout: const Duration(seconds: 12),
      sendTimeout: const Duration(seconds: 12),
      receiveTimeout: const Duration(seconds: 15),
    ),
  );
  dio.httpClientAdapter = IOHttpClientAdapter(
    createHttpClient: () => HttpClient()
      ..badCertificateCallback = null
      ..connectionFactory = _connectSocket,
  );
  return dio;
}

class ConnectClient {
  final Dio _dio;
  final Future<bool> Function(Uri) _open;
  final _refreshing = <(String, String), Future<ConnectTokens>>{};
  Completer<String?>? _pending;

  ConnectClient({
    HttpClientAdapter? adapter,
    Future<bool> Function(Uri)? openBrowser,
  }) : _open =
           openBrowser ??
           ((uri) => launchUrl(uri, mode: LaunchMode.externalApplication)),
       _dio = createConnectDio() {
    if (adapter != null) _dio.httpClientAdapter = adapter;
  }

  Future<Map<String, dynamic>> _call(
    String issuer,
    String action, {
    Map<String, Object>? body,
    String? bearer,
  }) async {
    try {
      final result = await _dio.request<Object>(
        '$issuer/api/v1/connect/$action',
        data: body,
        options: Options(
          validateStatus: (status) => status == 200,
          receiveDataWhenStatusError: action != 'device-mode',
          method: body == null ? 'GET' : 'POST',
          contentType: action == 'token'
              ? Headers.formUrlEncodedContentType
              : Headers.jsonContentType,
          headers: {if (bearer != null) 'Authorization': 'Bearer $bearer'},
        ),
      );
      if (result.data case final Map<String, dynamic> json) return json;
      throw _invalid;
    } on DioException catch (error) {
      final status = error.response?.statusCode;
      if (status == 401 || status == 403) {
        throw const ConnectException('unauthorized');
      }
      if (action == 'device-mode') {
        if (status == 409) throw const ConnectException('version_conflict');
        if (status == 404) throw const ConnectException('unsupported');
      }
      if (status == 400) throw const ConnectException('invalid_grant');
      throw const ConnectException('request_failed');
    }
  }

  void cancel() {
    final pending = _pending;
    if (pending != null && !pending.isCompleted) pending.complete(null);
  }

  Future<Set<String>> _capabilities(String issuer) async {
    final metadata = await _call(issuer, 'metadata');
    final caps = metadata['capabilities'];
    if (metadata['issuer'] != issuer ||
        metadata['version'] != 1 ||
        caps is! List ||
        !caps.every((c) => c is String) ||
        !caps.contains('profile')) {
      throw _invalid;
    }
    return Set.unmodifiable(caps.cast<String>());
  }

  Future<Set<String>> pairingCapabilities(ConnectIntent intent) async {
    if (!intent.pairing) throw const ConnectException('invalid_request');
    final caps = await _capabilities(intent.issuer);
    if (!caps.contains('pairing')) throw const ConnectException('unsupported');
    return caps;
  }

  Future<ConnectTokens> pair(ConnectIntent intent, String code) async {
    if (!RegExp(r'^[0-9]{6}$').hasMatch(code)) {
      throw const ConnectException('invalid_code');
    }
    final caps = await pairingCapabilities(intent);
    final platform = Platform.operatingSystem;
    return _token(intent.issuer, caps, {
      'grant_type': 'urn:horizon:grant-type:pairing',
      'request': intent.request!,
      'code': code,
      'name': 'FlClash ($platform)',
      'platform': platform,
    });
  }

  Future<void> reusePairing(ConnectIntent intent, ConnectTokens tokens) async {
    if (!intent.pairing || intent.issuer != tokens.issuer) {
      throw const ConnectException('invalid_target');
    }
    final data = await _call(
      tokens.issuer,
      'pairings/reuse',
      bearer: tokens.accessToken,
      body: {'request': intent.request!},
    );
    if (data['device_id'] != tokens.deviceId || data['plan_id'] is! String) {
      throw _invalid;
    }
  }

  // Retire the browser callback once manual and legacy web launches migrate.
  Future<ConnectTokens> authorize(ConnectIntent intent, {String? name}) async {
    if (intent.pairing) throw const ConnectException('invalid_request');
    if (_pending != null) throw const ConnectException('busy');
    final pending = _pending = Completer<String?>();
    void checkActive() {
      if (pending.isCompleted) throw const ConnectException('cancelled');
    }

    HttpServer? server;
    final issuer = intent.issuer;
    try {
      final caps = await _capabilities(issuer);
      checkActive();
      server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      checkActive();
      if (server.port < 1024) throw const ConnectException('callback_failed');
      final redirect = Uri.parse('http://127.0.0.1:${server.port}/callback');
      final state = _secret();
      final verifier = _secret();
      final platform = Platform.operatingSystem;
      final prepared = await _call(
        issuer,
        'prepare',
        body: {
          if (intent.request != null) 'request': intent.request!,
          'client_id': 'flclash-sub',
          'issuer': issuer,
          'name': name ?? 'FlClash ($platform)',
          'platform': platform,
          'state': state,
          'redirect_uri': '$redirect',
          'code_challenge': _base64(
            sha256.convert(ascii.encode(verifier)).bytes,
          ),
          'code_challenge_method': 'S256',
        },
      );
      checkActive();
      final id = prepared['request'];
      if (id is! String ||
          !_opaque.hasMatch(id) ||
          (intent.request != null && id != intent.request)) {
        throw _invalid;
      }
      server.listen(
        (request) => _callback(request, redirect, issuer, state, pending),
        onError: (Object error) => cancel(),
      );
      if (intent.request == null || prepared['return_to_tab'] != true) {
        final browser = Uri.parse(
          '$issuer/app/workspace/overview',
        ).replace(queryParameters: {'connect': id});
        if (!await _open(browser)) {
          throw const ConnectException('browser_failed');
        }
      }
      final code = await pending.future.timeout(const Duration(minutes: 5));
      if (code == null) throw const ConnectException('cancelled');
      if (code.isEmpty) throw const ConnectException('access_denied');
      return await _token(issuer, caps, {
        'grant_type': 'authorization_code',
        'code': code,
        'redirect_uri': '$redirect',
        'code_verifier': verifier,
      });
    } on TimeoutException {
      throw const ConnectException('timeout');
    } on ConnectException {
      rethrow;
    } on Exception {
      throw const ConnectException('authorization_failed');
    } finally {
      _pending = null;
      await server?.close(force: true);
    }
  }

  Future<void> _callback(
    HttpRequest request,
    Uri redirect,
    String issuer,
    String state,
    Completer<String?> pending,
  ) async {
    final query = _uniqueQuery(request.uri);
    final code = query?['code'];
    final valid =
        !pending.isCompleted &&
        request.method == 'GET' &&
        request.headers.host == redirect.host &&
        request.headers.port == redirect.port &&
        request.uri.path == redirect.path &&
        !request.uri.hasAuthority &&
        !request.uri.hasFragment &&
        query?.length == 3 &&
        query?['state'] == state &&
        query?['iss'] == issuer &&
        (code != null
            ? _opaque.hasMatch(code)
            : query?['error']?.isNotEmpty == true);
    final response = request.response;
    response.headers
      ..set('Cache-Control', 'no-store')
      ..set('Referrer-Policy', 'no-referrer')
      ..set('X-Content-Type-Options', 'nosniff')
      ..set(
        'Content-Security-Policy',
        "default-src 'none'; style-src 'unsafe-inline'; frame-ancestors 'none'; base-uri 'none'; form-action 'none'",
      )
      ..contentType = ContentType.html;
    response.statusCode = valid ? 200 : 400;
    response.write(connectionResultPage(valid: valid, approved: code != null));
    try {
      await response.close();
    } on IOException {
      // The browser may close the tab once it has sent the callback.
    }
    if (valid && !pending.isCompleted) pending.complete(code ?? '');
  }

  Future<ConnectTokens> _token(
    String issuer,
    Set<String> capabilities,
    Map<String, String> form,
  ) async {
    final data = await _call(
      issuer,
      'token',
      body: {'client_id': 'flclash-sub', ...form},
    );
    String field(String key) {
      final value = data[key];
      if (value is! String || value.trim().isEmpty) throw _invalid;
      return value;
    }

    final expires = data['expires_in'];
    final access = field('access_token');
    final refresh = field('refresh_token');
    final device = field('device_id');
    if (data['token_type'] != 'Bearer' ||
        !_validRefresh(refresh) ||
        !_opaque.hasMatch(device) ||
        !access.startsWith('fcs_') ||
        !_opaque.hasMatch(access) ||
        expires is! int ||
        expires <= 0 ||
        expires > 31536000) {
      throw _invalid;
    }
    return ConnectTokens._(
      issuer,
      capabilities,
      access,
      refresh,
      device,
      field('username'),
      field('account_id'),
      DateTime.now().toUtc().add(Duration(seconds: expires)),
    );
  }

  Future<ConnectTokens> refresh(ConnectTokens tokens) {
    final key = (tokens.issuer, tokens.refreshToken);
    return _refreshing.putIfAbsent(key, () async {
      try {
        final next = await _token(tokens.issuer, tokens.capabilities, {
          'grant_type': 'refresh_token',
          'refresh_token': tokens.refreshToken,
        });
        if (next.deviceId != tokens.deviceId ||
            next.accountId != tokens.accountId ||
            next.refreshToken == tokens.refreshToken) {
          throw const ConnectException('invalid_grant');
        }
        return next;
      } finally {
        unawaited(_refreshing.remove(key));
      }
    });
  }

  Future<void> revoke(ConnectTokens tokens) async {
    final result = await _call(
      tokens.issuer,
      'revoke',
      body: {},
      bearer: tokens.accessToken,
    );
    if (result['status'] != 'revoked') throw _invalid;
  }

  Future<int> switchDeviceMode(
    ConnectTokens tokens, {
    required String mode,
    required int version,
  }) async {
    final result = await _call(
      tokens.issuer,
      'device-mode',
      body: {'mode': mode, 'version': version},
      bearer: tokens.accessToken,
    );
    final next = result['version'];
    if (result['mode'] != mode ||
        next is! int ||
        next <= 0 ||
        (next != version && next != version + 1)) {
      throw _invalid;
    }
    return next;
  }

  Future<void> receipt(
    ConnectTokens tokens, {
    required String status,
    required String revision,
  }) async {
    if (!tokens.capabilities.contains('receipts')) {
      throw const ConnectException('unsupported');
    }
    if (!const {
      'downloaded',
      'applied',
      'verified',
      'failed',
    }.contains(status)) {
      throw const ConnectException('invalid_status');
    }
    final result = await _call(
      tokens.issuer,
      'receipt',
      body: {'status': status, 'revision': revision},
      bearer: tokens.accessToken,
    );
    if (result['status'] != status) throw _invalid;
  }
}

// The browser returns only a foreground signal. Never copy authorization
// parameters, issuer or request identifiers into this page or the return URI.
const subscriptionReturnUri = 'flclash-sub://return';

String connectionResultPage({required bool valid, required bool approved}) {
  final title = !valid
      ? '连接请求无效'
      : approved
      ? '已收到授权'
      : '已取消授权';
  final hint = valid && approved ? '请返回应用，确认并应用配置。' : '可以返回应用重新连接。';
  return '''<!doctype html>
<html lang="zh-CN"><head><meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<title>FlClash</title><style>
:root{color-scheme:light dark;font:16px/1.55 system-ui,sans-serif}
body{margin:0;display:grid;min-height:88svh;place-items:center}
main{padding:24px;text-align:center}h1{font-size:24px;margin:0}
p{color:light-dark(#56565f,#bdbdc6);margin:8px 0 26px}
a{display:inline-block;background:#1861d5;color:white;border-radius:24px;padding:12px 30px;font-weight:600;text-decoration:none}
a:focus-visible{outline:3px solid;outline-color:CanvasText;outline-offset:4px}
small{display:block;margin-top:18px;font-size:13px}
</style></head><body><main><h1>$title</h1><p>$hint</p>
<a href="$subscriptionReturnUri">返回 FlClash</a>
<small>若无法打开，请手动切回应用。</small></main></body></html>''';
}
