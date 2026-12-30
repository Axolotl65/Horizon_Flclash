import 'dart:async';
import 'dart:io';

import 'package:fl_clash/common/network.dart';
import 'package:fl_clash/core/controller.dart';
import 'package:fl_clash/core/interface.dart';
import 'package:fl_clash/enum/enum.dart';
import 'package:fl_clash/models/models.dart';
import 'package:fl_clash/my_plan/cf_auto_probe.dart';
import 'package:fl_clash/my_plan/cf_auto_quality.dart';
import 'package:fl_clash/my_plan/cf_auto_selection.dart';
import 'package:fl_clash/my_plan/cf_download_history.dart';
import 'package:fl_clash/my_plan/cf_optimizer.dart';
import 'package:fl_clash/my_plan/cf_optimizer_sheet.dart';
import 'package:fl_clash/my_plan/cf_selection.dart';
import 'package:fl_clash/my_plan/managed_surface.dart';
import 'package:fl_clash/my_plan/models.dart' show MyPlanSession;
import 'package:fl_clash/my_plan/port_state.dart';
import 'package:fl_clash/my_plan/state.dart';
import 'package:fl_clash/my_plan/subscription_sync.dart';
import 'package:fl_clash/providers/providers.dart';
import 'package:fl_clash/ui/ui.dart' show Scaffold;
import 'package:flutter/widgets.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';
import 'package:prism_ui/prism_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../helpers/app_paths.dart';
import '../helpers/test_app.dart';
import '../helpers/test_profiles.dart';

class _Interface extends Mock implements NetworkInterface {}

class _Address extends Mock implements InterfaceAddress {}

class _Core extends Mock implements CoreHandlerInterface {}

