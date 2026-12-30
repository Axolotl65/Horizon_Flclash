import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:crypto/crypto.dart';
import 'package:fl_clash/my_plan/route_measurements.dart';
import 'package:fl_clash/my_plan/view.dart';
import 'package:fl_clash/pages/home.dart';
import 'package:fl_clash/common/app_ports.dart';
import 'package:fl_clash/common/service_probe.dart' show routedOutbound;
import 'package:fl_clash/providers/ip_quality.dart';
import 'package:fl_clash/providers/outbound_ip.dart';
import 'package:fl_clash/providers/routed_probe.dart';
import 'package:fl_clash/enum/enum.dart';
import 'package:fl_clash/my_plan/cf_selection.dart';
import 'package:fl_clash/my_plan/connect_home.dart';
import 'package:fl_clash/my_plan/connect_access.dart';
import 'package:fl_clash/my_plan/connect_protocol.dart';
import 'package:fl_clash/views/dashboard/widgets/widgets.dart';
import 'package:fl_clash/models/models.dart';
import 'package:fl_clash/my_plan/cf_auto_selection.dart';
import 'package:fl_clash/my_plan/managed_dashboard.dart';
import 'package:fl_clash/my_plan/managed_surface.dart';
import 'package:fl_clash/my_plan/models.dart';
import 'package:fl_clash/my_plan/profile_integrity.dart';
import 'package:fl_clash/my_plan/routing_tree_models.dart';
import 'package:fl_clash/my_plan/routing_tree_view.dart';
import 'package:fl_clash/my_plan/state.dart';
import 'package:fl_clash/my_plan/subscription_sync.dart';
import 'package:fl_clash/providers/providers.dart';
import 'package:fl_clash/ui/ui.dart';
import 'package:fl_clash/state.dart';
import 'package:fl_clash/views/dashboard/dashboard.dart';
import 'package:fl_clash/views/navigation.dart';
import 'package:fl_clash/views/tools.dart';
import 'package:fl_clash/views/profiles/profiles.dart';
import 'package:flutter/services.dart' show FontLoader;
import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../helpers/app_paths.dart';
import '../helpers/test_app.dart';
import '../helpers/test_profiles.dart';

class _DashboardIp extends OutboundIpProbe {
  @override
  RoutedProbeState<String, IpInfo> build() => const RoutedProbeState({
    routedOutbound: ProbeEntry(
      phase: ProbePhase.fresh,
      value: IpInfo(ip: '203.0.113.9', countryCode: 'JP'),
    ),
  });

  @override
  void watch(String target) {}

  @override
  void unwatch(String target) {}
}

const profile = Profile(
  id: 1,
  label: 'Horizon · panel.example.test',
  url: 'https://panel.example.test/api/v1/connect/profiles/test/mihomo',
  type: ProfileType.url,
  autoUpdateDuration: Duration.zero,
);
final other = profile.copyWith(
  id: 2,
  url: 'https://other.example.test/b',
  label: 'Local',
);

class _DeviceClient extends ConnectClient {
  final switches = <(String, int)>[];
  @override
  Future<ConnectTokens> refresh(ConnectTokens tokens) async => tokens;
  @override
  Future<int> switchDeviceMode(
    ConnectTokens tokens, {
    required String mode,
    required int version,
  }) async {
    switches.add((mode, version));
    return version + 1;
  }
}

class _DeviceDownload extends ProfilesAction {
  _DeviceDownload(this.save);
  final Future<void> Function() save;
  @override
  Future<void> updateProfile(
    Profile profile, {
    bool showLoading = false,
    bool restore = false,
  }) => save();
}

final deviceClient = _DeviceClient();
final session = MyPlanSession(
  grant: ConnectAccess(
    deviceClient,
    ConnectTokens.restore(
      '{"issuer":"https://panel.example.test","capabilities":["profile"],"refresh_token":"fcr_test","device_id":"test","username":"demo","account_id":"demo"}',
    ),
  ),
  server: Uri.parse('https://panel.example.test'),
  username: 'demo',
  plan: null,
);
const fields = {
  'entry': {'kind': 'auto'},
  'access': {'protocol': 'auto'},
  'exit': {'kind': 'direct', 'fallbacks': []},
  'action': 'custom',
};
final route = {
  ...fields,
  'entry': {'kind': 'managed', 'id': 'entry'},
};
final tree = MyPlanRoutingTree.fromJson({
  'node_options': [
    {'node_id': 'entry', 'name': '东京'},
    {
      'node_id': 'home',
      'name': '家宽',
      'role': 'egress',
      'can_act_as_egress': true,
    },
    for (final (id, name) in [('sg', '新加坡'), ('ph', '菲律宾')])
      {
        'node_id': id,
        'name': name,
        'role': 'egress',
        'can_act_as_egress': true,
      },
    {'node_id': 'reserve', 'name': '应急', 'route_class': 'cn2_gia'},
  ],
  'preferences': {
    'revision': 12,
    'dns': {
      'default': ['https://dns.example.test/dns-query'],
      'direct': ['192.0.2.1'],
      'ipv6': true,
    },
    'template_revision': 5,
    'policy_revision': 9,
    'candidates': {
      for (final scene in ['Default', ...myPlanRoutingTreeSceneKeys])
        scene: {
          'editable': true,
          if (scene == 'AdBlock') 'actions': ['reject', 'direct'],
          if (scene == 'CN-Direct') 'actions': ['direct', 'custom'],
          'entry': ['entry', if (scene == 'Default') 'reserve'],
          'exit': ['home', 'sg', 'ph'],
          'plans': {
            'entry': ['direct'],
          },
          'upload_plans': {
            'entry': ['relay-up'],
          },
          'download_plans': {
            'entry': ['direct'],
          },
          'upload': ['relay'],
          'download': [],
        },
    },
    'resolved': {
      'Default': route,
      for (final scene in myPlanRoutingTreeSceneKeys)
        scene: scene == 'AdBlock'
            ? {'action': 'reject'}
            : {...route, 'source': 'default'},
    },
    'baseline': {
      'Default': route,
      'Media': {'source': 'default'},
    },
    'overrides': {},
    'recommendations': [],
    'favorites': [],
  },
});

const output = String.fromEnvironment('ROUTE_SCREENSHOTS');
const fontPath = String.fromEnvironment('ROUTE_FONT');
final boundary = GlobalKey();

Future<void> capture(WidgetTester tester, String name) async {
  if (output.isEmpty) return;
  await tester.runAsync(() async {
    final box =
        boundary.currentContext!.findRenderObject() as RenderRepaintBoundary;
    final image = await box.toImage();
    final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
    await File('$output/$name.png').writeAsBytes(bytes!.buffer.asUint8List());
    image.dispose();
  });
}

