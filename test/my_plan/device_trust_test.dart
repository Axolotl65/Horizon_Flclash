import 'dart:io';

import 'package:fl_clash/common/common.dart';
import 'package:fl_clash/enum/enum.dart';
import 'package:fl_clash/models/models.dart';
import 'package:fl_clash/my_plan/cf_optimizer.dart';
import 'package:fl_clash/my_plan/device_trust.dart';
import 'package:fl_clash/my_plan/profile_integrity.dart';
import 'package:fl_clash/providers/providers.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../helpers/app_paths.dart';
import '../helpers/preferences.dart';
import '../helpers/test_profiles.dart';

class _RecordingDeleteProfilesAction extends ProfilesAction {
  final List<int> deletedIds = <int>[];

  @override
  Future<void> deleteProfile(int id) async {
    deletedIds.add(id);
    await ref.read(profilesProvider.notifier).del(id);
  }
}

class _TestableSystemAction extends SystemAction {
  Future<void> runCleanupExit(bool needSave) => cleanupExitResources(needSave);

  @override
  Future<void> savePreferences() async {}
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() async {
    SharedPreferences.setMockInitialValues(const {});
    MyPlanCfHeaderCache.instance.clearMemory();
  });

  group('MyPlanDeviceTrustStore', () {
    test(
      'defaults to untrusted with wipePending false on empty prefs',
      () async {
        final store = MyPlanDeviceTrustStore.instance;
        final state = await store.load();
        expect(state.trustedDevice, isFalse);
        expect(state.wipePending, isFalse);
        expect(state.managedProfileIds, isEmpty);

        final deleted = <int>[];
        final count = await store.wipeUntrustedProfilesIfNeeded(
          profiles: [
            Profile.normal(label: 'Horizon', url: 'https://proxy.example/sub'),
            Profile.normal(label: 'Personal', url: 'https://other.example/sub'),
          ],
          deleteProfile: (id) async => deleted.add(id),
        );
        expect(count, 0);
        expect(deleted, isEmpty);
      },
    );

    test(
      'retired trusted login keeps the managed profile at startup and exit',
      () async {
        final temp = await Directory.systemTemp.createTemp('trusted-session-');
        addTearDown(() => temp.delete(recursive: true));
        await useAppPaths(temp);
        await mockPreferences();
        final prefs = await SharedPreferences.getInstance();
        await prefs.setBool(myPlanTrustedDevicePrefKey, true);
        await prefs.setString(
          myPlanSavedSessionPrefKey,
          '{"username":"legacy"}',
        );
        final profile = Profile.normal(
          label: 'Horizon',
          url: 'https://proxy.example/sub/a',
        );
        final store = MyPlanDeviceTrustStore.instance;
        await store.recordManagedProfileId(profile.id);
        final container = ProviderContainer(
          overrides: [
            profilesProvider.overrideWith(() => TestProfiles([profile])),
            currentProfileIdProvider.overrideWithBuild((_, _) => profile.id),
            systemActionProvider.overrideWith(_TestableSystemAction.new),
          ],
        );
        addTearDown(container.dispose);
        expect(
          await wipeUntrustedMyPlanProfilesWithContainer(
            container,
            skipCoreEffect: true,
          ),
          0,
        );
        expect(await store.restoreConnectedSession(), isNull);
        final system =
            container.read(systemActionProvider.notifier)
                as _TestableSystemAction;
        await system.runCleanupExit(false);
        expect(container.read(profilesProvider), [profile]);
        expect(container.read(currentProfileIdProvider), profile.id);
        expect(
          prefs.getString(myPlanSavedSessionPrefKey),
          '{"username":"legacy"}',
        );
      },
    );

    test(
      'marks untrusted session, deduplicates managed IDs, and wipes Horizon/managed profiles while keeping unrelated ones',
      () async {
        final store = MyPlanDeviceTrustStore.instance;
        await store.markUntrustedSession();
        await store.recordManagedProfileId(101);
        await store.recordManagedProfileId(101);
        await store.recordManagedProfileId(102);

        final integrityStore = MyPlanProfileIntegrityStore();
        await integrityStore.save(
          const MyPlanProfileBaseline(
            profileId: 103,
            url: 'https://proxy.example/sub/legacy',
            label: 'Synced Legacy',
            yamlSha256: 'abc',
            metaDigest: 'def',
            syncedAtIso: '2026-12-04T00:00:00Z',
          ),
        );

        final state = await store.load();
        expect(state.trustedDevice, isFalse);
        expect(state.wipePending, isTrue);
        expect(state.managedProfileIds, [101, 102]);

        final profiles = [
          const Profile(
            id: 101,
            type: ProfileType.url,
            label: 'Renamed Horizon',
            url: 'https://proxy.example/sub/a',
            autoUpdateDuration: defaultUpdateDuration,
          ),
          const Profile(
            id: 103,
            type: ProfileType.url,
            label: 'Synced Legacy',
            url: 'https://proxy.example/sub/legacy',
            autoUpdateDuration: defaultUpdateDuration,
          ),
          const Profile(
            id: 104,
            type: ProfileType.url,
            label: 'Horizon',
            url: 'https://proxy.example/sub/b',
            autoUpdateDuration: defaultUpdateDuration,
          ),
          const Profile(
            id: 202,
            type: ProfileType.url,
            label: 'Personal VPN',
            url: 'https://personal.example/sub.yaml',
            autoUpdateDuration: defaultUpdateDuration,
          ),
        ];

        final deleted = <int>[];
        final cleared = <int>[];
        final count = await store.wipeUntrustedProfilesIfNeeded(
          profiles: profiles,
          deleteProfile: (id) async => deleted.add(id),
          clearCaches: (id) async => cleared.add(id),
        );

        expect(count, 3);
        expect(deleted, [101, 103, 104]);
        expect(cleared, containsAll([101, 102, 103, 104]));

        final afterWipe = await store.load();
        expect(afterWipe.wipePending, isFalse);
        expect(afterWipe.managedProfileIds, isEmpty);
      },
    );

    test('tolerates corrupted prefs gracefully', () async {
      SharedPreferences.setMockInitialValues({
        myPlanTrustedDevicePrefKey: 'not-a-bool',
        myPlanWipeProfilesOnExitPrefKey: true,
        myPlanSavedSessionPrefKey: '{corrupt-json',
        myPlanManagedProfileIdsPrefKey: ['bad', '42', '42'],
      });
      final state = await MyPlanDeviceTrustStore.instance.load();
      expect(state.trustedDevice, isFalse);
      expect(state.wipePending, isTrue);
      expect(state.managedProfileIds, [42]);
    });

    test(
      'wipeUntrustedMyPlanProfilesWithContainer(skipCoreEffect: true) deletes YAML file, updates currentProfileId, and clears caches',
      () async {
        final tempDir = await Directory.systemTemp.createTemp('flclash_trust_');
        addTearDown(() => tempDir.delete(recursive: true));
        await useAppPaths(tempDir);
        await mockPreferences();

        const horizonProfile = Profile(
          id: 501,
          type: ProfileType.url,
          label: 'Horizon',
          url: 'https://proxy.example/sub/tok/mihomo.yaml',
          autoUpdateDuration: defaultUpdateDuration,
        );
        const personalProfile = Profile(
          id: 502,
          type: ProfileType.url,
          label: 'Work',
          url: 'https://work.example/sub.yaml',
          autoUpdateDuration: defaultUpdateDuration,
        );

        final yamlFile = File(await appPath.getProfilePath('501'));
        await yamlFile.create(recursive: true);
        await yamlFile.writeAsString('proxies: []');
        final workFile = File(await appPath.getProfilePath('502'));
        await workFile.create(recursive: true);
        await workFile.writeAsString('proxies: []');

        await MyPlanCfHeaderCache.instance.save(
          profileId: 501,
          url: horizonProfile.url,
          metadata: const MyPlanCfSubscriptionMetadata(mode: 'auto'),
        );
        await MyPlanDeviceTrustStore.instance.markUntrustedSession();
        await MyPlanDeviceTrustStore.instance.recordManagedProfileId(501);

        final container = ProviderContainer(
          overrides: [
            profilesProvider.overrideWith(
              () => TestProfiles([horizonProfile, personalProfile]),
            ),
            currentProfileIdProvider.overrideWithBuild((_, _) => 501),
          ],
        );
        addTearDown(container.dispose);

        await container
            .read(myPlanProfileIntegrityStoreProvider)
            .save(
              MyPlanProfileBaseline(
                profileId: 501,
                url: horizonProfile.url,
                label: horizonProfile.label,
                yamlSha256: 'hash',
                metaDigest: 'meta',
                syncedAtIso: '2026-12-04T00:00:00Z',
              ),
            );

        final wiped = await wipeUntrustedMyPlanProfilesWithContainer(
          container,
          skipCoreEffect: true,
        );

        expect(wiped, 1);
        expect(container.read(profilesProvider).map((p) => p.id).toList(), [
          502,
        ]);
        expect(container.read(currentProfileIdProvider), 502);
        expect(await yamlFile.exists(), isFalse);
        expect(await workFile.exists(), isTrue);
        expect(MyPlanCfHeaderCache.instance.getMemoryByProfileId(501), isNull);
        expect(
          await container.read(myPlanProfileIntegrityStoreProvider).load(501),
          isNull,
        );
        final after = await MyPlanDeviceTrustStore.instance.load();
        expect(after.wipePending, isFalse);
        expect(after.managedProfileIds, isEmpty);
      },
    );

    test(
      'SystemAction.cleanupExitResources wipes untrusted Horizon profiles on exit',
      () async {
        const horizonProfile = Profile(
          id: 601,
          type: ProfileType.url,
          label: 'Horizon',
          url: 'https://proxy.example/sub/tok/mihomo.yaml',
          autoUpdateDuration: defaultUpdateDuration,
        );
        const personalProfile = Profile(
          id: 602,
          type: ProfileType.url,
          label: 'Personal',
          url: 'https://other.example/sub.yaml',
          autoUpdateDuration: defaultUpdateDuration,
        );
        await MyPlanDeviceTrustStore.instance.markUntrustedSession();
        await MyPlanDeviceTrustStore.instance.recordManagedProfileId(601);

        final profilesAction = _RecordingDeleteProfilesAction();
        final systemAction = _TestableSystemAction();
        final container = ProviderContainer(
          overrides: [
            profilesProvider.overrideWith(
              () => TestProfiles([horizonProfile, personalProfile]),
            ),
            profilesActionProvider.overrideWith(() => profilesAction),
            systemActionProvider.overrideWith(() => systemAction),
          ],
        );
        addTearDown(container.dispose);

        container.read(systemActionProvider.notifier);
        await systemAction.runCleanupExit(true);

        expect(profilesAction.deletedIds, [601]);
        expect(container.read(profilesProvider).map((p) => p.id).toList(), [
          602,
        ]);
        expect(
          (await MyPlanDeviceTrustStore.instance.load()).wipePending,
          isFalse,
        );
      },
    );
  });
}
