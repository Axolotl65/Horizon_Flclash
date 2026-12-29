import 'dart:io';
import 'dart:ui' as ui;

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
  label: 'Horizon',
  url: 'https://panel.example.test/api/v1/connect/profiles/test/mihomo',
  type: ProfileType.url,
  autoUpdateDuration: Duration.zero,
);
final other = profile.copyWith(
  id: 2,
  url: 'https://other.example.test/b',
  label: 'Local',
);
final session = MyPlanSession(
  grant: ConnectAccess(
    ConnectClient(),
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
      await capture(tester, 'guide-390');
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
      final store = MyPlanProfileIntegrityStore();
      MyPlanProfileBaseline baseline(String mode) => MyPlanProfileBaseline(
        devicePlan: (name: '工作', mode: mode, source: 'device'),
        profileId: profile.id,
        url: profile.url,
        label: profile.label,
        accountKey: myPlanAccountKey(session),
        yamlSha256: '',
        metaDigest: computeProfileMetaDigest(profile),
        syncedAtIso: '',
      );
      await store.save(baseline('basic'));
      final dashboard = MyPlanDashboard(
        usage: MyPlanUsage(
          periodUsedBillableBytes: 1 << 30,
          periodQuotaBillableBytes: 10 << 30,
          periodStart: DateTime.utc(2026),
          periodEnd: DateTime.utc(2027),
          resetMode: 'manual',
          resetDay: null,
        ),
        mihomoSubscriptionUrl: Uri.parse(profile.url),
      );
      final container = ProviderContainer(
        overrides: [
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
          profilesProvider.overrideWith(() => TestProfiles([other, profile])),
          currentProfileIdProvider.overrideWithBuild((_, _) => profile.id),
          myPlanProfileIntegrityStoreProvider.overrideWithValue(store),
          myPlanProfileBytesReaderProvider.overrideWithValue((_) async => null),
          myPlanDashboardProvider(session).overrideWith((_) async => dashboard),
          myPlanRoutingTreeProvider(
            session,
          ).overrideWithBuild((_, _) async => tree),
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
      for (final width in [320, 820, 900, 1200, 1600, 390]) {
        tester.view.physicalSize = Size(
          width.toDouble(),
          width == 320
              ? 720
              : width == 1600
              ? 1000
              : width == 820
              ? 1180
              : 844,
        );
        await render(const ConnectHome(), dark: width == 320 || width == 1200);
        expect(find.byType(ManagedSubscriptionCard), findsOneWidget);
        expect(find.byType(CurrentOutboundCard), findsOneWidget);
        expect(find.byType(ProfilesCard), findsOneWidget);
        expect(find.byType(ProxyGroupsCard), findsNothing);
        expect(find.byType(ProxyGroupsSummaryCard), findsNothing);
        expect(find.byType(OutboundModeBar), findsNothing);
        expect(find.byType(OutboundModeCard), findsNothing);
        expect(find.textContaining('42 ms'), findsOneWidget);
        expect(tester.takeException(), isNull);
        await capture(tester, 'home-$width');
      }
      final subscription = find.byType(ManagedSubscriptionCard);

      await tester.tap(subscription);
      expect(container.read(shownPageLabelProvider), PageLabel.myPlan);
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
      container.read(myPlanSessionProvider.notifier).signOut();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));
      expect(find.text('重新连接订阅服务'), findsOneWidget);
      expect(find.text('我的订阅'), findsNothing);
      expect(find.textContaining('42 ms'), findsNothing);
      await capture(tester, 'restricted-390');
      await render(const ProfilesView(picker: true));
      expect(find.text('其他配置'), findsOneWidget);
      expect(container.read(profilesProvider), [other, profile]);
      await capture(tester, 'profiles-390');
      await render(const ProfilesView());
      await tester.tap(find.byTooltip('添加配置'));
      await tester.pumpAndSettle();
      expect(find.text('连接订阅服务'), findsOneWidget);
      expect(find.text('文件'), findsOneWidget);
      expect(find.text('链接'), findsOneWidget);
      await tester.tap(find.text('连接订阅服务'));
      await tester.pumpAndSettle();
      expect(find.text('订阅服务地址'), findsOneWidget);
      expect(container.read(profilesProvider), [other, profile]);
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
                  tree: tree,
                  nodes: const [],
                  draft: draft,
                  isAdvancedMode: false,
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
    await tester.tap(find.text('切换场景'));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('scene_DNS')));
    await tester.pumpAndSettle();
    expect(find.text('192.0.2.1'), findsOneWidget);
    Navigator.of(tester.element(find.text('192.0.2.1'))).pop();
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('scene_CN-Direct')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('选择来源和去向'));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('reject')), findsNothing);
    expect(find.byKey(const Key('inherit_default')), findsOneWidget);
    await tester.tap(find.byKey(const Key('inherit_default')));
    await tester.pumpAndSettle();
    expect(draft.edits['CN-Direct']?['source'], 'default');
    expect(find.byKey(const Key('overview_cf')), findsNothing);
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
        await tester.tap(find.text('切换场景'));
        await tester.pumpAndSettle();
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
        await tester.tap(find.byKey(const Key('pick_exit_managed_home')));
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
    final entry = find.byKey(const Key('pick_entry_managed_reserve'));
    await tester.tap(entry);
    await tester.pumpAndSettle();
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
      tester.getTopLeft(entry).dy,
      greaterThan(tester.getBottomLeft(find.text('Horizon').first).dy),
    );
    await capture(tester, 'horizon-scenes');
  });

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
        expect(find.text('东京'), findsNothing);
        await tester.tap(find.byKey(const Key('route_details')));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const Key('pick_exit_managed_home')));
        await tester.pumpAndSettle();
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
        await tester.tap(find.byKey(const Key('route_backups')));
        await tester.pumpAndSettle();
        final fallback = find.byKey(const Key('fallback_managed_sg'));
        await tester.ensureVisible(fallback);
        await tester.tap(fallback);
        await tester.pumpAndSettle();
        expect(draft.edits['Media']!['exit']['fallbacks'], [
          {'kind': 'managed', 'id': 'sg'},
        ]);
        await tester.tap(fallback);
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const Key('route_backups')));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const Key('part_entry')));
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('pick_exit_managed_home')), findsNothing);
        expect(
          find.byKey(const Key('pick_entry_managed_entry')),
          findsOneWidget,
        );
        await tester.tap(find.byKey(const Key('part_access')));
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('pick_access_auto_')), findsOneWidget);
        await tester.tap(find.byKey(const Key('route_choose_scene')));
        await tester.pumpAndSettle();
        await tester.enterText(find.byType(EditableText), 'media');
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('scene_Default')), findsNothing);
        await tester.tap(find.byKey(const Key('scene_Media')));
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('route_search')), findsNothing);
        await tester.tap(find.text('列表'));
        await tester.pumpAndSettle();
        await capture(tester, 'fl-list-390');
        await tester.tap(find.byKey(const Key('part_exit')));
        await tester.pumpAndSettle();
        await tester.tap(find.text('新加坡').last);
        await tester.pumpAndSettle();
        expect(draft.edits['Media']!['exit']['id'], 'sg');
        await tester.tap(find.text('导图'));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const Key('pick_exit_managed_home')));
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('pick_exit_managed_home')), findsOneWidget);
      }
    }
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