void main() {
  Future<void> press(WidgetTester tester, String key) async {
    final button = find.byKey(Key(key));
    await Scrollable.ensureVisible(tester.element(button), alignment: .45);
    await tester.pumpAndSettle();
    await tester.tap(button);
    await tester.pumpAndSettle();
  }

  test('scene, direction and policy revision determine eligibility', () {
    final prefs = tree.preferences!;
    expect(prefs.permits('Default', 'entry', 'reserve'), isTrue);
    expect(prefs.permits('Media', 'entry', 'reserve'), isFalse);
    expect(prefs.permits('Media', 'upload', 'relay'), isTrue);
    expect(prefs.permits('Media', 'download', 'relay'), isFalse);
    expect(prefs.permitsPlan('Media', 'entry', 'plans', 'direct'), isTrue);
    expect(prefs.permitsPlan('Unknown', 'entry', 'plans', 'direct'), isFalse);
    expect(
      prefs.deniedNode('Media', {
        'access': {
          'xhttp_directions': {
            'upload': {'plan_id': 'relay-up'},
            'download': {'plan_id': 'relay-up'},
          },
        },
      }),
      'entry',
    );
    expect(
      prefs.deniedNode('Media', {
        'exit': {
          'kind': 'managed',
          'id': 'home',
          'fallbacks': [
            {'kind': 'managed', 'id': 'reserve'},
          ],
        },
      }),
      'reserve',
    );
    expect(
      prefs.confirms({
        'base_revision': 11,
        'policy_revision': 8,
        'changes': [],
      }),
      isFalse,
    );
  });
  setUpAll(() async {
    final temp = Directory.systemTemp.createTempSync('connect-home-');
    addTearDown(() => temp.deleteSync(recursive: true));
    await useAppPaths(temp);
    globalState.lastConfigCounts = (groups: 0, proxies: 0, rules: 0);
    addTearDown(() => globalState.lastConfigCounts = null);
    if (fontPath.isEmpty) return;
    final font = FontLoader('Preview')
      ..addFont(
        File(fontPath).readAsBytes().then((bytes) => bytes.buffer.asByteData()),
      );
    await font.load();
  });
  setUp(() => SharedPreferences.setMockInitialValues({}));
  test(
    'a clear removes one segment while a fixed combination preserves auto',
    () {
      final prefs = RoutePreferences({
        ...tree.preferences!.json,
        'overrides': {
          'Media': {'source': 'fixed', ...fields},
        },
      });
      final draft = RouteDraft();
      draft.replace(prefs, 'Media', {...fields}..remove('exit'));
      final change = prefs.patch(draft.edits)['changes'].single;
      expect(change['clear'], ['source', 'exit']);
      expect(change.containsKey('set'), false);
      final fresh = RoutePreferences({
        ...tree.preferences!.json,
        'revision': 13,
        'overrides': {
          'Media': {
            'source': 'fixed',
            ...fields,
            'entry': {'kind': 'managed', 'id': 'entry'},
          },
        },
      });
      draft.rebase(fresh);
      expect(draft.edits['Media']?['entry'], {
        'kind': 'managed',
        'id': 'entry',
      });
      expect(fresh.patch(draft.edits)['changes'].single['clear'], [
        'source',
        'exit',
      ]);
      expect(draft.preview(fresh, 'Media')['entry'], {
        'kind': 'managed',
        'id': 'entry',
      });
      draft.replace(prefs, 'Media', {});
      expect(prefs.patch(draft.edits)['changes'], [
        {'scene': 'Media', 'reset': true},
      ]);
    },
  );

  testWidgets(
    'first launch can skip setup persistently and reopen without changing profiles',
    (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(390, 844);
      addTearDown(tester.view.reset);
      Future<void> mount({
        bool safe = false,
        List<Profile> profiles = const [],
      }) async {
        final container = ProviderContainer(
          overrides: [
            safeModeProvider.overrideWithValue(safe),
            profilesProvider.overrideWith(() => TestProfiles(profiles)),
          ],
        );
        globalState.container = container;
        addTearDown(container.dispose);
        container.read(viewSizeProvider.notifier).value =
            tester.view.physicalSize;
        await tester.pumpWidget(
          UncontrolledProviderScope(
            key: UniqueKey(),
            container: container,
            child: TestApp(
              locale: const Locale('zh', 'CN'),
              theme: ThemeData(
                fontFamily: fontPath.isEmpty ? null : 'Preview',
                colorScheme: seededColorScheme(
                  seedColor: const Color(0xff007aff),
                  brightness: Brightness.light,
                ),
              ),
              child: RepaintBoundary(key: boundary, child: const ConnectHome()),
            ),
          ),
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 500));
      }

      await mount(safe: true);
      expect(find.byType(DashboardView), findsOneWidget);
      await mount(profiles: [other]);
      expect(find.byType(DashboardView), findsOneWidget);
      await mount();
      expect(find.text('扫码添加'), findsOneWidget);
      expect(find.text('打开登录网页'), findsOneWidget);
      await capture(tester, 'guide-390');
      await tester.ensureVisible(find.text('使用经典版 FlClash'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('使用经典版 FlClash'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));
      expect(find.byType(DashboardView), findsOneWidget);
      await mount();
      expect(find.byType(DashboardView), findsOneWidget);
      expect(find.text('Horizon'), findsNothing);
      await capture(tester, 'classic-390');
      final container = globalState.container;
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: const TestApp(locale: Locale('zh', 'CN'), child: ToolsView()),
        ),
      );
      await tester.pump(const Duration(milliseconds: 500));
      final guide = find.text('重新打开使用引导');
      await tester.ensureVisible(guide);
      await tester.tap(guide);
      await tester.pump();
      await tester.pump(const Duration(seconds: 1));
      expect(find.byType(SubscriptionGuide), findsOneWidget);
      expect(container.read(profilesProvider), isEmpty);
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(seconds: 5));
    },
  );
  testWidgets(
    'source grouping and temporary modes preserve the ordinary profile',
    (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(390, 844);
      addTearDown(tester.view.reset);
      final uncertain = profile.copyWith(
        id: 3,
        label: '旧订阅',
        url: 'https://panel.example.test/sub/example',
      );
      final profiles = [other, profile, uncertain];
      final store = MyPlanProfileIntegrityStore();
      MyPlanProfileBaseline baseline(String mode) => MyPlanProfileBaseline(
        devicePlan: (name: '工作', mode: mode, source: 'device'),
        profileId: profile.id,
        url: profile.url,
        label: profile.label,
        accountKey: myPlanAccountKey(session),
        yamlSha256: sha256.convert([1]).toString(),
        downloadedVersion: sha256.convert([1]).toString(),
        appliedVersion: sha256.convert([1]).toString(),
        metaDigest: computeProfileMetaDigest(profile),
        syncedAtIso: '',
      );
      await store.save(baseline('basic'));
      final dashboard = MyPlanDashboard(
        usage: MyPlanUsage(
          periodUsedBillableBytes: 179 * 100000000,
          periodQuotaBillableBytes: 1000000000000,
          periodStart: DateTime.utc(2026),
          periodEnd: DateTime.utc(2027),
          resetMode: 'manual',
          resetDay: null,
        ),
        nodes: [
          const MyPlanNodeSummary(
            nodeId: 'entry',
            name: '日本 01',
            countryEmoji: '🇯🇵',
            periodBillableBytes: 4500000000,
            bandwidthUsedBytes: 4400000000,
            bandwidthQuotaBytes: 1200000000000,
            role: 'edge',
            healthSummary: 'good',
            canActAsEgress: true,
          ),
          const MyPlanNodeSummary(
            nodeId: 'home',
            name: '美国家宽',
            countryEmoji: '🇺🇸',
            billingMultiplierMillis: 2000,
            periodBillableBytes: 1432000000,
            bandwidthUsedBytes: 293000000000,
            bandwidthQuotaBytes: 600000000000,
            role: 'egress',
            healthSummary: 'good',
          ),
          const MyPlanNodeSummary(
            nodeId: 'ph',
            name: '菲律宾 01',
            countryEmoji: '🇵🇭',
            role: 'egress',
            healthSummary: 'good',
            billingMultiplierMillis: 1500,
            periodBillableBytes: 537000000,
            bandwidthUsedBytes: 3500000000,
            bandwidthQuotaBytes: 0,
          ),
          for (int i = 1; i <= 4; i++)
            MyPlanNodeSummary(
              nodeId: 'us$i',
              bandwidthUsedBytes: i * 3000000000,
              bandwidthQuotaBytes: i == 1 ? 0 : 500000000000,
              name: '美国 0$i',
              countryEmoji: '🇺🇸',
              role: 'edge',
              healthSummary: i == 3 ? 'unavailable' : 'good',
            ),
        ],
        mihomoSubscriptionUrl: Uri.parse(profile.url),
      );
      MyPlanRoutingTree managedTree() => MyPlanRoutingTree.fromJson({
        'device_plan_version': 4 + deviceClient.switches.length,
        'node_options': [
          for (final node in dashboard.nodes)
            {
              'node_id': node.nodeId,
              'name': node.name,
              'role': node.role,
              'can_act_as_egress': node.canActAsEgress,
            },
        ],
        'preferences': {
          ...tree.preferences!.json,
          'candidates': {
            for (final scene in ['Default', ...myPlanRoutingTreeSceneKeys])
              scene: {
                'editable': true,
                'entry': ['entry', 'us1', 'us2'],
                'exit': ['home', 'ph'],
              },
          },
        },
      });
      final container = ProviderContainer(
        overrides: [
          myPlanPreferencesProvider(session).overrideWith(
            (_) async => const MyPlanWorkspacePreference(
              mappedUserId: 'example',
              workspaceMode: 'advanced',
              localRouterDnsMode: 'default',
            ),
          ),
          myPlanSmartRoutingProvider(
            session,
          ).overrideWith((_) async => const MyPlanSmartRouting()),
          routePathsProvider.overrideWith(
            (_) async => const {
              'Tokyo': (entry: 'entry', exit: null),
              'Home': (entry: 'entry', exit: 'home'),
              'Island': (entry: 'entry', exit: 'ph'),
            },
          ),
          groupsProvider.overrideWithValue(const [
            Group(
              name: 'PROXY',
              now: 'Tokyo',
              type: GroupType.Selector,
              all: [
                Proxy(name: 'Tokyo', type: 'ss'),
                Proxy(name: 'Home', type: 'ss'),
                Proxy(name: 'Island', type: 'ss'),
              ],
            ),
          ]),
          for (final (name, delay) in [
            ('Tokyo', 95),
            ('Home', 212),
            ('Island', -1),
          ]) ...[
            delayProvider(proxyName: name).overrideWithValue(delay),
            delayTestPhaseProvider(proxyName: name).overrideWithValue(null),
          ],
          realSelectedProxyStateProvider(
            'PROXY',
          ).overrideWithValue(const SelectedProxyState(proxyName: 'Tokyo')),
          safeModeProvider.overrideWithValue(false),
          isStartProvider.overrideWithValue(true),
          heldCoreStatusProvider.overrideWithBuild(
            (_, _) => CoreStatus.connected,
          ),
          outboundIpProbeProvider.overrideWith(_DashboardIp.new),
          ipQualityProvider.overrideWith(
            (_, ip) async => IpQuality(
              ip: ip,
              source: IpQualitySource.ipLocate,
              type: IpType.residential,
              organization: 'Example ISP',
              asn: 64500,
            ),
          ),
          profilesProvider.overrideWith(() => TestProfiles(profiles)),
          currentProfileIdProvider.overrideWithBuild((_, _) => profile.id),
          myPlanProfileIntegrityStoreProvider.overrideWithValue(store),
          myPlanProfileBytesReaderProvider.overrideWithValue(
            (_) async => Uint8List.fromList([1]),
          ),
          profilesActionProvider.overrideWith(
            () => _DeviceDownload(
              () => store.save(baseline(deviceClient.switches.last.$1)),
            ),
          ),
          myPlanDashboardProvider(session).overrideWith((_) async => dashboard),
          myPlanRoutingTreeProvider(
            session,
          ).overrideWithBuild((_, _) async => managedTree()),
        ],
      );
      addTearDown(container.dispose);
      navigationPort = navigation;
      addTearDown(() => navigationPort = null);
      globalState.container = container;
      container.read(myPlanSessionProvider.notifier).signIn(session);
      addTearDown(session.grant!.closeLocal);
      container
          .read(patchClashConfigProvider.notifier)
          .update((s) => s.copyWith(mode: Mode.global));
      expect(container.read(effectiveOutboundModeProvider), Mode.rule);
      await container
          .read(setupActionProvider.notifier)
          .changeMode(Mode.direct);
      expect(container.read(effectiveOutboundModeProvider), Mode.rule);
      await store.save(baseline('advanced'));
      container.read(myPlanProfileIntegrityTickProvider.notifier).bump();
      await container
          .read(setupActionProvider.notifier)
          .changeMode(Mode.direct);
      expect(container.read(effectiveOutboundModeProvider), Mode.direct);
      container.read(currentProfileIdProvider.notifier).value = other.id;
      expect(container.read(effectiveOutboundModeProvider), Mode.global);
      container.read(currentProfileIdProvider.notifier).value = profile.id;
      expect(container.read(effectiveOutboundModeProvider), Mode.rule);
      Future<void> render(Widget child, {bool dark = false}) async {
        container.read(viewSizeProvider.notifier).value =
            tester.view.physicalSize;
        await tester.pumpWidget(
          UncontrolledProviderScope(
            container: container,
            child: TestApp(
              locale: const Locale('zh', 'CN'),
              theme: ThemeData(
                fontFamily: fontPath.isEmpty ? null : 'Preview',
                colorScheme: seededColorScheme(
                  seedColor: const Color(0xff007aff),
                  brightness: dark ? Brightness.dark : Brightness.light,
                ),
              ),
              child: RepaintBoundary(key: boundary, child: child),
            ),
          ),
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 500));
      }

      container
          .read(trafficsProvider.notifier)
          .addTraffic(const Traffic(up: 1024 * 80, down: 1024 * 1024 * 6));
      container
          .read(cfActivityProvider.notifier)
          .record('东京  42 ms', at: DateTime(2026, 12, 12, 14, 36));
      tester.view.physicalSize = const Size(1220, 845);
      container
          .read(appSettingProvider.notifier)
          .update((s) => s.copyWith(sidebarExpanded: true));
      await render(const HomePage());
      await capture(tester, 'advanced');
      expect(find.byKey(const Key('horizon_account')), findsOneWidget);
      expect(find.text('线路与分流'), findsOneWidget);
      await tester.tap(find.byKey(const Key('horizon_account')));
      await tester.pumpAndSettle();
      expect(find.text('普通模式'), findsOneWidget);
      await tester.tap(find.text('普通模式'));
      await tester.pumpAndSettle();
      expect(find.text('切换到普通模式？'), findsOneWidget);
      expect(deviceClient.switches, isEmpty);
      await tester.tap(find.text('切换'));
      await tester.pumpAndSettle();
      expect(deviceClient.switches, [('basic', 4)]);
      expect(container.read(horizonAdvancedProvider), isFalse);
      expect(find.text('使用其他订阅'), findsOneWidget);
      expect(find.text('添加订阅'), findsNothing);
      container
          .read(currentPageLabelProvider.notifier)
          .toPage(PageLabel.dashboard);
      await tester.pumpAndSettle();
      expect(find.text('线路与分流'), findsNothing);
      expect(find.text('首页'), findsWidgets);
      await capture(tester, 'basic');
      container
          .read(currentPageLabelProvider.notifier)
          .toPage(PageLabel.horizonSettings);
      await tester.pumpAndSettle();
      expect(find.byType(BasicSettings), findsOneWidget);
      await tester.tap(find.byKey(const Key('horizon_account')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('进阶模式'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('切换'));
      await tester.pumpAndSettle();
      expect(deviceClient.switches, [('basic', 4), ('advanced', 5)]);
      expect(find.text('添加订阅'), findsOneWidget);
      await capture(tester, 'subscriptions');
      tester.view.physicalSize = const Size(390, 844);
      await render(const HomePage(), dark: true);
      await tester.pumpAndSettle();
      expect(find.text('添加订阅'), findsOneWidget);
      await capture(tester, 'subscriptions-mobile');
      expect(tester.takeException(), isNull);
      container
          .read(currentPageLabelProvider.notifier)
          .toPage(PageLabel.dashboard);
      await tester.pumpAndSettle();
      for (final width in [1320, 820, 390]) {
        tester.view.physicalSize = Size(
          width.toDouble(),
          width == 390 ? 844 : 850,
        );
        await render(const ConnectHome());
        expect(
          find.byKey(const Key('dashboard_usage_progress')),
          findsOneWidget,
        );
        expect(find.textContaining('本机超时'), findsOneWidget);
        expect(find.byType(ManagedSubscriptionCard), findsOneWidget);
        expect(find.byType(CurrentOutboundCard), findsNothing);
        expect(find.byType(ProfilesCard), findsNothing);
        expect(find.byType(ProxyGroupsCard), findsNothing);
        expect(find.byType(ProxyGroupsSummaryCard), findsNothing);
        expect(find.byType(OutboundModeBar), findsNothing);
        expect(find.byType(OutboundModeCard), findsNothing);
        expect(find.textContaining('42 ms'), findsOneWidget);
        expect(tester.takeException(), isNull);
        expect(find.text('入口'), findsOneWidget);
        expect(find.text('出口'), findsOneWidget);
        await capture(tester, 'home-$width');
      }
      Future<void> revealRoute(String key) async {
        final target = find.byKey(Key(key));
        await Scrollable.ensureVisible(tester.element(target), alignment: .45);
        await tester.pump();
      }

      Future<void> tapRoute(String key) async {
        await revealRoute(key);
        await tester.tap(find.byKey(Key(key)));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 400));
      }

      await tester.tap(find.byKey(const Key('dashboard_scene_Default')));
      expect(container.read(shownPageLabelProvider), PageLabel.horizonRoutes);
      for (final width in [1320, 820, 390]) {
        tester.view.physicalSize = Size(
          width.toDouble(),
          width == 390 ? 844 : 850,
        );
        final dockInset = width == 390 ? 84.0 : 0.0;
        await render(
          BottomInsetScope(
            inset: dockInset,
            child: const MyPlanView(section: PageLabel.horizonRoutes),
          ),
        );
        await tester.pump(const Duration(milliseconds: 500));
        expect(find.byKey(const Key('my_plan_summary_header')), findsNothing);
        expect(find.byKey(const Key('my_plan_segmented_tabs')), findsNothing);
        await tapRoute('part_entry');
        await capture(tester, 'entry-$width');
        await tapRoute('part_exit');
        await capture(tester, 'exit-$width');
        expect(find.byKey(const Key('pick_exit_managed_home')), findsOneWidget);
        expect(find.byKey(const Key('routing_save')), findsNothing);
        await tapRoute('pick_exit_managed_ph');
        final save = find.byKey(const Key('routing_save'));
        await revealRoute('routing_save');
        expect(save.hitTestable(), findsOneWidget);
        expect(
          tester.getTopLeft(find.byKey(const Key('part_exit'))).dy -
              tester.getBottomLeft(save).dy,
          greaterThanOrEqualTo(16),
        );
        await capture(tester, 'save-$width');
        final scroll = Scrollable.of(tester.element(save)).position;
        scroll.jumpTo(scroll.maxScrollExtent);
        await tester.pump();
        final reset = find.byKey(const Key('clear_exit'));
        expect(reset.hitTestable(), findsOneWidget);
        expect(
          tester.getBottomLeft(reset).dy,
          lessThanOrEqualTo(tester.view.physicalSize.height - dockInset - 64),
        );
        await capture(tester, 'footer-$width');
        scroll.jumpTo(0);
        await tester.pump();
        await tapRoute('routing_undo');
        scroll.jumpTo(0);
        await tester.pump();
        expect(tester.takeException(), isNull);
      }
      await render(const ConnectHome());
      expect(find.byKey(const Key('dashboard_scene_Media')), findsNothing);
      await render(
        const MyPlanView(section: PageLabel.horizonRoutes),
        dark: true,
      );
      await tester.pump(const Duration(milliseconds: 500));
      expect(find.byType(MyPlanRoutingTreeSection), findsOneWidget);
      expect(find.byKey(const Key('my_plan_segmented_tabs')), findsNothing);
      await capture(tester, 'scene-390-dark');
      await render(const ConnectHome());
      container.read(currentProfileIdProvider.notifier).value = other.id;
      await tester.pump();
      expect(find.byType(DashboardView), findsOneWidget);
      expect(container.read(shownPageLabelProvider), PageLabel.dashboard);
      expect(
        container
            .read(navigationItemsStateProvider)
            .value
            .map((item) => item.label),
        isNot(contains(PageLabel.myPlan)),
      );
      container.read(currentProfileIdProvider.notifier).value = profile.id;
      await tester.pump();
      expect(find.byType(ManagedSubscriptionCard), findsOneWidget);
      await render(const ProfilesView());
      expect(find.text('旧订阅'), findsNothing);
      expect(find.text('panel.example.test'), findsNothing);
      expect(find.text('Local'), findsOneWidget);
      await capture(tester, 'profiles-signed-in');
      await render(const ConnectHome());
      container.read(myPlanSessionProvider.notifier).signOut();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));
      expect(find.text('未登录'), findsOneWidget);
      expect(find.text('我的订阅'), findsNothing);
      expect(find.textContaining('42 ms'), findsNothing);
      await capture(tester, 'restricted-390');
      await render(const ProfilesView(recovery: true));
      expect(find.text('本地副本'), findsOneWidget);
      expect(container.read(profilesProvider), profiles);
      expect(find.text('已停止同步 · 请从网页重新授权'), findsOneWidget);
      await capture(tester, 'profiles-390');
      await render(const ProfilesView());
      await tester.tap(find.byTooltip('添加配置'));
      await tester.pumpAndSettle();
      expect(find.text('连接 Horizon'), findsOneWidget);
      expect(find.text('文件'), findsOneWidget);
      expect(find.text('链接'), findsOneWidget);
      await tester.tap(find.text('连接 Horizon'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('打开登录网页'));
      await tester.pumpAndSettle();
      expect(find.text('Horizon 服务地址'), findsOneWidget);
      expect(container.read(profilesProvider), profiles);
    },
  );

  testWidgets('ads and China sites present only allowed destinations', (
    tester,
  ) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(390, 844);
    addTearDown(tester.view.reset);
    final draft = RouteDraft()..scene = 'AdBlock';
    await tester.pumpWidget(
      TestApp(
        wrapInProviderScope: true,
        locale: const Locale('zh', 'CN'),
        theme: ThemeData(fontFamily: fontPath.isEmpty ? null : 'Preview'),
        child: RepaintBoundary(
          key: boundary,
          child: Scaffold(
            title: 'Horizon',
            body: ListView(
              padding: const EdgeInsets.fromLTRB(16, 80, 16, 16),
              children: [
                MyPlanRoutingTreeSection(
                  tree: MyPlanRoutingTree(
                    devicePlanVersion: 7,
                    nodeOptions: tree.nodeOptions,
                    preferences: tree.preferences,
                  ),
                  onOpenWeb: () {},
                  nodes: const [],
                  draft: draft,
                  isAdvancedMode: true,
                  onSaveTree: (_) async => true,
                  cfShortcut: const CfShortcut(
                    profile: profile,
                    advanced: false,
                    cidrs: [],
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('reject')), findsOneWidget);
    expect(find.byKey(const Key('direct')), findsOneWidget);
    expect(find.byKey(const Key('pick_entry_auto_')), findsNothing);
    await press(tester, 'scene_DNS');
    await tester.pumpAndSettle();
    expect(find.text('192.0.2.1'), findsOneWidget);
    Navigator.of(tester.element(find.text('192.0.2.1'))).pop();
    await tester.pumpAndSettle();
    await press(tester, 'scene_CN-Direct');
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('reject')), findsNothing);
    expect(find.byKey(const Key('route_proxy')), findsOneWidget);
    await press(tester, 'direct');
    expect(draft.edits['CN-Direct']?['action'], 'direct');
    await press(tester, 'route_proxy');
    expect(draft.edits['CN-Direct']?['source'], 'default');

    await capture(tester, 'cf-390');
  });

  testWidgets('Final is advanced-only and edits never replace Default', (
    tester,
  ) async {
    final prefs = tree.preferences!;
    final model = MyPlanRoutingTree.fromJson({
      'node_options': [
        {'node_id': 'entry', 'name': '东京'},
        {
          'node_id': 'home',
          'name': '家宽',
          'role': 'egress',
          'can_act_as_egress': true,
        },
      ],
      'preferences': {
        ...prefs.json,
        'resolved': {
          ...prefs.resolved,
          'Final': {...route, 'source': 'default'},
        },
        'baseline': {
          ...prefs.baseline,
          'Final': {'source': 'default'},
        },
        'candidates': {
          ...prefs.candidates,
          'Final': {
            ...prefs.candidates['Media']!,
            'actions': ['direct', 'reject', 'custom'],
          },
        },
      },
    });
    final draft = RouteDraft()..scene = 'Final';
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    for (final (width, advanced) in [
      (390, false),
      (390, true),
      (820, true),
      (1600, true),
    ]) {
      tester.view.physicalSize = Size(
        width.toDouble(),
        width == 390
            ? 844
            : width == 820
            ? 1180
            : 1000,
      );
      await tester.pumpWidget(
        TestApp(
          wrapInProviderScope: true,
          locale: const Locale('zh', 'CN'),
          theme: ThemeData(
            fontFamily: fontPath.isEmpty ? null : 'Preview',
            brightness: width == 820 ? Brightness.dark : Brightness.light,
          ),
          child: RepaintBoundary(
            key: boundary,
            child: Scaffold(
              title: 'Horizon',
              body: ListView(
                padding: const EdgeInsets.fromLTRB(16, 80, 16, 16),
                children: [
                  MyPlanRoutingTreeSection(
                    tree: model,
                    draft: draft,
                    nodes: const [],
                    isAdvancedMode: advanced,
                    onSaveTree: (_) async => true,
                  ),
                ],
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      if (!advanced) {
        expect(find.byKey(const Key('routing_inherited')), findsOneWidget);
        expect(find.byKey(const Key('routing_view_switch')), findsNothing);
        expect(find.byKey(const Key('scene_Final')), findsNothing);
        expect(find.text('漏网之鱼'), findsNothing);
        continue;
      }
      expect(find.text('漏网之鱼'), findsWidgets);
      expect(find.text('跟随默认'), findsOneWidget);
      await capture(tester, 'final-$width');
      if (width == 1600) {
        expect(find.byKey(const Key('scene_Final')), findsOneWidget);
        for (final (label, action) in [('本机直连', 'direct'), ('拦截', 'reject')]) {
          await tester.tap(find.byKey(const Key('route_source')));
          await tester.pumpAndSettle();
          await tester.tap(find.text(label).last);
          await tester.pumpAndSettle();
          expect(draft.edits, {
            'Final': {'action': action},
          });
        }
        await tester.tap(find.byKey(const Key('route_reset')));
        await tester.pumpAndSettle();
        expect(draft.edits, isEmpty);
        await press(tester, 'part_exit');
        await press(tester, 'pick_exit_managed_home');
        await tester.pumpAndSettle();
        expect(draft.edits.keys, ['Final']);
        expect(draft.edits['Final']?['exit']['id'], 'home');
        expect(
          draft.preview(model.preferences!, 'Default')['entry']['id'],
          'entry',
        );
      }
    }
  });

  testWidgets('relay intent requires an eligible plan, not a literal plan ID', (
    tester,
  ) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(1360, 900);
    addTearDown(tester.view.reset);
    for (final relay in [true, false]) {
      final model = MyPlanRoutingTree.fromJson({
        'node_options': [
          {
            'node_id': 'entry',
            'name': '东京',
            'entry_plans': [
              {
                'id': 'plan',
                'protocol': 'xhttp',
                'upload_source': relay ? 'cloudflare' : 'direct',
                'download_source': 'direct',
              },
            ],
          },
        ],
        'preferences': {
          ...tree.preferences!.json,
          'resolved': {
            ...tree.preferences!.resolved,
            'Default': {
              ...route,
              'access': {'protocol': 'auto', 'entry_plan_id': '@relay'},
            },
          },
        },
      });
      await tester.pumpWidget(
        TestApp(
          wrapInProviderScope: true,
          locale: const Locale('zh', 'CN'),
          theme: ThemeData(fontFamily: fontPath.isEmpty ? null : 'Preview'),
          child: RepaintBoundary(
            key: boundary,
            child: Scaffold(
              title: 'Horizon',
              body: ListView(
                children: [
                  MyPlanRoutingTreeSection(
                    tree: model,
                    nodes: const [],
                    isAdvancedMode: true,
                    onSaveTree: (_) async => false,
                  ),
                ],
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text(relay ? '自动中转' : '方案不可用'), findsOneWidget);
      if (relay) await capture(tester, 'relay');
    }
  });

  testWidgets('expanded scenes scroll without pushing the editor off screen', (
    tester,
  ) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(1100, 680);
    addTearDown(tester.view.reset);
    final draft = RouteDraft()..expanded = 'entry';
    draft.replace(tree.preferences!, 'Default', {
      ...route,
      'access': {'protocol': 'auto', 'entry_plan_id': 'direct'},
      'exit': {'kind': 'managed', 'id': 'home', 'fallbacks': []},
    });
    await tester.pumpWidget(
      TestApp(
        wrapInProviderScope: true,
        locale: const Locale('zh', 'CN'),
        theme: ThemeData(fontFamily: fontPath.isEmpty ? null : 'Preview'),
        child: RepaintBoundary(
          key: boundary,
          child: Scaffold(
            title: 'Horizon',
            body: AppBarClearance(
              child: ListView(
                padding: const EdgeInsets.all(16),
                children: [
                  MyPlanRoutingTreeSection(
                    tree: tree,
                    draft: draft,
                    nodes: const [],
                    isAdvancedMode: true,
                    onSaveTree: (_) async => false,
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    final save = find.byKey(const Key('routing_save'));
    await press(tester, 'part_entry');
    await press(tester, 'pick_entry_managed_reserve');
    expect(draft.edits['Default']!['entry']['id'], 'reserve');
    expect(draft.edits['Default']!['access'], {'protocol': 'auto'});
    expect(draft.edits['Default']!['exit']['id'], 'home');
    final sidebar = find.byKey(const Key('route_scene_scroll'));
    double editorHeight() =>
        tester.getTopLeft(save).dy - tester.getTopLeft(sidebar).dy;
    final start = editorHeight();
    for (final group in [
      'ai_overseas',
      'google_services',
      'work_dev',
      'social_media',
    ]) {
      final tile = find.byKey(Key('group_$group'));
      await tester.ensureVisible(tile);
      await tester.pumpAndSettle();
      await tester.tap(tile);
      await tester.pumpAndSettle();
    }
    await tester.ensureVisible(find.byKey(const Key('scene_Media')));
    await tester.pumpAndSettle();
    expect(editorHeight(), closeTo(start, 1));
    expect(tester.getBottomLeft(save).dy, lessThanOrEqualTo(680));
    expect(
      tester.getTopLeft(find.byKey(const Key('pick_entry_managed_reserve'))).dy,
      greaterThan(tester.getBottomLeft(find.text('Horizon').first).dy),
    );
    await capture(tester, 'horizon-scenes');
  });

  testWidgets(
    'older device compares measured paths and host quotas without edits',
    (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(390, 844);
      addTearDown(tester.view.reset);
      final draft = RouteDraft()..expanded = 'exit';
      final bytes = Uint8List.fromList(
        utf8.encode('''
proxies: [{name: Tokyo}, {name: Home}]
x-horizon-routes:
  - {name: Tokyo, entry: entry}
  - {name: Home, entry: entry, exit: home}
  - {name: Missing, entry: entry, exit: ph}
'''),
      );
      final paths = readRoutePaths((bytes, sha256.convert(bytes).toString()));
      expect(paths.keys, ['Tokyo', 'Home']);
      expect(readRoutePaths((bytes, 'stale')), isEmpty);
      await tester.pumpWidget(
        TestApp(
          locale: const Locale('zh', 'CN'),
          theme: ThemeData(
            fontFamily: fontPath.isEmpty ? null : 'Preview',
            colorScheme: seededColorScheme(
              seedColor: const Color(0xff007aff),
              brightness: Brightness.light,
            ),
          ),
          overrides: [
            routePathsProvider.overrideWith((_) async => paths),
            groupsProvider.overrideWithValue(const [
              Group(
                name: 'PROXY',
                type: GroupType.Selector,
                all: [Proxy(name: 'Home', type: 'ss')],
              ),
            ]),
            delayProvider(proxyName: 'Home').overrideWithValue(212),
            delayTestPhaseProvider(proxyName: 'Home').overrideWithValue(null),
            realSelectedProxyStateProvider(
              'PROXY',
            ).overrideWithValue(const SelectedProxyState(proxyName: 'Tokyo')),
          ],
          child: RepaintBoundary(
            key: boundary,
            child: Scaffold(
              title: 'Horizon',
              body: ListView(
                padding: const EdgeInsets.fromLTRB(16, 80, 16, 16),
                children: [
                  MyPlanRoutingTreeSection(
                    tree: MyPlanRoutingTree(
                      nodeOptions: tree.nodeOptions,
                      preferences: RoutePreferences({
                        ...tree.preferences!.json,
                        'resolved': {'Default': fields},
                      }),
                    ),
                    draft: draft,
                    isAdvancedMode: true,
                    nodes: const [
                      MyPlanNodeSummary(
                        nodeId: 'entry',
                        name: '东京',
                        role: 'edge',
                        healthSummary: 'good',
                      ),
                      MyPlanNodeSummary(
                        nodeId: 'home',
                        name: '家宽',
                        role: 'egress',
                        healthSummary: 'good',
                        billingMultiplierMillis: 2000,
                        bandwidthUsedBytes: 340,
                        bandwidthQuotaBytes: 1000,
                        periodBillableBytes: 80,
                        periodRawBytes: 40,
                      ),
                      MyPlanNodeSummary(
                        nodeId: 'sg',
                        name: '新加坡',
                        role: 'egress',
                        healthSummary: 'good',
                        bandwidthUsedBytes: 50,
                        bandwidthQuotaBytes: 0,
                        periodBillableBytes: 120,
                        periodRawBytes: 120,
                      ),
                      MyPlanNodeSummary(
                        nodeId: 'ph',
                        name: '菲律宾',
                        role: 'egress',
                        healthSummary: 'unavailable',
                        periodBillableBytes: 0,
                        periodRawBytes: 0,
                      ),
                    ],
                    onOpenWeb: () {},
                    onSaveTree: (_) async => fail('read only'),
                  ),
                ],
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('东京'), findsOneWidget);
      await press(tester, 'part_exit');
      expect(find.text('自动入口'), findsOneWidget);
      expect(find.text('212 ms'), findsOneWidget);
      expect(find.text('复测'), findsOneWidget);
      expect(find.text('2×'), findsOneWidget);
      expect(find.text('本期已用 340B'), findsOneWidget);
      expect(find.text('连接节点剩余 660B'), findsOneWidget);
      expect(find.text('连接节点剩余 不限量'), findsOneWidget);
      expect(find.text('计费用量'), findsNothing);
      await capture(tester, 'comparison-map-390');
      await tester.tap(find.text('列表'));
      await tester.pumpAndSettle();
      expect(find.text('连接节点剩余 660B'), findsOneWidget);
      await tester.tap(find.byKey(const Key('pick_exit_managed_home')));
      await tester.pumpAndSettle();
      expect(draft.edits, isEmpty);
      expect(find.byKey(const Key('routing_save')), findsNothing);
      await capture(tester, 'comparison-list-390');
    },
  );

  testWidgets('managed ad choices share a draft and honor the policy lock', (
    tester,
  ) async {
    final draft = RouteDraft()..scene = 'AdBlock';
    MyPlanRoutingTree? saved;
    Future<void> render({bool editable = true, int? version = 7}) async {
      await tester.pumpWidget(
        TestApp(
          wrapInProviderScope: true,
          locale: const Locale('zh', 'CN'),
          theme: ThemeData(
            fontFamily: fontPath.isEmpty ? null : 'Preview',
            colorScheme: seededColorScheme(
              seedColor: const Color(0xff007aff),
              brightness: Brightness.light,
            ),
          ),
          child: RepaintBoundary(
            key: boundary,
            child: Scaffold(
              title: 'Horizon',
              body: ListView(
                padding: const EdgeInsets.fromLTRB(16, 80, 16, 16),
                children: [
                  MyPlanRoutingTreeSection(
                    tree: MyPlanRoutingTree(
                      devicePlanVersion: version,
                      nodeOptions: tree.nodeOptions,
                      preferences: editable
                          ? tree.preferences
                          : RoutePreferences({
                              ...tree.preferences!.json,
                              'candidates': {
                                'AdBlock': {'editable': false, 'actions': []},
                              },
                            }),
                    ),
                    draft: draft,
                    nodes: const [],
                    isAdvancedMode: true,
                    onOpenWeb: () {},
                    onSaveTree: (next) async {
                      saved = next;
                      return true;
                    },
                  ),
                ],
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
    }

    await render();
    expect(find.byKey(const Key('part_entry')), findsNothing);
    expect(find.byKey(const Key('route_destinations')), findsOneWidget);
    await capture(tester, 'managed-ads-map');
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(390, 844);
    addTearDown(tester.view.reset);
    await tester.pumpAndSettle();
    await capture(tester, 'managed-ads-phone');
    await tester.tap(find.byKey(const Key('direct')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('列表'));
    await tester.pumpAndSettle();
    expect(draft.edits['AdBlock'], {'action': 'direct'});
    await capture(tester, 'managed-ads');
    await tester.tap(find.byKey(const Key('routing_save')));
    await tester.pumpAndSettle();
    expect(saved?.preferencePatch?['changes'], [
      {
        'scene': 'AdBlock',
        'set': {'action': 'direct'},
      },
    ]);
    await tester.tap(find.byKey(const Key('reject')));
    await tester.pumpAndSettle();
    expect(draft.edits['AdBlock'], {'action': 'reject'});
    draft.clear();
    draft.scene = 'Media';
    tester.view.physicalSize = const Size(1000, 760);
    await render();
    await tester.tap(find.text('导图'));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('route_proxy')), findsOneWidget);
    await capture(tester, 'managed-media-map');
    await tester.tap(find.byKey(const Key('reject')));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('part_entry')), findsNothing);
    await tester.tap(find.byKey(const Key('route_proxy')));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('part_entry')), findsOneWidget);
    draft.clear();
    draft.scene = 'AdBlock';
    await render(editable: false);
    expect(find.byKey(const Key('direct')), findsNothing);
    await render(version: null);
    expect(find.byKey(const Key('reject')), findsNothing);
  });

  testWidgets(
    'managed device saves its current profile and fences a version change',
    (tester) async {
      final draft = RouteDraft()..expanded = 'exit';
      MyPlanRoutingTree? saved;
      Future<void> render(int version) async {
        await tester.pumpWidget(
          TestApp(
            wrapInProviderScope: true,
            locale: const Locale('zh', 'CN'),
            child: Scaffold(
              title: 'Horizon',
              body: ListView(
                children: [
                  MyPlanRoutingTreeSection(
                    tree: MyPlanRoutingTree(
                      devicePlanVersion: version,
                      preferences: tree.preferences,
                      nodeOptions: tree.nodeOptions,
                    ),
                    draft: draft,
                    nodes: const [],
                    isAdvancedMode: true,
                    onOpenWeb: () {},
                    onSaveTree: (next) async {
                      saved = next;
                      return true;
                    },
                  ),
                ],
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
      }

      Future<void> tap(String key) async {
        final item = find.byKey(Key(key));
        await tester.ensureVisible(item);
        await tester.pumpAndSettle();
        await tester.tap(item);
        await tester.pumpAndSettle();
      }

      await render(7);
      await tap('part_exit');
      await tap('pick_exit_managed_home');
      await tap('routing_save');
      expect(saved?.devicePlanVersion, 7);
      expect(saved?.preferencePatch?['changes'].toString(), contains('home'));
      expect(draft.edits, isEmpty);
      await tap('part_entry');
      await tap('pick_entry_auto_');
      expect(draft.edits, isNotEmpty);
      await render(8);
      expect(find.byKey(const Key('routing_save')), findsNothing);
      await tap('routing_undo');
      expect(draft.edits, isEmpty);
    },
  );

  testWidgets('only the edited exit survives map, list and width changes', (
    tester,
  ) async {
    final draft = RouteDraft();
    draft.scene = 'Media';
    MyPlanRoutingTree? saved;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    for (final (width, basic) in [
      (320, true),
      (390, false),
      (320, false),
      (820, false),
      (871, false),
      (872, false),
      (1360, false),
      (1600, false),
    ]) {
      tester.view.physicalSize = Size(width.toDouble(), 900);
      await tester.pumpWidget(
        TestApp(
          wrapInProviderScope: true,
          locale: const Locale('zh', 'CN'),
          theme: ThemeData(
            fontFamily: fontPath.isEmpty ? null : 'Preview',
            brightness: width == 820 ? Brightness.dark : Brightness.light,
          ),
          child: RepaintBoundary(
            key: boundary,
            child: Scaffold(
              title: 'Horizon',
              body: ListView(
                padding: const EdgeInsets.fromLTRB(16, 80, 16, 16),
                children: [
                  Center(
                    child: ConstrainedBox(
                      constraints: const BoxConstraints(maxWidth: 1120),
                      child: MyPlanRoutingTreeSection(
                        tree: width == 320 && !basic
                            ? tree.copyWith(
                                nodeOptions: [
                                  for (final node in tree.nodeOptions)
                                    node.nodeId == 'home'
                                        ? node.copyWith(
                                            name: '住宅网络 Home Network 02',
                                          )
                                        : node,
                                ],
                              )
                            : tree,
                        draft: draft,
                        nodes: const [],
                        isAdvancedMode: !basic,
                        onSaveTree: (next) async {
                          saved = next;
                          return true;
                        },
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      if (basic) {
        expect(find.byKey(const Key('part_entry')), findsNothing);
        expect(find.byKey(const Key('pick_exit_managed_home')), findsNothing);
        expect(find.byKey(const Key('routing_inherited')), findsOneWidget);
        expect(find.byKey(const Key('route_details')), findsNothing);
        expect(draft.edits, isEmpty);
        await capture(tester, 'compose-basic');
        continue;
      }
      if (width == 390) {
        await press(tester, 'part_exit');
        await press(tester, 'pick_exit_managed_home');
      }
      expect(find.text('应急'), findsNothing);
      expect(draft.edits.keys, ['Media']);
      if (!basic) {
        expect(
          find.byKey(const Key('route_search')),
          width >= 872 ? findsOneWidget : findsNothing,
        );
      }
      if (width != 871 && width != 872) {
        await capture(tester, basic ? 'compose-basic' : 'fl-$width');
      }
      if (width == 390) {
        await press(tester, 'route_backups');
        final fallback = find.byKey(const Key('fallback_managed_sg'));
        await tester.ensureVisible(fallback);
        await tester.pumpAndSettle();
        await tester.tap(fallback);
        await tester.pumpAndSettle();
        expect(draft.edits['Media']!['exit']['fallbacks'], [
          {'kind': 'managed', 'id': 'sg'},
        ]);
        await tester.tap(fallback);
        await tester.pumpAndSettle();
        await press(tester, 'route_backups');
        await press(tester, 'part_entry');
        expect(find.byKey(const Key('pick_exit_managed_home')), findsNothing);
        expect(
          find.byKey(const Key('pick_entry_managed_entry')),
          findsOneWidget,
        );
        await press(tester, 'route_compare_access');
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('pick_access_auto_')), findsOneWidget);
        await press(tester, 'route_choose_scene');
        await tester.enterText(find.byType(EditableText), 'media');
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('scene_Default')), findsNothing);
        await tester.tap(find.byKey(const Key('scene_Media')));
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('route_search')), findsNothing);
        await tester.ensureVisible(find.text('列表'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('列表'));
        await tester.pumpAndSettle();
        await capture(tester, 'fl-list-390');
        await press(tester, 'part_exit');
        await tester.tap(find.text('新加坡').last);
        await tester.pumpAndSettle();
        expect(draft.edits['Media']!['exit']['id'], 'sg');
        await tester.tap(find.text('导图'));
        await tester.pumpAndSettle();
        await press(tester, 'part_exit');
        await press(tester, 'pick_exit_managed_home');
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('pick_exit_managed_home')), findsOneWidget);
      }
    }
    await tester.ensureVisible(find.text('列表'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('列表'));
    await tester.pumpAndSettle();
    await capture(tester, 'fl-list');
    final save = find.byKey(const Key('routing_save'));
    await tester.ensureVisible(save);
    await tester.pumpAndSettle();
    await tester.tap(save);
    await tester.pumpAndSettle();
    expect(saved!.preferencePatch, {
      'base_revision': 12,
      'template_revision': 5,
      'policy_revision': 9,
      'changes': [
        {
          'scene': 'Media',
          'set': {
            'exit': {'kind': 'managed', 'id': 'home', 'fallbacks': []},
          },
        },
      ],
    });
  });
}
