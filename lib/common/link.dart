import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:rust_api/link.dart';

import 'constant.dart';
import '../my_plan/connect_protocol.dart';
import 'protocol.dart';
import 'string.dart';

String? profileUrlFromQrCodes(Iterable<String?> values) {
  for (final value in values) {
    final text = value?.trim();
    if (text == null || text.isEmpty || _linkControls.hasMatch(text)) {
      continue;
    }
    if (text.isUrl || text.isShareLink) {
      return text;
    }
    final uri = Uri.tryParse(text);
    if (uri == null || !protocolSchemes.contains(uri.scheme)) {
      continue;
    }
    if (uri.scheme == 'flclash-sub') {
      if (ConnectIntent.tryParse(uri) != null) return text;
      continue;
    }
    final url = _installConfigUrl(uri);
    if (url != null) {
      return url;
    }
  }
  return null;
}

final _linkControls = RegExp(r'[\x00-\x1f\x7f\u202a-\u202e\u2066-\u2069]');

String? _installConfigUrl(Uri uri) {
  if (uri.host != 'install-config') {
    return null;
  }
  final value = uri.queryParametersAll['url']?.singleOrNull;
  if (value == null || _linkControls.hasMatch(value)) return null;
  final url = value.trim();
  return url.isUrl || url.isShareLink ? url : null;
}

const _linkChannel = MethodChannel('$packageName/link');

/// The links Android hands MainActivity. The plugin holds those that come
/// before `takeLinks` and pushes the rest, holding again any nobody takes.
@visibleForTesting
Stream<Uri> androidLinks([MethodChannel channel = _linkChannel]) {
  late final StreamController<Uri> controller;
  void add(Object? link) {
    final uri = link is String ? Uri.tryParse(link) : null;
    if (uri != null) {
      controller.add(uri);
    }
  }

  controller = StreamController<Uri>(
    onListen: () async {
      channel.setMethodCallHandler((call) async {
        if (call.method != 'link') {
          throw MissingPluginException();
        }
        add(call.arguments);
      });
      final pending = await channel.invokeListMethod<String>('takeLinks');
      pending?.forEach(add);
    },
    onCancel: () {
      channel.setMethodCallHandler(null);
      return controller.close();
    },
  );
  return controller.stream;
}

class LinkManager {
  static LinkManager? _instance;
  StreamSubscription? subscription;

  LinkManager._internal();

  @visibleForTesting
  Stream<Uri> Function() uriLinkStream = () =>
      Platform.isAndroid ? androidLinks() : desktopLinks();

  Future<void> initAppLinksListen(
    Function(String url) installConfigCallBack, {
    void Function(Uri)? onConnect,
    VoidCallback? onReturn,
  }) async {
    destroy();
    subscription = uriLinkStream().listen((uri) {
      if (uri.scheme == 'flclash-sub') {
        if (uri.toString() == subscriptionReturnUri) {
          onReturn?.call();
        } else if (ConnectIntent.tryParse(uri) != null) {
          onConnect?.call(uri);
        }
        return;
      }
      _handle(uri, installConfigCallBack);
    });
  }

  void _handle(Uri uri, Function(String url) installConfigCallBack) {
    if (!protocolSchemes.contains(uri.scheme)) {
      return;
    }
    final url = _installConfigUrl(uri);
    if (url != null) {
      installConfigCallBack(url);
    }
  }

  void destroy() {
    if (subscription != null) {
      subscription?.cancel();
      subscription = null;
    }
  }

  factory LinkManager() {
    _instance ??= LinkManager._internal();
    return _instance!;
  }
}

final linkManager = LinkManager();
