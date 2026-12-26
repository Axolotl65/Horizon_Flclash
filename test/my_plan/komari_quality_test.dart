import 'package:dio/dio.dart';
import 'package:fl_clash/my_plan/api.dart';
import 'package:fl_clash/my_plan/models.dart';
import 'package:fl_clash/my_plan/plan_sections.dart';
import 'package:fl_clash/my_plan/routing_outbound_sheets.dart';
import 'package:fl_clash/my_plan/routing_sheets.dart';
import 'package:fl_clash/my_plan/routing_strings.dart';
import 'package:fl_clash/my_plan/routing_tree_models.dart';
import 'package:fl_clash/my_plan/state.dart';
import 'package:fl_clash/ui/ui.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../helpers/test_app.dart';

class _FakeSmartRoutingRepo implements MyPlanRepository {
  final savedRoutings = <MyPlanSmartRouting>[];
  MyPlanSmartRouting remoteRouting = const MyPlanSmartRouting();

  @override
  Future<MyPlanSmartRouting> smartRouting(
    MyPlanSession session, {
    CancelToken? cancelToken,
  }) async => remoteRouting;

  @override
  Future<MyPlanSmartRouting> saveSmartRouting(
    MyPlanSession session,
    MyPlanSmartRouting routing, {
    CancelToken? cancelToken,
  }) async {
    savedRoutings.add(routing);
    return routing;
  }

  @override
  Future<MyPlanPrivacyAuditReport> latestPrivacyAudit(
    MyPlanSession session, {
    CancelToken? cancelToken,
  }) async => const MyPlanPrivacyAuditReport();

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  final session = MyPlanSession(
    server: Uri.parse('https://panel.example'),
    username: 'alice',
    userAccessToken: 'tok',
    plan: null,
  );

  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  group('MyPlanSmartRouting isp_preference', () {
    test('defaults, normalizes, round-trips, and preserves equality', () {
      const defaults = MyPlanSmartRouting();
      expect(defaults.ispPreference, 'auto');
      expect(defaults.toPutJson()['isp_preference'], 'auto');

      expect(MyPlanSmartRouting.normalizeIspPreference('ct'), 'ct');
      expect(MyPlanSmartRouting.normalizeIspPreference('  CU '), 'cu');
      expect(MyPlanSmartRouting.normalizeIspPreference('Cm'), 'cm');
      expect(MyPlanSmartRouting.normalizeIspPreference('unknown'), 'auto');
      expect(MyPlanSmartRouting.normalizeIspPreference(null), 'auto');
      expect(MyPlanSmartRouting.normalizeIspPreference(123), 'auto');

      final parsed = MyPlanSmartRouting.fromJson({
        'isp_preference': 'CT',
      });
      expect(parsed.ispPreference, 'ct');

      final fallback = MyPlanSmartRouting.fromJson({
        'isp_preference': 'invalid',
      });
      expect(fallback.ispPreference, 'auto');
      expect(fallback, equals(defaults));
      expect(fallback.hashCode, defaults.hashCode);

      final updated = defaults.copyWith(ispPreference: 'cu');
      expect(updated.ispPreference, 'cu');
      expect(updated, isNot(equals(defaults)));
      expect(updated.toPutJson()['isp_preference'], 'cu');
      expect(
        MyPlanSmartRouting.fromJson(updated.toJson()).ispPreference,
        'cu',
      );
      expect(defaults.copyWith(ispPreference: 'bogus').ispPreference, 'auto');
    });

    test('Chinese display mapping matches contract', () {
      expect(formatMyPlanIspPreferenceLabel('auto'), '自动（三网综合）');
      expect(formatMyPlanIspPreferenceLabel('ct'), '中国电信');
      expect(formatMyPlanIspPreferenceLabel('cu'), '中国联通');
      expect(formatMyPlanIspPreferenceLabel('cm'), '中国移动');
      expect(formatMyPlanIspPreferenceLabel('unknown'), '自动（三网综合）');
    });
  });

