import 'package:fl_clash/my_plan/dashboard_nodes.dart';
import 'package:fl_clash/my_plan/models.dart';
import 'package:fl_clash/views/dashboard/style.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

import '../helpers/test_app.dart';

void main() {
  const online = MyPlanNodeSummary(
    nodeId: 'one',
    name: '入口一',
    role: 'edge',
    healthSummary: 'good',
    bandwidthQuotaBytes: 0,
    periodBillableBytes: 1048576,
  );
  const offline = MyPlanNodeSummary(
    nodeId: 'two',
    name: '出口二',
    role: 'egress',
    healthSummary: 'unavailable',
  );
  const direct = (entry: 'one', exit: null);
  const relay = (entry: 'one', exit: 'two');
  final dashboard = MyPlanDashboard(
    mihomoSubscriptionUrl: null,
    nodes: const [online, offline],
    usage: MyPlanUsage(
      periodUsedBillableBytes: 0,
      periodQuotaBillableBytes: null,
      periodStart: DateTime(2026, 1),
      periodEnd: DateTime(2026, 2),
      resetMode: 'monthly',
      resetDay: 1,
    ),
  );

  test('only active paths are affected, default takes priority', () {
    expect(affectedRoutes(dashboard.nodes, {'Default': direct}, {}), isEmpty);
    final paths = {'YouTube': relay, 'Default': direct};
    expect(affectedRoutes(dashboard.nodes, paths, {}).single.scene, 'YouTube');
    expect(
      affectedRoutes(dashboard.nodes, paths, {
        'Default',
      }).map((impact) => impact.scene),
      ['Default', 'YouTube'],
    );
  });

  testWidgets(
    'basic highlights the affected scene without inventing a backup',
    (tester) async {
      await tester.pumpWidget(
        TestApp(
          locale: const Locale('zh', 'CN'),
          child: Center(
            child: SizedBox(
              width: 300,
              child: DashboardNodes(
                dashboard: dashboard,
                advanced: false,
                timeouts: const {},
                missing: '',
                refresh: null,
                defaultPath: direct,
                impact: affectedRoutes(dashboard.nodes, {
                  'YouTube': relay,
                }, {}).single,
                switchRoute: null,
              ),
            ),
          ),
        ),
      );
      expect(find.text('YouTube 线路异常'), findsOneWidget);
      expect(find.textContaining('默认线路正常'), findsOneWidget);
      expect(find.text('切换线路'), findsNothing);
      var switched = false;
      await tester.pumpWidget(
        TestApp(
          locale: const Locale('zh', 'CN'),
          child: Center(
            child: SizedBox(
              width: 310,
              child: DashboardNodes(
                dashboard: dashboard,
                advanced: false,
                timeouts: const {},
                missing: '',
                refresh: null,
                defaultPath: direct,
                impact: (scene: 'Default', node: null),
                switchRoute: (
                  scene: 'YouTube',
                  apply: () {
                    switched = true;
                  },
                ),
              ),
            ),
          ),
        ),
      );
      expect(find.text('默认线路异常'), findsOneWidget);
      await tester.tap(find.text('切换 YouTube'));
      expect(switched, isTrue);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'node quota distinguishes unlimited and unknown from personal billing',
    (tester) async {
      await tester.pumpWidget(
        TestApp(
          locale: const Locale('zh', 'CN'),
          child: Center(
            child: SizedBox(
              width: 310,
              child: DashboardNodes(
                dashboard: dashboard,
                advanced: true,
                timeouts: const {},
                missing: '',
                refresh: null,
                defaultPath: direct,
                impact: null,
                switchRoute: null,
              ),
            ),
          ),
        ),
      );
      expect(find.textContaining('/ 未知'), findsOneWidget);
      expect(find.textContaining('/ 不限量'), findsOneWidget);
      await tester.tap(find.text('我的扣量'));
      await tester.pumpAndSettle();
      expect(
        find.text(dashboardTraffic(online.periodBillableBytes!)),
        findsOneWidget,
      );
      expect(find.textContaining('/ 不限量'), findsNothing);
      expect(tester.takeException(), isNull);
    },
  );
}
