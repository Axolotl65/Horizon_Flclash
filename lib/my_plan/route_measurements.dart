import 'dart:convert';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:fl_clash/providers/providers.dart';
import 'package:flutter/foundation.dart' show compute;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:yaml/yaml.dart';

import 'profile_integrity.dart';
import 'subscription_sync.dart';

typedef RoutePath = ({String entry, String? exit});

Map<String, RoutePath> readRoutePaths((Uint8List, String) input) {
  final (bytes, digest) = input;
  if (sha256.convert(bytes).toString() != digest) return {};
  final yaml = loadYaml(utf8.decode(bytes));
  if (yaml case {
    'x-horizon-routes': final List paths,
    'proxies': final List proxies,
  }) {
    final leaves = {
      for (final proxy in proxies)
        if (proxy case {'name': final String name}) name,
    };
    return {
      for (final path in paths)
        if (path case {
          'name': final String name,
          'entry': final String entry,
        } when leaves.contains(name) && entry.isNotEmpty)
          name: (entry: entry, exit: path['exit'] as String?),
    };
  }
  return {};
}

final routePathsProvider = FutureProvider.autoDispose<Map<String, RoutePath>>((
  ref,
) async {
  if (ref.watch(myPlanAppliedSubscriptionProvider) == null ||
      !ref.watch(isStartProvider) ||
      ref.watch(suspendProvider) ||
      ref.watch(safeModeProvider)) {
    return {};
  }
  ref.watch(myPlanProfileIntegrityTickProvider);
  final baseline = ref.watch(myPlanSubscriptionSyncProvider)!.input;
  final profile = ref.watch(currentProfileProvider);
  if (profile == null || profile.url != baseline.url) return {};
  final bytes = await ref.watch(myPlanProfileBytesReaderProvider)(profile);
  if (bytes == null) return {};
  return compute(readRoutePaths, (bytes, baseline.yamlSha256));
}, retry: (_, _) => null);
