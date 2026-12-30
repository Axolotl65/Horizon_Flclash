import 'dart:io';

import 'package:fl_clash/core/controller.dart';
import 'package:fl_clash/core/interface.dart';
import 'package:fl_clash/enum/enum.dart';
import 'package:fl_clash/models/models.dart';
import 'package:fl_clash/my_plan/cf_optimizer.dart';
import 'package:fl_clash/my_plan/managed_surface.dart';
import 'package:fl_clash/my_plan/horizon_takeover.dart';
import 'package:fl_clash/my_plan/port_state.dart';
import 'package:fl_clash/my_plan/ports.dart';
import 'package:fl_clash/providers/providers.dart';
import 'package:fl_clash/state.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:yaml/yaml.dart';

import '../helpers/app_paths.dart';
import '../helpers/preferences.dart';
import '../helpers/test_profiles.dart';

class _Core extends Fake implements CoreHandlerInterface {
  final pushes = <SetupParams>[];

  @override
  Future<ProfileBase> getProfileBase(String path) async =>
      const ProfileBase(config: {}, digest: 'same-subscription');

  @override
  Future<void> setupConfig(SetupParams params) async => pushes.add(params);

  @override
  Future<ProxiesData> getProxies() async =>
      const ProxiesData(proxies: {}, all: []);

  @override
  Future<List<ExternalProvider>> getExternalProviders() async => [];
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test(
    'switching transport pushes a new overlay and keeps the selected route',
    () async {
      final temp = await Directory.systemTemp.createTemp('cf-apply-');
      addTearDown(() => temp.delete(recursive: true));
      await useAppPaths(temp);
      await mockPreferences();
      globalState.packageInfo = PackageInfo(
        appName: 'FlClash',
        packageName: 'test',
        version: '0.0.0',
        buildNumber: '0',
      );
      final profile = Profile.normal(
        url: 'https://panel.example.test/api/v1/connect/profiles/demo/mihomo',
      ).copyWith(selectedMap: {'PROXY': 'edge'});
      const source = 'proxies: []\n';
      await (await profile.file).writeAsString(source);
      await MyPlanCfHeaderCache.instance.save(
        profileId: profile.id,
        metadata: const MyPlanCfSubscriptionMetadata(mode: 'opt_in'),
      );
      final core = _Core();
      var advanced = true;
      final container = ProviderContainer(
        overrides: [
          profilesProvider.overrideWith(() => TestProfiles([profile])),
          currentProfileIdProvider.overrideWithBuild((_, _) => profile.id),
          myPlanManagedActiveProvider.overrideWithValue(true),
          effectiveTunProvider.overrideWithValue(false),
          horizonAdvancedProvider.overrideWith((_) => advanced),
          coreHandlerProvider.overrideWithValue(CoreController.scoped(core)),
          setupStateProvider.overrideWith(
            (_, id) => SetupState(
              profileId: id,
              profileLastUpdateDate: null,
              profileType: ProfileType.url,
              rules: const [],
              proxyGroups: const [],
              addedRules: const [],
              script: null,
              overrides: const ProfileOverrides(),
            ),
          ),
        ],
      );
      addTearDown(container.dispose);
      globalState.container = container;
      final setup = container.read(setupActionProvider.notifier);
      final fingerprints = <String?>[];
      for (final (transport, enabled) in [
        (CfTransport.preferH3, true),
        (CfTransport.h3, true),
        (CfTransport.h2, true),
        (CfTransport.h2, false),
        (CfTransport.h2, true),
        (CfTransport.preferH3, true),
      ]) {
        if (advanced != enabled) {
          advanced = enabled;
          container.invalidate(horizonAdvancedProvider);
        }
        container
            .read(myPlanPortSettingsProvider.notifier)
            .update(
              (state) => state.withOptimizer(
                profile.id,
                CfOptimizerSettings(transport: transport),
              ),
            );
        expect(await setup.inputsApplied(), isFalse);
        expect(await setup.applyProfile(silence: true), isTrue);
        expect(await setup.inputsApplied(), isTrue);
        fingerprints.add(globalState.lastConfigMd5);
      }
      expect(fingerprints.toSet(), hasLength(3));
      expect(fingerprints.first, fingerprints.last);
      expect(
        core.pushes.map(
          (p) => loadYaml(p.base!.overlay)[cfTransportOverrideKey],
        ),
        [null, 'h3', 'h2', null, 'h2', null],
      );
      expect(
        core.pushes.every((p) => p.selectedMap['PROXY'] == 'edge'),
        isTrue,
      );
      expect(await (await profile.file).readAsString(), source);
    },
  );
}
