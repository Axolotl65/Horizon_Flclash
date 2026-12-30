import 'dart:convert';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:yaml/yaml.dart';
import 'connect_protocol.dart';

/// Only the refresh credential and its binding can enter secure storage.
final class ConnectAccess {
  final ConnectClient client;
  final Dio dio;
  ConnectTokens _tokens;
  bool _closed = false;
  Future<ConnectTokens>? _refreshing;
  bool get closed => _closed;
  void Function()? onExpired;
  Future<void> Function()? onCredentialsChanged;
  String get secureRecord => _tokens.encodeForSecureStorage();
  String get accountId => _tokens.accountId;
  String get deviceId => _tokens.deviceId;
  String get issuer => _tokens.issuer;
  String get username => _tokens.username;
  String get profileUrl => '$issuer/api/v1/connect/profiles/$deviceId/mihomo';

  ConnectAccess(this.client, this._tokens, {HttpClientAdapter? adapter})
    : dio = createConnectDio() {
    if (adapter != null) dio.httpClientAdapter = adapter;
    dio.interceptors.add(
      InterceptorsWrapper(
        onError: (error, handler) async {
          if (error.response?.statusCode == 401 &&
              error.requestOptions.headers['Authorization'] ==
                  'Bearer ${_tokens.accessToken}') {
            await closeLocal();
          }
          handler.next(error);
        },
        onRequest: (options, handler) async {
          final uri = options.uri;
          final userRequest =
              uri.path.startsWith('/api/v1/user/') &&
              (options.method == 'GET' ||
                  (options.method == 'PATCH' &&
                      uri.path == '/api/v1/user/routing-tree' &&
                      !uri.hasQuery &&
                      options.headers.containsKey(
                        'X-Horizon-Device-Version',
                      )) ||
                  (options.method == 'POST' &&
                      (uri.path == '/api/v1/user/privacy-audit' ||
                          uri.path == '/api/v1/user/routing-tree/preview' &&
                              !uri.hasQuery))) &&
              options.extra['connectDevice'] == deviceId;
          final profileRequest =
              options.method == 'GET' && uri.toString() == profileUrl;
          if (_closed ||
              uri.scheme != 'https' ||
              !uri.hasAuthority ||
              uri.origin != issuer ||
              uri.userInfo.isNotEmpty ||
              options.followRedirects ||
              uri.hasFragment ||
              options.headers.containsKey('Host') ||
              !(userRequest || profileRequest)) {
            handler.reject(
              DioException(
                requestOptions: options,
                error: const ConnectException('invalid_target'),
              ),
            );
            return;
          }
          try {
            final tokens = await _current();
            options.headers['Authorization'] = 'Bearer ${tokens.accessToken}';
            handler.next(options);
          } on ConnectException catch (error) {
            handler.reject(DioException(requestOptions: options, error: error));
          }
        },
      ),
    );
  }

  Future<void> closeLocal() async {
    if (_closed) return;
    _closed = true;
    dio.close(force: true);
    final cleanup = onCredentialsChanged?.call();
    onExpired?.call();
    await cleanup;
  }

  Future<ConnectTokens> _rotate() async {
    try {
      _tokens = await client.refresh(_tokens);
      if (!_closed) await onCredentialsChanged?.call();
      return _tokens;
    } on ConnectException catch (error) {
      if (error.code == 'invalid_grant' ||
          error.code == 'unauthorized' ||
          error.code == 'invalid_response') {
        await closeLocal();
      }
      rethrow;
    } finally {
      _refreshing = null;
    }
  }

  Future<ConnectTokens> _current() async {
    if (_closed) throw const ConnectException('revoked');
    if (_refreshing != null ||
        DateTime.now()
            .toUtc()
            .add(const Duration(seconds: 30))
            .isAfter(_tokens.expiresAt)) {
      await (_refreshing ??= _rotate());
    }
    if (_closed) throw const ConnectException('revoked');
    return _tokens;
  }