const _proxy = <String, dynamic>{
  'name': 'edge',
  'type': 'vless',
  'network': 'xhttp',
  'server': 'up.example',
  'tls': true,
  'servername': 'up.example',
  'port': 443,
  'x-horizon-cf': {
    'version': 1,
    'plan': 'main',
    'revision': 1,
    'upload': true,
    'download': true,
    'split': true,
  },
  'xhttp-opts': {
    'mode': 'stream-up',
    'host': 'up.example',
    'download-settings': {
      'server': 'down.example',
      'tls': true,
      'servername': 'down.example',
      'host': 'down.example',
      'port': 8443,
    },
  },
};

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final plan = cfPlans([_proxy]).values.single;
  setUp(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
          const MethodChannel('fl_clash/cf_path'),
          (_) async => null,
        );
    SharedPreferences.setMockInitialValues({});
    MyPlanCfHeaderCache.instance.clearMemory();
  });

  testWidgets(
    'rule catch-all follows Final while managed global follows PROXY',
    (tester) async {
      await useAppPaths(Directory.systemTemp);
      final container = ProviderContainer(
        overrides: [
          myPlanManagedActiveProvider.overrideWithValue(true),
          groupsProvider.overrideWithBuild(
            (_, _) => const [
              Group(
                name: 'Final',
                type: GroupType.Selector,
                now: 'special',
                all: [Proxy(name: 'special', type: 'Selector')],
              ),
              Group(
                name: 'special',
                type: GroupType.Selector,
                now: 'special-edge',
              ),
              Group(
                name: 'PROXY',
                type: GroupType.Selector,
                now: 'default-edge',
              ),
            ],
          ),
        ],
      );
      addTearDown(container.dispose);
      expect(container.read(cfSelectionRouteProvider).name, 'special-edge');
      container.read(horizonModeProvider.notifier).select(Mode.global);
      expect(container.read(cfSelectionRouteProvider).name, 'default-edge');
    },
  );

  testWidgets('keep recent samples on same-route refresh, discard on switch', (
    tester,
  ) async {
    await useAppPaths(Directory.systemTemp);
    final profile = Profile.normal(url: 'https://panel.example.test/sub');
    final container = ProviderContainer(
      overrides: [
        currentProfileIdProvider.overrideWithBuild((_, _) => profile.id),
        profilesProvider.overrideWith(() => TestProfiles([profile])),
        localIpProvider.overrideWithBuild((_, _) => '192.0.2.1'),
      ],
    );
    addTearDown(container.dispose);
    void login(String name) => container
        .read(myPlanSessionProvider.notifier)
        .signIn(
          MyPlanSession(
            server: Uri.parse('https://panel.example.test'),
            username: name,
            plan: null,
          ),
        );
    login('one');
    final route = container.read(cfSelectionRouteProvider);
    final history = container.read(cfCandidateHistoryProvider);
    const direction = CfProbeDirection.shared;
    history.remember(plan, direction, false, [
      for (var i = 1; i < 6; i++)
        MyPlanCfProbeResult(
          ip: '198.51.100.$i',
          cidr: 'test',
          reachable: true,
          probeCount: 2,
          successCount: i == 1 ? 1 : 2,
        ),
    ]);
    final samples = history.sample(
      plan: plan,
      direction: direction,
      ipv6: false,
      count: 24,
      customCidrs: const ['198.51.100.0/24'],
      current: '198.51.100.2',
    );
    expect(samples, hasLength(24));
    expect(samples.take(3).map((c) => c.ip), [
      '198.51.100.2',
      '198.51.100.3',
      '198.51.100.4',
    ]);
    expect(samples.map((c) => c.ip).toSet(), hasLength(24));
    login('one');
    container
        .read(profilesProvider.notifier)
        .put(profile.copyWith(lastUpdateDate: DateTime.utc(2026)));
    final tracker = container.read(routeTrackerProvider.notifier);
    tracker.markPicked();
    if (Platform.isMacOS) {
      container.read(localIpProvider.notifier).value = null;
      tracker.bumpHostEpoch();
      container.read(localIpProvider.notifier).value = '192.0.2.1';
    }
    await tester.pump();
    expect(container.read(cfSelectionRouteProvider), route);
    expect(container.read(cfCandidateHistoryProvider), same(history));
    login('two');
    final switched = container.read(cfCandidateHistoryProvider);
    final before = cfManualRound(container, () => null);
    expect(switched, isNot(same(history)));
    if (Platform.isMacOS) {
      container.read(localIpProvider.notifier).value = '192.0.2.2';
    } else {
      tracker.bumpHostEpoch();
    }
    expect(
      container.read(cfSelectionRouteProvider).epoch,
      greaterThan(route.epoch),
    );
    expect(container.read(cfCandidateHistoryProvider), isNot(same(switched)));
    final after = cfManualRound(container, () => null);
    expect(before.issue(), '网络已变化，请重新测速');
    expect(after.issue(), isNull);
    expect(after.history, isNot(same(before.history)));
    login('three');
    expect(after.issue(), contains('账号或订阅'));
  });

  testWidgets('initial IP and SSID discovery do not cancel a manual round', (
    tester,
  ) async {
    if (!Platform.isMacOS) return;
    final container = ProviderContainer(
      overrides: [localIpProvider.overrideWithBuild((_, _) => null)],
    );
    addTearDown(container.dispose);
    final initial = container.read(cfNetworkEpochProvider);
    final ip = container.read(localIpProvider.notifier);
    final wifi = container.read(currentSSIDProvider.notifier);
    container.read(routeTrackerProvider.notifier).bumpHostEpoch();
    ip.value = '192.0.2.1';
    wifi.value = 'first';
    ip.value = '';
    wifi.value = null;
    ip.value = '192.0.2.1';
    wifi.value = 'first';
    expect(container.read(cfNetworkEpochProvider), initial);
    wifi.value = 'second';
    expect(container.read(cfNetworkEpochProvider), initial + 1);
  });

  testWidgets('manual recovery verifies the uplink and expires a long outage', (
    tester,
  ) async {
    if (!Platform.isMacOS) return;
    final container = ProviderContainer(
      overrides: [
        localIpProvider.overrideWithBuild((_, _) => '192.0.2.1'),
        cfCandidateHistoryProvider.overrideWithValue(CfCandidateHistory()),
      ],
    );
    addTearDown(container.dispose);
    final previous = listNetworkInterfaces;
    addTearDown(() => listNetworkInterfaces = previous);
    final interface = _Interface();
    final address = _Address();
    when(() => interface.addresses).thenReturn([address]);
    when(() => address.address).thenReturn('192.0.2.1');
    listNetworkInterfaces = ({bool includeLoopback = false}) async => [
      interface,
    ];
    Future<void> event(String kind) async {
      await tester.binding.defaultBinaryMessenger.handlePlatformMessage(
        'fl_clash/cf_path',
        const StandardMethodCodec().encodeMethodCall(
          MethodCall('changed', kind),
        ),
        (_) {},
      );
    }

    final session = container.read(cfSelectionSessionProvider)..manual = true;
    final before = container.read(cfNetworkEpochProvider);
    final network = container.read(cfNetworkEpochProvider.notifier);
    final ip = container.read(localIpProvider.notifier);
    final round = cfManualRound(container, () => null);
    await event('offline');
    ip.value = '';
    await event('restored');
    ip.value = '192.0.2.1';
    await tester.pump(const Duration(milliseconds: 300));
    expect(round.pending(), isNotNull);
    expect(round.issue(), isNotNull);
    expect(cfManualRound(container, () => null).issue(), isNotNull);
    await tester.pump(const Duration(milliseconds: 100));
    expect(round.issue(), isNull);
    expect(network.pending, isNull);
    expect(container.read(cfNetworkEpochProvider), before);
    // Re-reading only the address needs no Wi-Fi permission.
    ip.value = '';
    ip.value = '192.0.2.1';
    await tester.pump(const Duration(milliseconds: 400));
    expect(network.pending, isNull);
    expect(container.read(cfNetworkEpochProvider), before);
    final wifi = container.read(currentSSIDProvider.notifier);
    await event('offline');
    await event('restoredWifi');
    expect(network.pending, isNull);
    expect(container.read(cfNetworkEpochProvider), before + 1);
    expect(round.issue(), isNotNull);
    expect(cfManualRound(container, () => null).issue(), isNull);
    wifi.value = 'first';
    await event('offline');
    await event('restoredWifi');
    await tester.pump(const Duration(seconds: 2));
    expect(container.read(cfNetworkEpochProvider), before + 2);
    await event('offline');
    wifi.value = null;
    await event('restoredWifi');
    expect(network.pending, isNotNull);
    wifi.value = 'first';
    await tester.pump(const Duration(milliseconds: 400));
    expect(network.pending, isNull);
    expect(container.read(cfNetworkEpochProvider), before + 2);
    await event('offline');
    await event('switched');
    expect(network.pending, isNull);
    expect(container.read(cfNetworkEpochProvider), before + 3);
    await event('offline');
    await tester.pump(const Duration(seconds: 2));
    expect(network.pending, isNull);
    expect(container.read(cfNetworkEpochProvider), before + 4);
    await event('restored');
    when(() => address.address).thenReturn('192.0.2.2');
    await event('offline');
    await event('restored');
    await tester.pump(const Duration(milliseconds: 400));
    expect(container.read(cfNetworkEpochProvider), before + 6);
    session.manual = false;
    await event('offline');
    expect(network.pending, isNull);
    expect(container.read(cfNetworkEpochProvider), before + 7);
  });

  testWidgets('applied refresh keeps eligible edge hints only', (tester) async {
    await useAppPaths(Directory.systemTemp);
    final profile = Profile.normal(url: 'https://panel.example.test/sub');
    MyPlanAppliedSubscription? applied = (profileId: profile.id, version: 'v1');
    final container = ProviderContainer(
      overrides: [
        currentProfileIdProvider.overrideWithBuild((_, _) => profile.id),
        profilesProvider.overrideWith(() => TestProfiles([profile])),
        localIpProvider.overrideWithBuild((_, _) => '192.0.2.1'),
        myPlanAppliedSubscriptionProvider.overrideWith((_) => applied),
      ],
    );
    addTearDown(container.dispose);
    void apply(String? version) {
      applied = version == null
          ? null
          : (profileId: profile.id, version: version);
      container.invalidate(myPlanAppliedSubscriptionProvider);
    }

    Map endpoint(
      String name,
      int revision, {
      int up = 1,
      int down = 1,
      String path = '/path',
      String server = 'up.example',
    }) => {
      ..._proxy,
      'name': name,
      'server': server,
      'xhttp-opts': {..._proxy['xhttp-opts'] as Map, 'path': path},
      'x-horizon-cf': {
        ..._proxy['x-horizon-cf'] as Map,
        'plan': 'node/plan',
        'revision': revision,
        'endpoints': {
          'upload': {'id': 'plan/upload', 'revision': up},
          'download': {'id': 'plan/download', 'revision': down},
        },
      },
    };
    final first = cfPlans([endpoint('old', 1)]).values.single;
    final history = container.read(cfCandidateHistoryProvider);
    final now = DateTime.now();
    const ip = '198.51.100.4', other = '198.51.100.2';
    final round = CfObservationRound(first, now);
    round.edge.add((
      download: false,
      sample: {
        'ip': ip,
        'protocol': 'h3',
        'actualProtocol': 'h3',
        'successCount': 2,
      },
    ));
    round.chain.add({
      'upload': other,
      'download': other,
      'uploadProtocol': 'h2',
      'outcome': 'complete',
      'bytes': 4096,
      'maxGapMs': 0,
    });
    history.downloads.save(round);
    history.remember(first, CfProbeDirection.upload, false, [
      const MyPlanCfProbeResult(
        ip: ip,
        cidr: 'test',
        reachable: true,
        probeCount: 2,
      ),
    ]);
    apply(null);
    expect(
      container.read(cfCandidateHistoryProvider).downloads.recent(now),
      isEmpty,
    );
    apply('v2');
    final after = container.read(cfCandidateHistoryProvider);
    expect(after, isNot(same(history)));
    expect(after.downloads.recent(now).single.chain, isEmpty);
    final updated = endpoint('new', 2, down: 2);
    final next = cfPlans([updated]).values.single;
    expect(
      matchesCfChoice(
        updated,
        first,
        cfChoice(profile.id, first, CfMode.auto, null),
      ),
      isFalse,
    );
    String leading(CfPlan p, {String proto = 'h3', bool download = false}) =>
        after.downloads
            .screenOrder(
              p,
              download,
              [proto],
              const [other, '198.51.100.3', ip],
              now,
            )
            .first;
    expect(leading(next), ip);
    expect(leading(next, download: true), other);
    expect(leading(cfPlans([endpoint('new', 2, up: 2)]).values.single), other);
    expect(
      leading(cfPlans([endpoint('new', 2, path: '/other')]).values.single),
      other,
    );
    expect(
      leading(
        cfPlans([endpoint('new', 2, server: 'alt.example')]).values.single,
      ),
      other,
    );
    expect(
      leading(
        cfPlans([endpoint('new', 2, down: 3)]).values.single,
        proto: 'h2',
      ),
      isNot(ip),
    );
    expect(
      after.downloads.screenOrder(next, false, ['h3'], const [other], now),
      [other],
    );
    expect(
      after
          .sample(
            plan: next,
            direction: CfProbeDirection.upload,
            ipv6: false,
            count: 1,
            customCidrs: const ['198.51.100.0/24'],
          )
          .single
          .cidr,
      '近期优选',
    );
  });

  testWidgets('recheck the selected plan immediately before writing', (
    tester,
  ) async {
    await useAppPaths(Directory.systemTemp);
    final core = _Core();
    when(() => core.readConfig(any())).thenAnswer(
      (_) async => {
        'proxies': [
          {..._proxy, 'port': 8443},
        ],
      },
    );
    final container = ProviderContainer(
      overrides: [
        coreHandlerProvider.overrideWithValue(CoreController.scoped(core)),
      ],
    );
    addTearDown(container.dispose);
    final result = await applyCfSelection(
      container,
      plan: plan,
      previous: null,
      next: cfChoice(1, plan, CfMode.fixed, '192.0.2.1'),
      current: () => true,
    );
    expect(result, CfApplyResult.stale);
    expect(
      container.read(myPlanPortSettingsProvider).choiceFor(1, plan),
      isNull,
    );
  });

  testWidgets(
    'interruption preserves measured results without selecting them',
    (tester) async {
      tester.view.physicalSize = const Size(360, 1000);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      String? issue;
      await tester.pumpWidget(
        TestApp(
          wrapInProviderScope: true,
          locale: const Locale('zh'),
          child: MyPlanCfOptimizerSheet(
            plan: plan,
            issue: () => issue,
            twoStageProbeRunner:
                ({
                  required ipv6,
                  required sampleCount,
                  required enableDownloadTest,
                  required sniHost,
                  required customCidrs,
                  required onProgress,
                }) async {
                  const measured = MyPlanCfProbeResult(
                    ip: '192.0.2.42',
                    cidr: 'test',
                    reachable: true,
                    probeCount: 2,
                    avgRttMs: 22,
                  );
                  onProgress(
                    MyPlanCfProbeStage.latency,
                    1,
                    sampleCount,
                    measured,
                  );
                  issue = '网络已变化，请重新测速';
                  throw const FormatException('stopped');
                },
          ),
        ),
      );
      await tester.pumpAndSettle();
      final start = find.byKey(const Key('cf_probe_start_btn'));
      await tester.ensureVisible(start);
      await tester.pumpAndSettle();
      await tester.tap(start);
      await tester.pumpAndSettle();
      await tester.ensureVisible(find.text('192.0.2.42'));
      await tester.pumpAndSettle();
      expect(find.text(issue!), findsOneWidget);
      expect(find.text('已测 1 个，仅供参考'), findsOneWidget);
      expect(find.text('22 ms'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

  test(
    'only sustained quality loss after the cooldown can restart an automatic attempt',
    () async {
      final prefs = await SharedPreferences.getInstance();
      final start = DateTime.utc(2026, 1, 1);
      final budget = CfAutoBudget(prefs, 1, plan);
      expect(budget.due(start, degraded: false), isFalse);
      await budget.start(start);
      final restarted = CfAutoBudget(
        await SharedPreferences.getInstance(),
        1,
        plan,
      );
      expect(
        restarted.due(start.add(const Duration(minutes: 59)), degraded: true),
        isFalse,
      );
      final later = start.add(const Duration(hours: 1));
      expect(restarted.due(later, degraded: false), isFalse);
      expect(restarted.due(later, degraded: true), isTrue);
      expect(CfAutoBudget(prefs, 2, plan).due(start, degraded: true), isTrue);
      final quality = CfAutoQuality();
      for (final sample in [
        1200,
        1300,
        1400,
        1200,
        1200,
        1500,
        3000,
        1200,
        2900,
        3000,
      ]) {
        expect(quality.delay(sample), isFalse);
      }
      expect(quality.delay(-1), isTrue);
      expect(quality.delay(1100), isFalse);
    },
  );

  for (final change in [
    'mode',
    'download',
    'network',
    'selection',
    'delays',
    'recovered',
    'slow',
    'preflight',
    'healthy-domain',
    'managed-first',
    'pinned',
    'first-direct-down',
    'only-url',
    'direct-down',
    'changed-address',
    'qos',
    'qos-background',
    'qos-direct',
    'qos-direct-network',
    'qos-pinned',
    'qos-empty',
    'qos-same',
  ]) {
    testWidgets('uses effective groups, discards stale results on $change', (
      tester,
    ) async {
      await useAppPaths(Directory.systemTemp);
      final managed = change == 'managed-first';
      final profile = Profile.normal(
        url: managed
            ? 'https://panel.example.test/api/v1/connect/profiles/device/mihomo'
            : 'https://panel.example.test/sub',
      ).copyWith(currentGroupName: 'browse');
      if (managed) {
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(
              const MethodChannel('fl_clash/cf_path'),
              (_) async => {'epoch': 1, 'unmetered': true},
            );
      }
      final id = profile.id;
      final direct = change.startsWith('qos-direct');
      final same = change == 'qos-same';
      final single = direct || change == 'qos-empty' || change == 'qos-pinned';
      final proxy = !single && !same
          ? _proxy
          : <String, dynamic>{
              ..._proxy,
              'alpn': ['h2'],
              'x-horizon-cf': {
                ..._proxy['x-horizon-cf'] as Map,
                'upload': !direct,
                'download': !direct,
                'auto_upload': true,
                'auto_download': true,
                'same_address': true,
              },
              'xhttp-opts': {
                ..._proxy['xhttp-opts'] as Map,
                'download-settings': {
                  'server': 'up.example',
                  'tls': true,
                  'servername': 'up.example',
                  'host': 'up.example',
                  'port': 443,
                },
              },
            };
      final plan = cfPlans([proxy], includeDirect: true).values.single;
      if (!direct) {
        await MyPlanCfHeaderCache.instance.save(
          profileId: id,
          metadata: const MyPlanCfSubscriptionMetadata(mode: 'opt_in'),
        );
      }
      final budget = CfAutoBudget(
        await SharedPreferences.getInstance(),
        id,
        plan,
      );
      const currentIp = '192.0.2.1';
      final stalled = change.startsWith('qos');
      final degraded =
          stalled ||
          const {
            'delays',
            'recovered',
            'slow',
            'only-url',
            'direct-down',
            'changed-address',
          }.contains(change);
      final prior = cfChoice(id, plan, CfMode.auto, currentIp);
      final runningConfig = <String, dynamic>{
        'proxies': [proxy],
      };
      if (degraded && (!single || change == 'qos-pinned')) {
        applyCloudflareServerOverridesToRawConfig(
          rawConfig: runningConfig,
          preferences: [prior],
          profileId: id,
          effectiveCfMode: 'opt_in',
        );
        await budget.start(DateTime.now().subtract(const Duration(days: 2)));
      }
      final core = _Core();
      var evidence = !degraded && change != 'healthy-domain' && !managed;
      when(() => core.cfQuality(any(), any())).thenAnswer(
        (_) async => {
          if (evidence) 'edge': true,
          if (stalled) 'qos:edge': true,
          if (change == 'direct-down' || change == 'first-direct-down')
            'DIRECT': true,
        },
      );
      const url = 'https://probe.example.test';
      const sample = TestDelayParams(
        proxyName: 'edge',
        testUrl: url,
        timeout: 1000,
      );
      registerFallbackValue(sample);
      when(() => core.testDelay(any(), verifyHttps: true)).thenAnswer(
        (_) async => Delay(
          name: 'edge',
          url: url,
          value: change == 'recovered'
              ? 40
              : change == 'slow'
              ? 1500
              : -2,
        ),
      );
      when(() => core.readConfig(any())).thenAnswer(
        (_) async => {
          'proxies': [proxy],
          if (change == 'qos-empty')
            'x-horizon-cf-candidates': {'revision': 'r1', 'addresses': []},
        },
      );
      final preflight = Completer<void>();
      when(() => core.getProxyDefinition('edge')).thenAnswer((_) async {
        if (change == 'preflight') await preflight.future;
        return (runningConfig['proxies'] as List).single
            as Map<String, dynamic>;
      });
      final measured = Completer<void>();
      final reviews = <int?>[];
      if (stalled) {
        when(
          () => core.reviewCfTransport(
            name: plan.name,
            plan: plan.plan,
            revision: plan.revision,
            bodyBudget: any(named: 'bodyBudget'),
            confirm: any(named: 'confirm'),
          ),
        ).thenAnswer((invocation) async {
          final confirm = invocation.namedArguments[#confirm] as int?;
          reviews.add(confirm);
          if (confirm == null) {
            expectSync(
              invocation.namedArguments[#bodyBudget],
              448 * 1024 - (single ? 0 : 4096),
            );
            await measured.future;
          }
          return {'bytes': 180 * 1024, 'id': 17, 'action': 'temporary_h2'};
        });
      }
      final trials = <Invocation>[];
      const samples = [
        {
          'upload': '',
          'download': '192.0.2.31',
          'bytes': 4096,
          'outcome': 'complete',
          'maxGapMs': 1,
        },
      ];
      when(
        () => core.checkCfCandidate(
          profileId: id,
          name: plan.name,
          plan: plan.plan,
          revision: plan.revision,
          upload: null,
          download: null,
          uploadCandidates: any(named: 'uploadCandidates'),
          bodyBudget: any(named: 'bodyBudget'),
          largeFirstTrial: any(named: 'largeFirstTrial'),
          downloadCandidates: any(named: 'downloadCandidates'),
          customCidrs: any(named: 'customCidrs'),
          url: 'https://speed.cloudflare.com/__down?bytes=4096',
          timeout: any(named: 'timeout'),
        ),
      ).thenAnswer((invocation) async {
        trials.add(invocation);
        return <String, dynamic>{
          'samples': samples,
          'bytes': 4096,
          'accepted': true,
          'downloadVerified': false,
          'upload': '192.0.2.31',
          'download': '192.0.2.31',
        };
      });
      final pending = Completer<void>();
      var calls = 0;
      MyPlanAppliedSubscription? receipt = managed
          ? null
          : (profileId: id, version: 'v1');
      final container = ProviderContainer(
        overrides: [
          currentProfileIdProvider.overrideWithBuild((_, _) => id),
          profilesProvider.overrideWith(() => TestProfiles([profile])),
          myPlanManagedActiveProvider.overrideWithValue(managed),
          localIpProvider.overrideWithBuild(
            (_, _) => change == 'healthy-domain' ? null : '192.0.2.1',
          ),
          isStartProvider.overrideWithValue(true),
          suspendProvider.overrideWithValue(false),
          groupsProvider.overrideWithBuild(
            (_, _) => const [
              Group(name: 'browse', type: GroupType.Selector, now: 'edge'),
              Group(name: 'GLOBAL', type: GroupType.Selector, now: 'DIRECT'),
              Group(name: 'PROXY', type: GroupType.Selector, now: 'nested'),
              Group(name: 'nested', type: GroupType.Selector, now: 'edge'),
            ],
          ),
          coreHandlerProvider.overrideWithValue(CoreController.scoped(core)),
          safeModeProvider.overrideWithValue(false),
          myPlanAppliedSubscriptionProvider.overrideWith((_) => receipt),
          cfAutoSweepProvider.overrideWithValue((
            screen,
            snapshot,
            profile,
            cidrs,
            dualStack,
            count,
            body,
            round,
          ) async {
            expectSync(
              screen.target,
              screen.download ? plan.download : plan.upload,
            );
            expectSync(count, same ? 1 : 2);
            expectSync(screen.protocols, same ? ['h3', 'h2'] : ['h2']);
            if (degraded) expectSync(screen.currentIp, currentIp);
            calls++;
            await pending.future;
            return ['192.0.2.31'];
          }),
        ],
      );
      addTearDown(container.dispose);
      if (degraded && !single) {
        container
            .read(myPlanPortSettingsProvider.notifier)
            .update((s) => s.withCfChoice(prior));
      }
      if (change == 'pinned' || change == 'qos-pinned') {
        container
            .read(myPlanPortSettingsProvider.notifier)
            .update(
              (s) =>
                  s.withCfChoice(cfChoice(id, plan, CfMode.fixed, currentIp)),
            );
      }
      final visible = container.read(appVisibleProvider.notifier);
      visible.shown = false;
      registerCfAutoSelection(container);
      await tester.pump(const Duration(seconds: 2));
      expect(calls, 0);
      visible.shown = true;
      Future<void> switchTo(Mode mode) async {
        container
            .read(patchClashConfigProvider.notifier)
            .update((c) => c.copyWith(mode: mode));
        await tester.pump();
        await tester.pump(const Duration(seconds: 2));
      }

      if (managed) {
        await tester.pump();
        await tester.pump(const Duration(seconds: 2));
        expect(calls, 0);
        expect(budget.lastAttempt, isNull);
        final work = container.read(cfSelectionSessionProvider);
        work.manual = true;
        receipt = (profileId: id, version: 'v1');
        container.invalidate(myPlanAppliedSubscriptionProvider);
        await tester.pump();
        await tester.pump(const Duration(seconds: 2));
        expect(calls, 0);
        expect(budget.lastAttempt, isNull);
        work.manual = false;
        await tester.pump();
      } else {
        await switchTo(Mode.direct);
        expect(container.read(cfSelectionRouteProvider).name, isNull);
        expect(calls, 0);
        await switchTo(Mode.global);
        expect(container.read(cfSelectionRouteProvider).name, 'DIRECT');
        expect(calls, 0);
        await switchTo(Mode.rule);
      }
      expect(container.read(cfSelectionRouteProvider).name, 'edge');
      if (stalled) {
        expect(calls, single ? 0 : 1);
        pending.complete();
        await tester.pump();
        expect(reviews, [null]);
        if (single) expect(trials, isEmpty);
        if (same) {
          final args = trials.single.namedArguments;
          expect(args[#uploadCandidates], ['192.0.2.31']);
          expect(args[#downloadCandidates], args[#uploadCandidates]);
        }
        if (change == 'qos-direct') {
          when(() => core.getCfTransportStatus('edge')).thenAnswer(
            (_) async => {
              'upload': {'protocol': 'h3', 'bbr': true},
              'download': {'protocol': 'h2', 'reason': 'severe-qos'},
            },
          );
          await tester.pumpWidget(
            UncontrolledProviderScope(
              container: container,
              child: TestApp(
                locale: const Locale('zh', 'CN'),
                child: Scaffold(
                  title: 'Horizon',
                  body: XhttpStatusShortcut(profile: profile),
                ),
              ),
            ),
          );
          await tester.pumpAndSettle();
          expect(find.textContaining('H3 · BBR'), findsNothing);
          expect(find.textContaining('下行暂用 H2'), findsOneWidget);
          await tester.tap(find.byKey(const Key('xhttp_connection_details')));
          await tester.pumpAndSettle();
          expect(find.textContaining('H3 · BBR'), findsOneWidget);
          expect(find.textContaining('下行 · H2'), findsOneWidget);
        }
        if (change == 'qos-background') visible.shown = false;
        if (change == 'qos-direct-network') {
          container.read(localIpProvider.notifier).value = '';
        }
        await tester.pump();
        measured.complete();
        await tester.pump();
        expect(
          reviews,
          change == 'qos-background' || change == 'qos-direct-network'
              ? [null]
              : [null, 17],
        );
        verifyNever(() => core.testDelay(any(), verifyHttps: true));
        return;
      }
      if (change == 'pinned' || change == 'first-direct-down') {
        expect(calls, 0);
        expect(budget.lastAttempt, isNull);
        verifyNever(() => core.getProxyDefinition('edge'));
        return;
      }
      if (change == 'preflight') {
        await switchTo(Mode.direct);
        preflight.complete();
        await tester.pump();
        expect(calls, 0);
        expect(budget.due(DateTime.now(), degraded: true), isTrue);
        await switchTo(Mode.rule);
      }
      if (change == 'healthy-domain') {
        await tester.pumpWidget(
          UncontrolledProviderScope(
            container: container,
            child: TestApp(
              child: Scaffold(
                title: 'Horizon',
                body: CfShortcut(
                  profile: profile,
                  advanced: false,
                  cidrs: const [],
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(find.textContaining('使用域名'), findsOneWidget);
        expect(find.textContaining('已应用优选 IP'), findsNothing);
        verifyNever(() => core.testDelay(any(), verifyHttps: true));
        expect(calls, 0);
        expect(budget.lastAttempt, isNull);
        container.read(localIpProvider.notifier).value = '192.0.2.1';
        await tester.pump();
        await tester.pump(const Duration(seconds: 2));
      }
      if (managed || change == 'healthy-domain') {
        expect(calls, 1);
        expect(container.read(cfActivityProvider)?.message, contains('首次自动优选'));
        expect(budget.lastAttempt, isNotNull);
        pending.complete();
        await tester.pump();
        expect(calls, 2);
        final large = managed && Platform.isMacOS;
        expect(trials.single.namedArguments[#largeFirstTrial], large);
        expect(
          trials.single.namedArguments[#bodyBudget],
          large ? 25000000 : 448 * 1024,
        );
        verifyNever(() => core.testDelay(any(), verifyHttps: true));
        expect(
          container.read(myPlanPortSettingsProvider).choiceFor(id, plan),
          isNull,
        );
        // Re-entering on a healthy route after cooldown does not repeat the first trial.
        await budget.start(DateTime.now().subtract(const Duration(days: 2)));
        visible.shown = false;
        await tester.pump();
        visible.shown = true;
        await tester.pump();
        await tester.pump(const Duration(seconds: 2));
        expect(calls, 2);
        expect(trials, hasLength(1));
        return;
      }
      if (degraded) {
        expect(calls, 0);
        final sampleMs = change == 'slow' ? 1500 : -1;
        final report = container.read(cfRouteDelayReporterProvider)!;
        for (final value in [80, 90, 80, 85, 90, sampleMs, sampleMs]) {
          report(value);
          await tester.pump();
          expect(calls, 0);
        }
        if (change == 'changed-address') {
          container
              .read(myPlanPortSettingsProvider.notifier)
              .update(
                (s) => s.withCfChoice(
                  cfChoice(id, plan, CfMode.auto, '192.0.2.2'),
                ),
              );
        }
        evidence = change != 'only-url';
        report(sampleMs);
        await tester.pump();
      }
      if (change == 'direct-down' || change == 'changed-address') {
        verifyNever(() => core.testDelay(any(), verifyHttps: true));
        expect(calls, 0);
        expect(budget.due(DateTime.now(), degraded: true), isTrue);
        return;
      }
      if (change == 'recovered' || change == 'only-url') {
        final activity = container.read(cfActivityProvider)!;
        expect(activity.message, contains('保留当前地址'));
        expect(activity.at.isAfter(DateTime.now()), isFalse);
        expect(calls, 0);
        verify(() => core.testDelay(any(), verifyHttps: true)).called(1);
        expect(budget.due(DateTime.now(), degraded: true), isFalse);
        return;
      }
      expect(calls, 1);
      if (change == 'download') {
        final history = container.read(cfCandidateHistoryProvider).downloads;
        history.record(plan, {true: 'h2'}, samples, DateTime.now());
        pending.complete();
        await tester.pump();
        expect(calls, 2);
        expect(trials.single.namedArguments[#uploadCandidates], ['192.0.2.31']);
        expect(trials.single.namedArguments[#downloadCandidates], [
          '192.0.2.31',
        ]);
        expect(
          history.shortlist(plan, true, 'h2', {
            '192.0.2.29': 'HK',
            '192.0.2.31': 'HK',
          }, DateTime.now()).first,
          '192.0.2.31',
        );
        expect(
          container.read(myPlanPortSettingsProvider).choiceFor(id, plan),
          isNull,
        );
        return;
      }
      if (change == 'mode') {
        await switchTo(Mode.direct);
      } else if (change == 'selection') {
        container.read(groupsProvider.notifier).value = const [
          Group(name: 'PROXY', type: GroupType.Selector, now: 'DIRECT'),
        ];
      } else {
        if (Platform.isMacOS) {
          container.read(localIpProvider.notifier).value = '192.0.2.2';
        } else {
          container.read(routeTrackerProvider.notifier).bumpHostEpoch();
        }
      }
      await tester.pump();
      pending.complete();
      await tester.pump(const Duration(seconds: 2));
      expect(calls, 1);
      expect(
        container.read(myPlanPortSettingsProvider).choiceFor(id, plan),
        degraded ? prior : null,
      );
    });
  }

  testWidgets('manual split test selects both endpoints and returns one pair', (
    tester,
  ) async {
    MyPlanCfSelectionResult? selected;
    await tester.pumpWidget(
      TestApp(
        wrapInProviderScope: true,
        locale: const Locale('zh'),
        child: Builder(
          builder: (context) => TextButton(
            onPressed: () async {
              selected = await Navigator.of(context)
                  .push<MyPlanCfSelectionResult>(
                    HostPageRoute(
                      builder: (_) => MyPlanCfOptimizerSheet(
                        plan: plan,
                        advanced: true,
                        issue: () => null,
                        probeRunner: ({required sniHost}) async => [
                          MyPlanCfProbeResult(
                            ip: sniHost == 'up.example'
                                ? '192.0.2.1'
                                : '192.0.2.2',
                            cidr: 'test',
                            reachable: true,
                            probeCount: 2,
                          ),
                        ],
                      ),
                    ),
                  );
            },
            child: const Text('open'),
          ),
        ),
      ),
    );
    for (final text in ['open', '高级选项', '上下行分别测速', '测速并优选']) {
      final item = find.text(text);
      await tester.ensureVisible(item);
      await tester.pumpAndSettle();
      await tester.tap(item);
      await tester.pumpAndSettle();
    }
    expect(selected, (
      mode: CfMode.auto,
      ip: '192.0.2.1',
      downloadIp: '192.0.2.2',
    ));
    expect(
      await chooseAutomaticCfPair(
        plan: plan,
        previous: null,
        independent: true,
        pick: (targets, _, _) async =>
            targets.contains(plan.upload) ? '192.0.2.1' : null,
      ),
      isNull,
    );
  });
}