  group('MyPlanRoutingTreeNodeOption Komari quality & auto_decision', () {
    test('parses full payload and omits node_options from PUT', () {
      final tree = MyPlanRoutingTree.fromJson({
        'node_options': [
          {
            'node_id': 'edge_a',
            'name': 'Edge A',
            'role': 'edge',
            'route_class': 'cn2_gia',
            'komari_quality': {
              'window_minutes': 15,
              'sampled_at': '2026-12-26T10:00:00Z',
              'isp': 'ct',
              'ipv4': {
                'avg_rtt_ms': 148.4,
                'loss_pct': 0,
                'samples': 12,
              },
              'ipv6': {
                'avg_rtt_ms': 205.2,
                'loss_pct': 1.5,
                'samples': 10,
              },
            },
            'auto_decision': {
              'selected_ip_family': 'ipv4',
              'selected_channel': 'direct_reality',
              'reason': 'low_rtt_cn2_gia',
              'fallback_chain': [
                {
                  'channel': 'cf',
                  'ip_family': 'ipv6',
                  'alpn': 'h3',
                },
              ],
            },
          },
        ],
      });

      final opt = tree.nodeOptions.single;
      expect(opt.routeClass, 'cn2_gia');
      expect(opt.komariQuality, isNotNull);
      expect(opt.komariQuality!.windowMinutes, 15);
      expect(opt.komariQuality!.sampledAt, '2026-12-26T10:00:00Z');
      expect(opt.komariQuality!.isp, 'ct');
      expect(opt.komariQuality!.ipv4!.avgRttMs, 148.4);
      expect(opt.komariQuality!.ipv4!.lossPct, 0);
      expect(opt.komariQuality!.ipv4!.samples, 12);
      expect(opt.komariQuality!.ipv6!.avgRttMs, 205.2);
      expect(opt.komariQuality!.ipv6!.lossPct, 1.5);
      expect(opt.komariQuality!.ipv6!.samples, 10);

      expect(opt.autoDecision, isNotNull);
      expect(opt.autoDecision!.selectedIpFamily, 'ipv4');
      expect(opt.autoDecision!.selectedChannel, 'direct_reality');
      expect(opt.autoDecision!.reason, 'low_rtt_cn2_gia');
      expect(opt.autoDecision!.fallbackChain, hasLength(1));
      expect(opt.autoDecision!.fallbackChain.single.channel, 'cf');
      expect(opt.autoDecision!.fallbackChain.single.ipFamily, 'ipv6');
      expect(opt.autoDecision!.fallbackChain.single.alpn, 'h3');

      final roundTripped = MyPlanRoutingTreeNodeOption.fromJson(opt.toJson());
      expect(roundTripped, equals(opt));
      expect(roundTripped.hashCode, opt.hashCode);

      final cleared = opt.copyWith(
        clearKomariQuality: true,
        clearAutoDecision: true,
        routeClass: 'other',
      );
      expect(cleared.routeClass, 'standard');
      expect(cleared.komariQuality, isNull);
      expect(cleared.autoDecision, isNull);

      expect(tree.toPutJson().containsKey('node_options'), isFalse);
    });

    test('backward compatible when new fields are absent or malformed', () {
      final legacy = MyPlanRoutingTreeNodeOption.fromJson({
        'node_id': 'edge_legacy',
        'name': 'Legacy Edge',
        'role': 'edge',
      });
      expect(legacy.routeClass, 'standard');
      expect(legacy.komariQuality, isNull);
      expect(legacy.autoDecision, isNull);
      expect(legacy.toJson().containsKey('route_class'), isFalse);
      expect(legacy.toJson().containsKey('komari_quality'), isFalse);
      expect(legacy.toJson().containsKey('auto_decision'), isFalse);

      final malformed = MyPlanRoutingTreeNodeOption.fromJson({
        'node_id': 'edge_bad',
        'route_class': 'premium',
        'komari_quality': 'not_a_map',
        'auto_decision': 42,
      });
      expect(malformed.routeClass, 'standard');
      expect(malformed.komariQuality, isNull);
      expect(malformed.autoDecision, isNull);
    });

    test('formatMyPlanNodeQualityLine formats concise summaries or null', () {
      const noData = MyPlanRoutingTreeNodeOption(
        nodeId: 'n0',
        name: 'No Data',
        routeClass: 'cn2_gia',
      );
      expect(formatMyPlanNodeQualityLine(noData), isNull);

      const cn2Telecom = MyPlanRoutingTreeNodeOption(
        nodeId: 'n1',
        name: 'Edge 1',
        routeClass: 'cn2_gia',
        komariQuality: MyPlanKomariNodeQuality(
          windowMinutes: 15,
          isp: 'ct',
          ipv4: MyPlanKomariStackQuality(avgRttMs: 148, lossPct: 0, samples: 8),
        ),
      );
      expect(
        formatMyPlanNodeQualityLine(cn2Telecom),
        'CN2 GIA / 电信 148ms / 0%',
      );

      const v6Recommended = MyPlanRoutingTreeNodeOption(
        nodeId: 'n2',
        name: 'Edge 2',
        komariQuality: MyPlanKomariNodeQuality(
          windowMinutes: 15,
          isp: 'auto',
          ipv6: MyPlanKomariStackQuality(avgRttMs: 205, lossPct: 1, samples: 6),
        ),
        autoDecision: MyPlanAutoDecision(
          selectedIpFamily: 'ipv6',
          selectedChannel: 'direct_reality',
        ),
      );
      expect(
        formatMyPlanNodeQualityLine(v6Recommended),
        'v6 205ms / 1% / 推荐直连',
      );

      const emptyNested = MyPlanRoutingTreeNodeOption(
        nodeId: 'n3',
        name: 'Edge 3',
        komariQuality: MyPlanKomariNodeQuality(),
        autoDecision: MyPlanAutoDecision(),
      );
      expect(formatMyPlanNodeQualityLine(emptyNested), isNull);
    });
  });

