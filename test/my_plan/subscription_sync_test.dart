import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:fl_clash/common/common.dart';
import 'package:fl_clash/my_plan/api.dart';
import 'package:fl_clash/core/controller.dart';
import 'package:fl_clash/core/interface.dart';
import 'package:fl_clash/models/models.dart';
import 'package:fl_clash/enum/enum.dart';
import 'package:fl_clash/my_plan/connect_access.dart';
import 'package:fl_clash/my_plan/connect_entry.dart';
import 'package:fl_clash/my_plan/managed_surface.dart';
import 'package:fl_clash/my_plan/cf_selection.dart';
import 'package:fl_clash/my_plan/cf_directions.dart';
import 'package:fl_clash/my_plan/port_state.dart';
import 'package:fl_clash/my_plan/ports.dart';
import 'package:fl_clash/my_plan/connect_protocol.dart';
import 'package:fl_clash/my_plan/deployment_trial.dart';
import 'package:fl_clash/my_plan/device_trust.dart';
import 'package:fl_clash/my_plan/models.dart';
import 'package:fl_clash/my_plan/profile_integrity.dart';
import 'package:fl_clash/my_plan/routing_tree_models.dart';
import 'package:fl_clash/my_plan/state.dart';
import 'package:fl_clash/my_plan/subscription_sync.dart';
import 'package:fl_clash/providers/providers.dart';
import 'package:fl_clash/state.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../helpers/app_paths.dart';
import '../helpers/test_profiles.dart';
import '../helpers/connect_service.dart';

class _TestTree extends MyPlanRoutingTreeNotifier {
  _TestTree(super.session);

  @override
  Future<MyPlanRoutingTree> build() async =>
      const MyPlanRoutingTree(updatedAt: '2026-12-01T10:05:00Z');
}

class _TrialCore extends Mock implements CoreHandlerInterface {}

class _TrialSetup extends SetupAction {
  bool succeeds = true;
  int calls = 0;
  Future<void> Function()? onSetup;

  @override
  Future<bool> applyProfile({
    bool silence = false,
    bool force = false,
    Future<void> Function()? preloadInvoke,
  }) async => succeeds;

  @override
  Future<bool> fullSetup() async {
    calls++;
    await onSetup?.call();
    return succeeds;
  }
}