  Future<bool> reusePairing(ConnectIntent intent) async {
    if (_closed || issuer != intent.issuer) return false;
    await client.pairingCapabilities(intent);
    for (var attempt = 0; ; attempt++) {
      try {
        final sent = await _current();
        try {
          await client.reusePairing(intent, sent);
          return true;
        } on ConnectException catch (error) {
          if (error.code != 'unauthorized') rethrow;
          if (attempt > 0) {
            if (identical(sent, _tokens)) await closeLocal();
            return false;
          }
          if (identical(sent, _tokens)) await (_refreshing ??= _rotate());
        }
      } on ConnectException catch (error) {
        // A different account or an expired request cannot reuse this device.
        if (error.code == 'invalid_grant' || _closed) return false;
        rethrow;
      }
    }
  }

  Future<Response<Uint8List>> download(String url) async {
    if (url != profileUrl) throw const ConnectException('wrong_device');
    late Response<Uint8List> response;
    try {
      response = await dio.get<Uint8List>(
        url,
        options: Options(
          responseType: ResponseType.bytes,
          headers: const {
            'X-Horizon-CF-Directions': '1',
            'X-Horizon-Routes': '1',
          },
        ),
      );
    } on DioException catch (error) {
      if (error.response?.statusCode == 503 &&
          error.response?.headers.value('retry-after') != null) {
        throw const ConnectException('nodes_pending');
      }
      rethrow;
    }
    if (_closed) throw const ConnectException('revoked');
    return response;
  }

  Future<int> switchDeviceMode({
    required String mode,
    required int version,
  }) async {
    if ((mode != 'basic' && mode != 'advanced') || version <= 0) {
      throw const ConnectException('invalid_request');
    }
    final sent = await _current();
    try {
      final next = await client.switchDeviceMode(
        sent,
        mode: mode,
        version: version,
      );
      if (_closed) throw const ConnectException('revoked');
      return next;
    } on ConnectException catch (error) {
      if (error.code == 'unauthorized' && identical(sent, _tokens)) {
        await closeLocal();
      }
      rethrow;
    }
  }

  Future<bool> report(String status, String revision) async {
    if (!_tokens.capabilities.contains('receipts')) return false;
    ConnectTokens? sent;
    try {
      sent = await _current();
      await client.receipt(sent, status: status, revision: revision);
      return true;
    } on ConnectException catch (error) {
      if (error.code == 'unauthorized' && identical(sent, _tokens)) {
        await closeLocal();
      }
      // A lost receipt does not roll back a successful local application.
      return false;
    }
  }

  Future<bool> revoke() async {
    if (_closed) return false;
    _closed = true;
    dio.close(force: true);
    final cleanup = onCredentialsChanged?.call();
    try {
      // A refresh already accepted by the server invalidates the old bearer.
      var latest = await (_refreshing ?? Future.value(_tokens));
      if (!DateTime.now().toUtc().isBefore(latest.expiresAt)) {
        latest = await client.refresh(latest);
      }
      await client.revoke(latest);
      return true;
    } on ConnectException {
      return false;
    } finally {
      await cleanup;
    }
  }
}

