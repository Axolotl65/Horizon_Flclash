import 'dart:io';
import 'dart:ui' as ui;

import 'package:fl_clash/enum/enum.dart';
import 'package:fl_clash/models/models.dart';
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
import 'package:fl_clash/views/dashboard/widgets/outbound_mode.dart';
import 'package:fl_clash/views/dashboard/widgets/profiles.dart';
import 'package:fl_clash/views/dashboard/widgets/proxy_groups.dart';
import 'package:fl_clash/views/profiles/profiles.dart';
import 'package:flutter/services.dart' show FontLoader;
import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../helpers/test_app.dart';
import '../helpers/test_profiles.dart';

const profile = Profile(
  id: 1,
  label: 'Horizon',
  url: 'https://panel.example.test/sub/a',
  type: ProfileType.url,
  autoUpdateDuration: Duration.zero,
);
final other = profile.copyWith(
  id: 2,
  url: 'https://other.example.test/b',
  label: 'Local',
);
final session = MyPlanSession(
  server: Uri.parse('https://panel.example.test'),
  username: 'demo',
  userAccessToken: '',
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
    'template_revision': 5,
    'policy_revision': 9,
    'candidates': {
      for (final scene in ['Default', ...myPlanRoutingTreeSceneKeys])
        scene: {
          'editable': true,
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
    'source grouping and temporary modes preserve the ordinary profile',
    (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(390, 844);
      addTearDown(tester.view.reset);
      final store = MyPlanProfileIntegrityStore();
      final baseline = MyPlanProfileBaseline(
        profileId: profile.id,
        url: profile.url,
        label: profile.label,
        accountKey: myPlanAccountKey(session),
        yamlSha256: '',
        metaDigest: computeProfileMetaDigest(profile),
        syncedAtIso: '',
      );
      await store.save(baseline);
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
      container.read(myPlanSessionProvider.notifier).signIn(session);
      container
          .read(myPlanLocalWorkspaceModeProvider.notifier)
          .setMode('basic');
      container
          .read(patchClashConfigProvider.notifier)
          .update((s) => s.copyWith(mode: Mode.global));
      expect(container.read(effectiveOutboundModeProvider), Mode.rule);
      await container
          .read(setupActionProvider.notifier)
          .changeMode(Mode.direct);
      expect(container.read(effectiveOutboundModeProvider), Mode.rule);
      container
          .read(myPlanLocalWorkspaceModeProvider.notifier)
          .setMode('advanced');
      await container
          .read(setupActionProvider.notifier)
          .changeMode(Mode.direct);
      expect(container.read(effectiveOutboundModeProvider), Mode.direct);
      container.read(currentProfileIdProvider.notifier).value = other.id;
      expect(container.read(effectiveOutboundModeProvider), Mode.global);
      container.read(currentProfileIdProvider.notifier).value = profile.id;
      expect(container.read(effectiveOutboundModeProvider), Mode.rule);
      Future<void> render(Widget child) async {
        await tester.pumpWidget(
          UncontrolledProviderScope(
            container: container,
            child: TestApp(
              locale: const Locale('zh', 'CN'),
              theme: ThemeData(fontFamily: fontPath.isEmpty ? null : 'Preview'),
              child: RepaintBoundary(key: boundary, child: child),
            ),
          ),
        );
        await tester.pumpAndSettle();
      }

      await render(
        Scaffold(
          title: '仪表盘',
          body: ListView(
            padding: const EdgeInsets.fromLTRB(16, 88, 16, 16),
            children: const [
              OutboundModeCard(),
              SizedBox(height: 10),
              ProfilesCard(),
              SizedBox(height: 10),
              ProxyGroupsCard(),
            ],
          ),
        ),
      );
      expect(find.byType(ManagedDashboardCard), findsNWidgets(3));
      await capture(tester, 'home-390');
      await tester.tap(find.byKey(const Key('dashboard_scene_Media')));
      expect(container.read(routeShortcutProvider).$2, 'Media');
      await render(
        Scaffold(
          title: '仪表盘',
          body: ListView(
            padding: const EdgeInsets.fromLTRB(16, 88, 16, 16),
            children: const [
              SizedBox(height: 56, child: OutboundModeBar()),
              SizedBox(height: 12),
              SizedBox(height: 152, child: ProfilesCard()),
              SizedBox(height: 12),
              SizedBox(height: 194, child: ProxyGroupsCard()),
              SizedBox(height: 12),
              SizedBox(height: 112, child: ProxyGroupsSummaryCard()),
            ],
          ),
        ),
      );
      expect(find.byType(ManagedDashboardCard), findsNWidgets(4));
      await render(const ProfilesView(picker: true));
      expect(find.text('其他配置'), findsOneWidget);
      expect(container.read(profilesProvider), [other, profile]);
      await capture(tester, 'profiles-390');
    },
  );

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