void main() {
  test('managed administrator default has a single localized label', () {
    const plan = (name: '管理员默认', source: 'admin_default', mode: 'basic');
    expect(devicePlanLabel(plan, true), '管理员默认 · 普通');
    expect(devicePlanLabel(plan, false), 'Administrator default · Basic');
  });

  TestWidgetsFlutterBinding.ensureInitialized();
  final alice = MyPlanSession(
    server: Uri.parse('https://panel.example.test'),
    username: 'alice',
    plan: null,
  );
  final bob = MyPlanSession(server: alice.server, username: 'bob', plan: null);
  final v1 = 'a' * 64;
  final v2 = 'b' * 64;
  late ProviderContainer container;
  late MyPlanSubscriptionSync sync;
  late Profile profile;
  late File yaml;
  late HttpServer server;
  late String version;
  late String proxies;
  late int status;
  late _TrialCore core;
  late _TrialSetup setup;
  late List<HttpRequest> trialRequests;
  late ProviderSubscription dashboardSubscription;
  Completer<void>? dashboardGate;
  var dashboardRequests = 0;

  setUp(() async {
    final overrides = HttpOverrides.current;
    HttpOverrides.global = null;
    addTearDown(() => HttpOverrides.global = overrides);
    SharedPreferences.setMockInitialValues({});
    globalState.packageInfo = PackageInfo(
      appName: 'FlClash',
      packageName: 'com.follow.clash',
      version: '1.0.0',
      buildNumber: '1',
    );
    final directory = await Directory.systemTemp.createTemp('subscription-');
    addTearDown(() => directory.delete(recursive: true));
    await useAppPaths(directory);
    server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() => server.close(force: true));
    status = 200;
    version = v1;
    proxies = 'proxies: []';
    trialRequests = [];
    dashboardGate = null;
    dashboardRequests = 0;
    server.listen((request) async {
      if (request.uri.path.startsWith('/api/v1/user/deployment-plans')) {
        trialRequests.add(request);
      }
      request.response
        ..statusCode = status
        ..headers.set('X-Horizon-Subscription-Version', version)
        ..write('$proxies\n# $version');
      await request.response.close();
    });
    final url = Uri.parse(
      'http://${server.address.address}:${server.port}/plan',
    );
    profile = Profile.normal(label: 'Horizon', url: url.toString());
    yaml = File(await appPath.getProfilePath(profile.id.toString()));
    core = _TrialCore();
    setup = _TrialSetup();
    when(() => core.validateConfig(any())).thenAnswer((_) async => null);
    when(() => core.clearEffect(any())).thenAnswer((_) async {});
    final dashboard = myPlanDashboardProvider(alice);
    container = ProviderContainer(
      overrides: [
        profilesProvider.overrideWith(() => TestProfiles([profile])),
        coreHandlerProvider.overrideWithValue(CoreController.scoped(core)),
        setupActionProvider.overrideWith(() => setup),
        myPlanProfileBytesReaderProvider.overrideWithValue(
          (p) async => (await p.file).readAsBytes(),
        ),
        dashboard.overrideWith((_) async {
          dashboardRequests++;
          await dashboardGate?.future;
          return MyPlanDashboard(
            usage: MyPlanUsage(
              periodUsedBillableBytes: 0,
              periodQuotaBillableBytes: null,
              periodStart: DateTime.utc(2026),
              periodEnd: DateTime.utc(2027),
              resetMode: 'manual',
              resetDay: null,
            ),
            mihomoSubscriptionUrl: url,
          );
        }),
      ],
    );
    addTearDown(container.dispose);
    globalState.container = container;
    container.read(myPlanSessionProvider.notifier).signIn(alice);
    dashboardSubscription = container.listen(dashboard, (_, _) {});
    await container.read(dashboard.future);
    sync = container.read(myPlanSubscriptionSyncProvider.notifier);
  });

  test(
    'trial uses a separate file and restores the original without a legacy bearer',
    () async {
      final session = MyPlanSession(
        server: Uri.parse(profile.url),
        username: alice.username,
        plan: null,
      );
      final login = container.read(myPlanSessionProvider.notifier);
      login.signIn(session);
      container.read(currentProfileIdProvider.notifier).value = profile.id;
      DeploymentTrial trial(int minutes) => DeploymentTrial(
        planId: 'trial-1',
        revision: 2,
        nodeId: 'edge-1',
        name: 'Edge',
        expiresAt: DateTime.now().add(Duration(minutes: minutes)),
        managedAvailable: true,
      );
      final action = container.read(activeTrialProvider.notifier);
      await expectLater(action.enter(session, trial(-1)), throwsStateError);
      expect(trialRequests, isEmpty);
      await action.enter(session, trial(2));
      final request = trialRequests.single;
      expect(request.uri.queryParameters, {
        'revision': '2',
        'format': 'mihomo',
      });
      expect(request.headers.value('X-Horizon-CF-Directions'), '1');
      expect(request.headers.value('Authorization'), isNull);
      final local = container.read(currentProfileProvider)!;
      expect(local.url, isEmpty);
      expect(local.autoUpdate, isFalse);
      expect(local.id, isNot(profile.id));
      final receipt = await sync.candidate(local);
      expect(receipt?.downloadedVersion, v1);
      await sync.complete(receipt, success: true);
      expect(
        container.read(myPlanAppliedSubscriptionProvider)?.profileId,
        local.id,
      );
      container.invalidate(activeTrialProvider);
      final resumed = await container.read(activeTrialProvider.future);
      expect(resumed?.previousProfileId, profile.id);
      expect(resumed?.trial.matches(trial(30)), isTrue);
      login.signIn(bob);
      final next = container.read(activeTrialProvider.notifier);
      await expectLater(next.enter(bob, trial(30)), throwsStateError);
      expect(trialRequests, hasLength(1));
      expect(container.read(myPlanAppliedSubscriptionProvider), isNull);
      setup.succeeds = false;
      await expectLater(next.exit(), throwsStateError);
      expect(container.read(currentProfileIdProvider), local.id);
      expect(
        (await container.read(activeTrialProvider.future))?.profileId,
        local.id,
      );
      expect(await (await local.file).readAsString(), contains(v1));
      setup.succeeds = true;
      await next.exit();
      expect(setup.calls, 2);
      expect(container.read(currentProfileIdProvider), profile.id);
      expect(container.read(profilesProvider), [profile]);
      expect(await container.read(activeTrialProvider.future), isNull);
    },
  );

  test(
    'trial refresh keeps explicit picks and leaves default groups unset',
    () async {
      final session = MyPlanSession(
        server: Uri.parse(profile.url),
        username: alice.username,
        plan: null,
      );
      container.read(myPlanSessionProvider.notifier).signIn(session);
      final trial = DeploymentTrial(
        planId: 'trial',
        revision: 1,
        nodeId: 'edge',
        name: 'Edge',
        expiresAt: DateTime.now().add(const Duration(minutes: 5)),
        managedAvailable: true,
      );
      final action = container.read(activeTrialProvider.notifier);
      await action.enter(session, trial);
      final id = container.read(currentProfileProvider)!.id;
      expect(container.read(selectedMapProvider), isEmpty);
      container
          .read(profilesActionProvider.notifier)
          .setSelection(id, 'test', 'direct');
      version = v2;
      await action.enter(session, trial);
      expect(container.read(currentProfileProvider)!.id, id);
      expect(container.read(selectedMapProvider), {'test': 'direct'});
    },
  );

  test('a missing trial file clears the saved trial after restart', () async {
    final session = MyPlanSession(
      server: Uri.parse(profile.url),
      username: alice.username,
      plan: null,
    );
    container.read(myPlanSessionProvider.notifier).signIn(session);
    await container
        .read(activeTrialProvider.notifier)
        .enter(
          session,
          DeploymentTrial(
            planId: 'trial-1',
            revision: 2,
            nodeId: 'edge-1',
            name: 'Edge',
            expiresAt: DateTime.now().add(const Duration(minutes: 5)),
            managedAvailable: true,
          ),
        );
    final trial = container.read(currentProfileProvider)!;
    await (await trial.file).delete();
    container.invalidate(activeTrialProvider);
    expect(await container.read(activeTrialProvider.future), isNull);
    expect(
      (await SharedPreferences.getInstance()).containsKey(
        'my_plan_active_trial_v1',
      ),
      isFalse,
    );
  });

  Future<bool> refresh() async {
    final result = await sync.download(profile, validate: (_, _) async => null);
    profile = result.profile;
    container.read(profilesProvider.notifier).put(profile);
    return result.alreadyApplied;
  }

  test(
    'refresh migrates unique plan picks and preserves concurrent edits',
    () async {
      String config(List<(String, String)> entries) => [
        'proxies:',
        for (final (name, plan) in entries)
          '  - {name: $name, network: xhttp, x-horizon-cf: {version: 1, plan: $plan}}',
      ].join('\n');
      proxies = config([
        ('Old', 'one'),
        ('Ambiguous', 'two'),
        ('Removed', 'three'),
        ('Duplicate', 'four'),
        ('Duplicate', 'five'),
      ]);
      await refresh();
      profile = profile.copyWith(
        selectedMap: {
          'PROXY': 'Old',
          'GLOBAL': 'Old',
          'Auto': 'Old',
          'Other': 'Ambiguous',
          'Missing': 'Removed',
          'Repeated': 'Duplicate',
        },
      );
      container.read(currentProfileIdProvider.notifier).value = profile.id;
      version = v2;
      proxies = config([
        ('New', 'one'),
        ('A', 'two'),
        ('B', 'two'),
        ('C', 'four'),
      ]);
      final action = container.read(profilesActionProvider.notifier);
      when(() => core.validateConfig(any())).thenAnswer((_) async {
        action.setSelection(profile.id, 'GLOBAL', 'A');
        action.setSelection(profile.id, 'Auto', '');
        return null;
      });
      await action.updateProfile(profile);
      expect(container.read(currentProfileProvider)!.selectedMap, {
        'PROXY': 'New',
        'GLOBAL': 'A',
        'Other': 'Ambiguous',
        'Missing': 'Removed',
        'Repeated': 'Duplicate',
      });
    },
  );

  test(
    'device IP and optimizer settings remain separate after restart',
    () async {
      const pinned = CfOptimizerSettings(
        profiles: [CfProfile(pinnedIpv4: '192.0.2.1')],
      );
      final settings = const MyPlanPortSettings()
          .withNodeIpVersionOverride('device:1:entry', 'ipv6-only')
          .withNodeIpVersionOverride('entry', 'ipv4-only')
          .withOptimizer(1, pinned);
      await saveMyPlanPortSettings(settings);
      final loaded = await loadMyPlanPortSettings();
      expect(loaded.optimizerFor(1).activeProfile.pinnedIpv4, '192.0.2.1');
      expect(loaded.optimizerFor(2).activeProfile.hasPinnedIp, isFalse);
      expect(loaded.optimizerFor(null).activeProfile.hasPinnedIp, isFalse);
      expect(loaded.nodeVersionsFor(1), {'entry': 'ipv6-only'});
      expect(loaded.nodeVersionsFor(2), isEmpty);
      expect(loaded.nodeVersionsFor(null)['entry'], 'ipv4-only');
      await saveMyPlanPortSettings(
        loaded.withoutProfiles({1}),
        previous: loaded,
      );
      final remaining = await loadMyPlanPortSettings();
      expect(remaining.deviceOptimizers, isEmpty);
      expect(remaining.nodeIpVersionOverrides, {'entry': 'ipv4-only'});
    },
  );

  test(
    'same device revision acknowledges only the tree seen before download',
    () async {
      final grant = await openTestDevice();
      addTearDown(grant.revoke);
      final device = MyPlanSession(
        server: Uri.parse(grant.issuer),
        username: grant.username,
        plan: null,
        grant: grant,
      );
      final tree = myPlanRoutingTreeProvider(device);
      final c = ProviderContainer(
        overrides: [
          profilesProvider.overrideWith(() => TestProfiles([profile])),
          tree.overrideWith(() => _TestTree(device)),
          myPlanProfileBytesReaderProvider.overrideWithValue(
            (p) async => (await p.file).readAsBytes(),
          ),
        ],
      );
      addTearDown(c.dispose);
      globalState.container = c;
      c.read(myPlanSessionProvider.notifier).signIn(device);
      final staged = c.read(myPlanSubscriptionSyncProvider.notifier);
      final imported = await staged.download(
        Profile.normal(label: 'Test', url: grant.profileUrl),
        importing: true,
        validate: (_, _) async => null,
      );
      final local = imported.profile;
      c.read(profilesProvider.notifier).put(local);
      c.read(currentProfileIdProvider.notifier).value = local.id;
      await staged.complete(await staged.candidate(local), success: true);
      final store = c.read(myPlanProfileIntegrityStoreProvider);
      await store.save(
        store
            .cached(local.id)!
            .copyWith(remoteTreeUpdatedAt: '2026-12-01T10:00:00Z'),
      );
      c.listen(tree, (_, _) {});
      final seen = await c.read(tree.future);
      grant.dio.interceptors.add(
        InterceptorsWrapper(
          onResponse: (response, handler) {
            c
                .read(tree.notifier)
                .accept(seen.copyWith(updatedAt: '2026-12-01T10:06:00Z'));
            handler.next(response);
          },
        ),
      );
      final updated = await staged.download(
        local,
        validate: (_, _) async => null,
      );
      expect(updated.alreadyApplied, isTrue);
      final saved = (await staged.candidate(updated.profile))!;
      expect(saved.downloadedVersion, saved.appliedVersion);
      expect(saved.remoteTreeUpdatedAt, seen.updatedAt);
      expect(c.read(tree).requireValue.updatedAt, '2026-12-01T10:06:00Z');
    },
  );

  for (final confirm in [false, true]) {
    test(
      'device switch requires application evidence (confirmed: $confirm)',
      () async {
        final grant = await openTestDevice();
        addTearDown(grant.revoke);
        final device = MyPlanSession(
          server: Uri.parse(grant.issuer),
          username: grant.username,
          plan: null,
          grant: grant,
        );
        final c = ProviderContainer(
          overrides: [
            profilesProvider.overrideWith(() => TestProfiles([profile])),
            safeModeProvider.overrideWithValue(false),
            setupActionProvider.overrideWith(() => setup),
            isStartProvider.overrideWithValue(true),
            myPlanProfileBytesReaderProvider.overrideWithValue(
              (p) async => (await p.file).readAsBytes(),
            ),
          ],
        );
        addTearDown(c.dispose);
        globalState.container = c;
        c.read(currentProfileIdProvider.notifier).value = profile.id;
        c.read(myPlanSessionProvider.notifier).signIn(alice);
        final staged = c.read(myPlanSubscriptionSyncProvider.notifier);
        final adapter = grant.dio.httpClientAdapter as TestConnectService;
        adapter.waitForNodes = confirm;
        var waits = 0;
        final result = await staged.download(
          Profile.normal(label: 'Test', url: grant.profileUrl),
          onPending: () => waits++,
          importing: true,
          connecting: device,
          validate: (_, _) async => null,
        );
        expect(waits, confirm ? 1 : 0);
        expect(c.read(myPlanSessionProvider), same(alice));
        expect(c.read(currentProfileIdProvider), profile.id);
        if (confirm) {
          setup.onSetup = () async {
            final input = await staged.candidate(
              c.read(currentProfileProvider),
            );
            await staged.complete(input, success: true);
          };
        }
        final store = c.read(myPlanProfileIntegrityStoreProvider);
        final baseline = store.cached(result.profile.id)!;
        final duplicate = Profile.normal(
          label: 'Previous',
          url: grant.profileUrl,
        );
        final unrelated = Profile.normal(label: 'Other', url: grant.profileUrl);
        c.read(profilesProvider.notifier)
          ..put(duplicate)
          ..put(unrelated);
        await store.save(baseline.copyWith(profileId: duplicate.id));
        await store.save(
          baseline.copyWith(profileId: unrelated.id, accountKey: 'other'),
        );
        final attempt = activateConnectedProfile(
          c,
          device,
          result.profile,
          alice,
          profile.id,
          v1,
        );
        if (confirm) {
          await attempt;
          expect(c.read(myPlanAppliedSubscriptionProvider), (
            profileId: result.profile.id,
            version: v1,
          ));
          expect(c.read(myPlanSessionProvider), same(device));
          expect(setup.calls, 1);
          final input = (await staged.candidate(result.profile))!;
          expect(MyPlanProfileBaseline.fromJson(input.toJson()).devicePlan, (
            name: '工作 + A',
            mode: 'advanced',
            source: 'device',
          ));
          final service = grant.dio.httpClientAdapter as TestConnectService;
          final history = c.read(cfCandidateHistoryProvider);
          final ports = c.read(myPlanPortSettingsProvider.notifier);
          ports.update(
            (state) => state.copyWith(
              cfPreferences: [
                for (final mode in CfMode.values)
                  (
                    profileId: result.profile.id,
                    plan: mode.name,
                    revision: 1,
                    mode: mode,
                    upload: '192.0.2.1',
                    download: null,
                  ),
              ],
            ),
          );
          expect(c.read(horizonAdvancedProvider), isTrue);
          c.read(horizonModeProvider.notifier).select(Mode.global);
          expect(c.read(horizonModeProvider), Mode.global);
          grant.dio.interceptors.add(
            InterceptorsWrapper(
              onResponse: (response, handler) {
                if (response.requestOptions.path.endsWith('/mihomo')) {
                  response.headers.set('x-horizon-profile-mode', 'basic');
                }
                handler.next(response);
              },
            ),
          );
          service.version = v2;
          final refreshed = await staged.download(
            result.profile,
            validate: (_, _) async => null,
          );
          expect(refreshed.alreadyApplied, isFalse);
          final rebound = (await staged.candidate(refreshed.profile))!;
          expect(rebound.yamlSha256, input.yamlSha256);
          expect(rebound.devicePlan?.mode, 'basic');
          expect(c.read(horizonModeProvider), Mode.rule);
          expect(c.read(horizonAdvancedProvider), isFalse);
          expect(c.read(myPlanAppliedSubscriptionProvider), isNull);
          expect(c.read(cfCandidateHistoryProvider), isNot(same(history)));
          expect(
            c.read(myPlanPortSettingsProvider).cfPreferences.map((p) => p.mode),
            [CfMode.fixed, CfMode.domain],
          );
          await staged.complete(rebound, success: true);
          expect(c.read(myPlanAppliedSubscriptionProvider)?.version, v2);
          await service.applied.future.timeout(const Duration(seconds: 2));
          expect(service.receipts, ['downloaded', 'applied']);

          final oldHistory = c.read(cfCandidateHistoryProvider);
          final other = ConnectAccess(
            grant.client,
            ConnectTokens.restore(
              jsonEncode({
                ...jsonDecode(grant.secureRecord) as Map,
                'device_id': 'other',
              }),
            ),
            adapter: TestConnectService(),
          );
          addTearDown(other.closeLocal);
          c
              .read(myPlanSessionProvider.notifier)
              .signIn(
                MyPlanSession(
                  server: device.server,
                  username: device.username,
                  plan: null,
                  grant: other,
                ),
              );
          expect(c.read(myPlanAppliedSubscriptionProvider), isNull);
          expect(c.read(cfCandidateHistoryProvider), isNot(same(oldHistory)));
          await expectLater(
            staged.download(refreshed.profile, validate: (_, _) async => null),
            throwsA(
              isA<StateError>().having(
                (e) => e.message,
                'message',
                'Subscription belongs to another account',
              ),
            ),
          );
        } else {
          await expectLater(
            attempt,
            throwsA(
              isA<ConnectException>().having(
                (e) => e.code,
                'code',
                'not_applied',
              ),
            ),
          );
          expect(c.read(myPlanSessionProvider), same(alice));
          expect(c.read(currentProfileIdProvider), profile.id);
          expect(setup.calls, 2);
        }
        final saved = c.read(profilesProvider);
        expect(saved.getProfile(duplicate.id)?.autoUpdate, !confirm);
        expect(saved.getProfile(unrelated.id)?.autoUpdate, isTrue);
        expect(saved.getProfile(profile.id)?.autoUpdate, profile.autoUpdate);
        expect(saved.getProfile(result.profile.id)?.autoUpdate, isTrue);
      },
    );
  }

  test(
    'revoked device returns to restricted state without removing profiles',
    () async {
      final grant = await openTestDevice();
      final device = MyPlanSession(
        server: Uri.parse(grant.issuer),
        username: grant.username,
        plan: null,
        grant: grant,
      );
      container.read(myPlanSessionProvider.notifier).signIn(device);
      await expectLater(
        grant.dio.get<Object>(
          '${grant.issuer}/api/v1/user/expired',
          options: myPlanAuthOptions(device),
        ),
        throwsA(isA<DioException>()),
      );
      expect(container.read(myPlanSessionProvider), isNull);
      expect(grant.closed, isTrue);
      expect(container.read(profilesProvider), [profile]);
    },
  );

  Future<void> coldStart(MyPlanSession saved) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(myPlanTrustedDevicePrefKey, true);
    await prefs.setString(
      myPlanSavedSessionPrefKey,
      jsonEncode({
        'username': saved.username,
        'server': saved.server.toString(),
        'userAccessToken': 'retired',
      }),
    );
    container = ProviderContainer(
      overrides: [
        profilesProvider.overrideWith(() => TestProfiles([profile])),
        myPlanProfileBytesReaderProvider.overrideWithValue(
          (p) async => (await p.file).readAsBytes(),
        ),
      ],
    );
    addTearDown(container.dispose);
    globalState.container = container;
    sync = container.read(myPlanSubscriptionSyncProvider.notifier);
    expect(container.read(myPlanSessionProvider), isNull);
  }

  test('managed refresh cannot restore a legacy account', () async {
    await refresh();
    await coldStart(alice);
    version = v2;
    await expectLater(refresh(), throwsStateError);
    expect(container.read(myPlanSessionProvider), isNull);
  });

  test('untracked refresh leaves a saved account signed out', () async {
    await coldStart(alice);
    await refresh();
    expect(container.read(myPlanSessionProvider), isNull);
    expect(await MyPlanProfileIntegrityStore().load(profile.id), isNull);
  });

  test(
    'manual sign-in and sign-out take precedence over startup reads',
    () async {
      await refresh();
      await coldStart(alice);
      final login = container.read(myPlanSessionProvider.notifier);
      final pending = expectLater(refresh(), throwsStateError);
      login.signIn(bob);
      await pending;
      expect(container.read(myPlanSessionProvider), same(bob));
      await coldStart(alice);
      final cancelled = refresh();
      container.read(myPlanSessionProvider.notifier).signOut();
      await expectLater(cancelled, throwsStateError);
      expect(container.read(myPlanSessionProvider), isNull);
    },
  );

  test('cold refresh rejects another owner and untrusted storage', () async {
    await refresh();
    await coldStart(bob);
    await expectLater(refresh(), throwsStateError);
    expect(container.read(myPlanSessionProvider), isNull);
    await coldStart(alice);
    await (await SharedPreferences.getInstance()).setBool(
      myPlanTrustedDevicePrefKey,
      false,
    );

    await expectLater(refresh(), throwsStateError);
    expect(container.read(myPlanSessionProvider), isNull);
  });

  test(
    'persists only a confirmed apply and keeps retrying after failures',
    () async {
      expect(await refresh(), isFalse);
      final input = await sync.candidate(profile);
      expect(input?.downloadedVersion, v1);
      expect(container.read(myPlanAppliedSubscriptionProvider), isNull);
      container.read(currentProfileIdProvider.notifier).value = profile.id;
      final obsoleteSelection = sync.selection;
      container.read(currentProfileIdProvider.notifier).value = null;
      container.read(currentProfileIdProvider.notifier).value = profile.id;
      await sync.complete(input, success: true, selection: obsoleteSelection);
      expect(container.read(myPlanAppliedSubscriptionProvider), isNull);
      await sync.complete(input, success: false);
      expect(container.read(myPlanAppliedSubscriptionProvider), isNull);
      expect(await refresh(), isFalse);
      await sync.complete(await sync.candidate(profile), success: true);
      expect(await refresh(), isTrue);
      final saved = await MyPlanProfileIntegrityStore().load(profile.id);
      expect(saved?.appliedVersion, v1);
      status = 503;
      await expectLater(refresh(), throwsException);
      expect(container.read(myPlanAppliedSubscriptionProvider)?.version, v1);
      status = 200;
      version = v2;
      expect(await refresh(), isFalse);
      await sync.complete(input, success: true);
      expect(container.read(myPlanAppliedSubscriptionProvider), isNull);
      final current = await sync.candidate(profile);
      expect(current?.downloadedVersion, v2);
      expect(current?.appliedVersion, v1);
    },
  );

  test(
    'does not wait for dashboard when importing an untracked profile',
    () async {
      dashboardSubscription.close();
      final imported = Profile.normal(label: 'External', url: profile.url);

      final result = await sync.download(
        imported,
        importing: true,
        validate: (_, _) async => null,
      );

      expect(result.profile.url, imported.url);
      expect(dashboardRequests, 1);
    },
  );

  test(
    'loads the current account dashboard before binding a legacy managed profile',
    () async {
      dashboardGate = Completer<void>();
      dashboardSubscription.close();
      final dashboard = myPlanDashboardProvider(alice);
      container.invalidate(dashboard);
      await MyPlanProfileIntegrityStore().save(
        MyPlanProfileBaseline(
          profileId: profile.id,
          url: profile.url,
          label: profile.label,
          yamlSha256: '',
          metaDigest: computeProfileMetaDigest(profile),
          accountKey: '',
          downloadedVersion: '',
          appliedVersion: '',
          remoteTreeUpdatedAt: '',
          syncedAtIso: '',
        ),
      );

      final download = sync.download(profile, validate: (_, _) async => null);
      await Future<void>.delayed(Duration.zero);
      expect(dashboardRequests, 2);
      dashboardGate!.complete();
      final result = await download;

      expect(result.profile.url, profile.url);
      expect(
        (await MyPlanProfileIntegrityStore().load(profile.id))?.accountKey,
        myPlanAccountKey(alice),
      );
    },
  );

  test(
    'rejects changes during validation, sign-out, and a different account without a dashboard',
    () async {
      await refresh();
      container.read(currentProfileIdProvider.notifier).value = profile.id;
      await sync.complete(await sync.candidate(profile), success: true);
      final original = await yaml.readAsString();
      version = v2;
      await expectLater(
        sync.download(
          profile,
          validate: (_, _) async {
            container.read(myPlanSessionProvider.notifier).signOut();
            return null;
          },
        ),
        throwsStateError,
      );
      expect(container.read(myPlanAppliedSubscriptionProvider), isNull);
      container.read(myPlanSessionProvider.notifier).signIn(bob);
      await expectLater(refresh(), throwsStateError);
      expect(await yaml.readAsString(), original);
      container.read(myPlanSessionProvider.notifier).signIn(alice);
      await expectLater(
        sync.download(
          profile,
          validate: (_, _) async {
            await yaml.writeAsString('local change');
            return null;
          },
        ),
        throwsStateError,
      );
      expect(await yaml.readAsString(), 'local change');
      expect(await sync.candidate(profile), isNull);
    },
  );

  test('a late download cannot overwrite a newer response', () async {
    final started = Completer<void>();
    final release = Completer<void>();
    final old = sync.download(
      profile,
      validate: (_, _) async {
        started.complete();
        await release.future;
        return null;
      },
    );
    await started.future;
    version = v2;
    await refresh();
    release.complete();
    await expectLater(old, throwsStateError);
    expect(await yaml.readAsString(), contains(v2));
    expect((await sync.candidate(profile))?.downloadedVersion, v2);
  });
}
