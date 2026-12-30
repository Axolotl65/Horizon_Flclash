import 'dart:io';

import 'package:fl_clash/my_plan/routing_tree_models.dart';
import 'package:fl_clash/my_plan/routing_tree_view.dart';
import 'package:fl_clash/ui/ui.dart';
import 'package:flutter/services.dart' show FontLoader;
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../helpers/app_paths.dart';
import '../helpers/test_app.dart';
import 'route_preferences_test.dart' show boundary, capture, fontPath, tree;

void main() {
  setUpAll(() async {
    final temp = Directory.systemTemp.createTempSync('route-diagram-');
    addTearDown(() => temp.deleteSync(recursive: true));
    await useAppPaths(temp);
    if (fontPath.isNotEmpty) {
      final font = FontLoader('Preview')
        ..addFont(
          File(
            fontPath,
          ).readAsBytes().then((bytes) => bytes.buffer.asByteData()),
        );
      await font.load();
    }
  });

  testWidgets('map edits and protocol changes share one route with the list', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues({});
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final draft = RouteDraft()..scene = 'YouTube';
    final model = MyPlanRoutingTree.fromJson({
      'node_options': [
        {
          'node_id': 'entry',
          'name': '东京',
          'entry_plans': [
            {'id': 'direct', 'label': 'Mieru 预设', 'protocol': 'mieru'},
            {'id': 'other', 'label': '未授权', 'protocol': 'other'},
          ],
          'xhttp_capabilities': {
            'has_direct_tls': true,
            'has_cf': true,
            'has_reality': true,
            'same_address': true,
            'available_relay_uplinks': [
              {'node_id': 'unready', 'name': '未就绪', 'l4_ready': false},
            ],
          },
        },
        for (final node in tree.nodeOptions.skip(1)) node.toJson(),
      ],
      'preferences': {
        ...tree.preferences!.json,
        'resolved': {
          ...tree.preferences!.resolved,
          'YouTube': {
            ...tree.preferences!.resolved['YouTube']!,
            'access': {
              'protocol': 'auto',
              'xhttp_transport': {'preset': 'direct'},
            },
          },
        },
      },
    });
    Future<void> render(int width) async {
      tester.view.physicalSize = Size(width.toDouble(), 1120);
      await tester.pumpWidget(
        TestApp(
          wrapInProviderScope: true,
          locale: const Locale('zh', 'CN'),
          theme: ThemeData(
            fontFamily: fontPath.isEmpty ? null : 'Preview',
            brightness: width > 800 ? Brightness.dark : Brightness.light,
          ),
          child: RepaintBoundary(
            key: boundary,
            child: Scaffold(
              title: 'Horizon',
              body: ListView(
                padding: const EdgeInsets.fromLTRB(16, 76, 16, 16),
                children: [
                  MyPlanRoutingTreeSection(
                    tree: model,
                    nodes: const [],
                    draft: draft,
                    isAdvancedMode: true,
                    onSaveTree: (_) async => true,
                  ),
                ],
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
    }

    Future<void> tap(Finder finder) async {
      await tester.ensureVisible(finder);
      await tester.pumpAndSettle();
      await tester.tap(finder);
      await tester.pumpAndSettle();
    }

    Future<void> screenshot(String name) async {
      Scrollable.of(
        tester.element(find.byKey(const Key('part_entry'))),
      ).position.jumpTo(0);
      await tester.pumpAndSettle();
      await capture(tester, name);
    }

    Future<void> key(String id) => tap(find.byKey(Key(id)));
    Map access() => draft.edits['YouTube']!['access'];
    Map transport() => access()['xhttp_transport'];
    await render(390);
    expect(find.byKey(const Key('route_protocol_other')), findsNothing);
    await key('route_protocol_xhttp');
    expect(transport()['uplink']['kind'], 'direct_tls');
    expect(transport()['same_address'], true);
    await key('route_common_door');
    await tap(find.text('CF 优选').last);
    await key('route_common_alpn');
    await tap(find.text('仅 H3').last);
    expect(transport()['uplink']['alpn'], 'h3');
    await screenshot('flutter-map-independent');
    await key('route_separate');
    expect(transport().containsKey('same_address'), isFalse);
    await key('route_compare_access');
    await key('route_xhttp');
    await key('xhttp_transport_same_address');
    Navigator.of(
      tester.element(find.byKey(const Key('xhttp_transport_same_address'))),
    ).pop();
    await tester.pumpAndSettle();
    expect(transport().containsKey('same_address'), isFalse);
    await key('route_compare_access');
    await key('route_protocol_mieru');
    expect(access()['entry_plan_id'], 'direct');
    await key('route_protocol_xhttp');
    expect(transport()['uplink']['kind'], 'cf');
    expect(transport().containsKey('same_address'), isFalse);
    await tap(find.text('分别选路'));
    expect(transport()['split'], true);
    await key('route_up_door');
    expect(find.textContaining('未就绪'), findsNothing);
    await tap(find.text('直连 TLS').last);
    expect(transport()['uplink']['kind'], 'direct_tls');
    expect(transport()['downlink']['kind'], 'cf');
    await render(320);
    await screenshot('flutter-map-split-narrow');
    await render(1180);
    expect(find.byKey(const Key('pick_exit_managed_home')), findsNothing);
    await key('part_exit');
    await key('pick_exit_managed_home');
    await key('route_backups');
    await key('fallback_managed_sg');
    expect(find.byKey(const Key('route_backup_node')), findsOneWidget);
    await tap(find.text('列表'));
    await key('part_access');
    expect(find.byKey(const Key('route_xhttp')), findsOneWidget);
    await tap(find.text('导图'));
    expect(find.byKey(const Key('route_xhttp')), findsNothing);
    await screenshot('flutter-map-split');
    await key('route_compare_access');
    expect(find.byKey(const Key('route_xhttp')), findsOneWidget);
    await key('route_compare_access');
    await tap(find.text('同一路径'));
    expect(transport()['uplink']['alpn'], 'h3');
    expect(transport().containsKey('same_address'), isFalse);
    await key('part_entry');
    await key('pick_entry_auto_');
    expect(access(), {'protocol': 'auto'});
    expect(find.byKey(const Key('route_protocol_xhttp')), findsNothing);
    await key('pick_entry_managed_entry');
    await key('route_protocol_xhttp');
    expect(transport()['uplink']['kind'], 'cf');
    await key('routing_undo');
    expect(draft.edits, isEmpty);
    expect(find.byKey(const Key('route_separate')), findsNothing);
  });
}
