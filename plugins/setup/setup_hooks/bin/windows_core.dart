import 'dart:io';

import 'package:setup_hooks/src/build_cache.dart';
import 'package:setup_hooks/src/go_builder.dart';
import 'package:setup_hooks/src/options.dart';
import 'package:setup_hooks/src/target.dart';

Future<void> main() async {
  final root = Directory.current.path;
  final config = BuildConfig.load(rootDir: root);
  if (File(
        '${config.coreDir}/Clash.Meta/component/ca/ca-certificates.crt',
      ).lengthSync() ==
      0) {
    throw StateError('Prepare the verified CA bundle before building');
  }
  await GoBuilder(
    rootDir: root,
    config: config,
    cache: BuildCache(rootDir: root),
    notice: BuildNotice(),
  ).build(Target.windowsAmd64);
}