/// The enhanced channel accepts the service's generated Mihomo subset.
/// Ordinary FlClash imports retain their native validation.
void validateConnectedProfile((Uint8List, String) input) {
  const invalid = FormatException('Unsupported managed profile');
  final Object? body;
  try {
    body = loadYaml(utf8.decode(input.$1));
  } on YamlException {
    throw invalid;
  } on FormatException {
    throw invalid;
  }

  void checkKeys(Object? value, Set<String> keys) {
    if (value is! Map || !value.keys.every(keys.contains)) throw invalid;
  }

  if (body is! Map ||
      body['mode'] != 'rule' ||
      body['proxies'] is! List ||
      body['rules'] is! List ||
      body['proxy-groups'] is! List) {
    throw invalid;
  }
  if ((body['proxies'] as List).isEmpty) {
    throw const ConnectException('nodes_pending');
  }
  checkKeys(body, const {
    'mode',
    'ipv6',
    'listeners',
    'proxies',
    'proxy-groups',
    'rule-providers',
    'dns',
    'tun',
    'sub-rules',
    'rules',
    'x-horizon-protected-rule-count',
    'x-horizon-cf-candidates',
    'x-horizon-routes',
  });
  if (body.containsKey('dns')) {
    checkKeys(body['dns'], const {
      'enable',
      'ipv6',
      'use-system-hosts',
      'enhanced-mode',
      'fake-ip-range',
      'fake-ip-range6',
      'fake-ip-filter-mode',
      'fake-ip-filter',
      'default-nameserver',
      'nameserver',
      'fallback-lazy-query',
      'prefer-h3',
      'respect-rules',
      'proxy-server-nameserver',
      'direct-nameserver',
      'direct-nameserver-follow-policy',
      'nameserver-policy',
      'fallback',
      'fallback-filter',
    });
  }
  if (body.containsKey('tun')) {
    checkKeys(body['tun'], const {
      'enable',
      'stack',
      'auto-route',
      'auto-detect-interface',
      'strict-route',
      'dns-hijack',
    });
    final hijack = body['tun']['dns-hijack'];
    if (hijack is! List ||
        !hijack.every(const {'any:53', 'tcp://any:53'}.contains)) {
      throw invalid;
    }
  }
  for (final node in body['proxies']) {
    checkKeys(node, const {
      'name',
      'type',
      'server',
      'port',
      'port-range',
      'username',
      'password',
      'cipher',
      'udp',
      'udp-over-tcp',
      'udp-over-tcp-version',
      'dialer-proxy',
      'ip-version',
      'transport',
      'multiplexing',
      'handshake-mode',
      'traffic-pattern',
      'tls',
      'sni',
      'skip-cert-verify',
      'fingerprint',
      'alpn',
      'alterId',
      'client-fingerprint',
      'down',
      'encryption',
      'flow',
      'grpc-opts',
      'h2-opts',
      'http-opts',
      'ip',
      'ipv6',
      'mtu',
      'network',
      'obfs',
      'obfs-password',
      'packet-encoding',
      'pre-shared-key',
      'private-key',
      'public-key',
      'reality-opts',
      'servername',
      'up',
      'uuid',
      'ws-opts',
      'x-horizon-cf',
      'xhttp-opts',
      'congestion-controller',
      'udp-over-stream',
      'udp-relay-mode',
    });
    if (!const {
      'ss',
      'mieru',
      'socks5',
      'http',
      'vless',
      'vmess',
      'trojan',
      'hysteria2',
      'wireguard',
      'tuic',
      'anytls',
    }.contains(node['type'])) {
      throw invalid;
    }
  }
  for (final group in body['proxy-groups']) {
    checkKeys(group, const {
      'name',
      'type',
      'proxies',
      'url',
      'interval',
      'timeout',
      'lazy',
    });
    if (!const {'select', 'fallback'}.contains(group['type']) ||
        (group['url'] != null &&
            group['url'] != 'https://www.gstatic.com/generate_204')) {
      throw invalid;
    }
  }
  final providers = body['rule-providers'];
  if (providers != null) {
    if (providers is! Map) throw invalid;
    for (final entry in providers.entries) {
      final provider = entry.value;
      if (provider is! Map) throw invalid;
      if (provider['type'] == 'inline') {
        checkKeys(provider, const {'type', 'behavior', 'format', 'payload'});
        continue;
      }
      checkKeys(provider, const {
        'type',
        'behavior',
        'format',
        'url',
        'path',
        'interval',
      });
      final url = Uri.tryParse(provider['url']?.toString() ?? '');
      final path = provider['path'];
      if (provider['type'] != 'http' ||
          url == null ||
          url.scheme != 'https' ||
          url.host.isEmpty ||
          url.userInfo.isNotEmpty ||
          url.hasFragment ||
          (url.origin != input.$2 &&
              !(url.origin == 'https://raw.githubusercontent.com' &&
                  url.path.startsWith('/MetaCubeX/meta-rules-dat/'))) ||
          path is! String ||
          !RegExp(
            r'^\./rulesets/[A-Za-z0-9_.-]+\.(mrs|list)$',
          ).hasMatch(path) ||
          path !=
              './rulesets/${entry.key}.${provider['format'] == 'text' ? 'list' : 'mrs'}') {
        throw invalid;
      }
    }
  }
  final listeners = body['listeners'];
  if (listeners != null) {
    if (listeners is! List) throw invalid;
    for (final listener in listeners) {
      checkKeys(listener, const {
        'name',
        'type',
        'listen',
        'port',
        'rule',
        'udp',
      });
      if (listener['type'] != 'mixed' ||
          !const {'127.0.0.1', '::1'}.contains(listener['listen'])) {
        throw invalid;
      }
    }
  }
}