  group('ISP preference & quality subtitle widgets', () {
    testWidgets('short ISP option labels fit 16 display-unit budget', (
      tester,
    ) async {
      int displayUnits(String text) {
        var units = 0;
        for (final rune in text.runes) {
          units += rune > 0x7F ? 2 : 1;
        }
        return units;
      }

      for (final locale in [const Locale('zh'), const Locale('en')]) {
        late MyPlanRoutingStrings strings;
        await tester.pumpWidget(
          TestApp(
            wrapInProviderScope: true,
            locale: locale,
            child: Builder(
              builder: (context) {
                strings = myPlanRoutingStrings(context);
                return const SizedBox.shrink();
              },
            ),
          ),
        );
        await tester.pumpAndSettle();

        for (final isp in myPlanIspPreferences) {
          expect(displayUnits(strings.ispPreferenceLabel(isp)), lessThanOrEqualTo(16));
        }
      }
    });

    testWidgets(
      'MyPlanAdvancedPrivacySection saves selected isp_preference',
      (tester) async {
        final fakeRepo = _FakeSmartRoutingRepo();
        var current = const MyPlanSmartRouting(
          privacyCheckIntervalHours: 0,
        );

        await tester.pumpWidget(
          ProviderScope(
            overrides: [
              myPlanRepositoryProvider.overrideWithValue(fakeRepo),
              myPlanPrivacyProbeAutoStartProvider.overrideWithValue(false),
            ],
            child: TestApp(
              locale: const Locale('zh'),
              child: Scaffold(
                title: 'Test',
                body: StatefulBuilder(
                  builder: (context, setState) => ListView(
                    children: [
                      MyPlanAdvancedPrivacySection(
                        session: session,
                        routing: current,
                        onSaveRouting: (next) async {
                          await fakeRepo.saveSmartRouting(session, next);
                          setState(() => current = next);
                          return true;
                        },
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        final selector = find.byKey(const ValueKey('my_plan_adv_isp_preference'));
        await tester.ensureVisible(selector);
        await tester.pumpAndSettle();
        await tester.tap(selector);
        await tester.pumpAndSettle();

        await tester.tap(find.text('电信').last);
        await tester.pumpAndSettle();

        expect(fakeRepo.savedRoutings, hasLength(1));
        expect(fakeRepo.savedRoutings.single.ispPreference, 'ct');
      },
    );

    testWidgets(
      'MyPlanGlobalSmartRoutingSheet preserves and updates isp_preference',
      (tester) async {
        final fakeRepo = _FakeSmartRoutingRepo();
        await tester.pumpWidget(
          ProviderScope(
            overrides: [myPlanRepositoryProvider.overrideWithValue(fakeRepo)],
            child: TestApp(
              locale: const Locale('zh'),
              child: MyPlanGlobalSmartRoutingSheet(
                session: session,
                initialRouting: const MyPlanSmartRouting(ispPreference: 'cm'),
                nodes: const [],
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        final scrollable = find.byType(Scrollable).first;
        final selector = find.byKey(
          const ValueKey('my_plan_global_isp_preference'),
        );
        await tester.scrollUntilVisible(selector, 120, scrollable: scrollable);
        await tester.pumpAndSettle();
        expect(find.text('移动'), findsOneWidget);

        await tester.tap(selector);
        await tester.pumpAndSettle();
        await tester.tap(find.text('联通').last);
        await tester.pumpAndSettle();

        await tester.tap(find.byTooltip('保存'));
        await tester.pumpAndSettle();

        expect(fakeRepo.savedRoutings, hasLength(1));
        expect(fakeRepo.savedRoutings.single.ispPreference, 'cu');
      },
    );

    testWidgets(
      'MyPlanOutboundProfileSheet shows quality line only when data exists',
      (tester) async {
        const tree = MyPlanRoutingTree(
          nodeOptions: [
            MyPlanRoutingTreeNodeOption(
              nodeId: 'edge_q',
              name: 'Edge With Quality',
              routeClass: 'cn2_gia',
              komariQuality: MyPlanKomariNodeQuality(
                windowMinutes: 15,
                isp: 'ct',
                ipv4: MyPlanKomariStackQuality(
                  avgRttMs: 148,
                  lossPct: 0,
                  samples: 10,
                ),
              ),
            ),
            MyPlanRoutingTreeNodeOption(
              nodeId: 'edge_plain',
              name: 'Edge Plain',
            ),
          ],
        );

        await tester.pumpWidget(
          const TestApp(
            wrapInProviderScope: true,
            locale: Locale('zh'),
            child: MyPlanOutboundProfileSheet(
              tree: tree,
              nodes: [
                MyPlanNodeSummary(
                  nodeId: 'edge_q',
                  name: 'Edge With Quality',
                  role: 'edge',
                  healthSummary: '',
                ),
                MyPlanNodeSummary(
                  nodeId: 'edge_plain',
                  name: 'Edge Plain',
                  role: 'edge',
                  healthSummary: '',
                ),
              ],
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.text('CN2 GIA / 电信 148ms / 0%'), findsOneWidget);
        expect(find.text('Edge Plain'), findsOneWidget);
      },
    );
  });
}
