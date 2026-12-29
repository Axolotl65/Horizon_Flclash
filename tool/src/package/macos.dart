import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;

import 'context.dart';
import 'steps.dart';

const macosProductsPath = 'build/macos/Build/Products/Release';

// Xcode symbols and the Dart plugin registrant can embed absolute paths.
Future<void> checkMacBundlePaths(String bundle) async {
  final home = Platform.environment['HOME'];
  if (home == null || home.isEmpty) {
    throw const PackageError('HOME is required to check macOS build paths');
  }
  final scan = await Process.run(
    '/usr/bin/grep',
    ['-ralF', '--', '$home/', bundle],
    environment: const {'LC_ALL': 'C'},
  );
  if (scan.exitCode == 0) {
    throw const PackageError(
      'Bundle contains a home directory path. Rebuild in a clean temporary directory outside HOME.',
    );
  }
  if (scan.exitCode != 1) {
    throw const PackageError('Could not inspect macOS bundle paths');
  }
}

/// appdmg writes the window layout into `.DS_Store` itself, so packaging
/// never drives Finder.
TargetPlan planDmg(PackageContext context) {
  final config = context.makeConfig('dmg');
  final name = context.assetName(context.arch, 'dmg');
  final stage = context.stagingPath('dmg');
  final spec = p.join(stage, 'appdmg.json');
  final output = context.outputPath(name);

  return TargetPlan(
    steps: [
      Task(
        'copy the .app from $macosProductsPath into $stage and write $spec',
        () async {
          await recreateDirectory(stage);
          final apps = Directory(
            context.path(macosProductsPath),
          ).listSync().where((entity) => entity.path.endsWith('.app')).toList();
          if (apps.length != 1) {
            throw PackageError(
              '$macosProductsPath holds ${apps.length} .app bundles, expected 1',
            );
          }
          await checkMacBundlePaths(apps.single.path);
          await Command('cp', [
            '-RH',
            apps.single.path,
            stage,
          ]).run(verbose: false);
          File(spec).writeAsStringSync(jsonEncode(config));
          final previous = File(output);
          if (previous.existsSync()) previous.deleteSync();
        },
      ),
      Command('appdmg', [spec, output]),
    ],
    artifacts: [PlannedArtifact(name: name, arch: context.arch)],
  );
}
