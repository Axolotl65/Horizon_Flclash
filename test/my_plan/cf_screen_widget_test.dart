import 'dart:io';
import 'dart:ui' as ui;

import 'package:fl_clash/my_plan/cf_auto_probe.dart';
import 'package:fl_clash/my_plan/cf_optimizer.dart';
import 'package:fl_clash/my_plan/cf_settings.dart';
import 'package:fl_clash/my_plan/cf_settings_page.dart';
import 'package:fl_clash/my_plan/cf_speedtest_page.dart';
import 'package:fl_clash/ui/ui.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart' show FontLoader;
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../helpers/test_app.dart';

const _output = String.fromEnvironment('CF_SCREENSHOTS');
const _font = String.fromEnvironment('CF_FONT');
final _boundary = GlobalKey();
const CfPlan _plan = (
  name: '东京 · 接入',
  plan: 'edge/main',
  revision: 1,
  split: false,
  server: 'edge.example.org',
  downloadServer: null,
  upload: (sni: 'edge.example.org', host: 'edge.example.org', port: 443),
  download: (sni: 'edge.example.org', host: 'edge.example.org', port: 443),
);

Future<void> _show(
  WidgetTester tester,
  Widget child, {
  double width = 390,
  bool dark = false,
}) async {
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = Size(width, 844);
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    TestApp(
      wrapInProviderScope: true,
      locale: const Locale('zh', 'CN'),
      theme: ThemeData(
        fontFamily: _font.isEmpty ? null : 'Preview',
        brightness: dark ? Brightness.dark : Brightness.light,
      ),
      child: RepaintBoundary(key: _boundary, child: child),
    ),
  );
  await tester.pumpAndSettle();
}

Future<void> _capture(WidgetTester tester, String name) async {
  if (_output.isEmpty) return;
  await tester.runAsync(() async {
    final boundary =
        _boundary.currentContext!.findRenderObject() as RenderRepaintBoundary;
    final image = await boundary.toImage();
    final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
    await File('$_output/$name.png').writeAsBytes(bytes!.buffer.asUint8List());
    image.dispose();
  });
}

void main() {
  setUpAll(() async {
    if (_font.isEmpty) return;
    final loader = FontLoader('Preview')
      ..addFont(
        File(_font).readAsBytes().then((data) => data.buffer.asByteData()),
      );
    await loader.load();
  });
  setUp(() => SharedPreferences.setMockInitialValues({}));
  test(
    'CIDR metadata round trips and a missing header clears previous ranges',
    () async {
      const original = MyPlanCfSubscriptionMetadata(mode: 'opt_in');
      final metadata = MyPlanCfSubscriptionMetadata(
        mode: original.mode,
        customCidrs: MyPlanCfSubscriptionMetadata.parseProxyHeader([
          '192.0.2.0/24, 2001:db8::/32',
          '192.0.2.0/24',
        ]),
      );
      final cache = MyPlanCfHeaderCache.instance;
      await cache.save(profileId: 9, metadata: metadata);
      cache.clearMemory();
      final loaded = await cache.load(9);
      expect(loaded, metadata);
      expect(loaded?.customCidrs, ['192.0.2.0/24', '2001:db8::/32']);
      expect(loaded, isNot(original));
      await cache.save(profileId: 9, metadata: original);
      cache.clearMemory();
      expect((await cache.load(9))?.customCidrs, isEmpty);
      await cache.remove(9);
    },
  );
  testWidgets(
    'clearing one pin keeps the other and host policy gates advanced selection',
    (tester) async {
      var settings = const CfOptimizerSettings(
        profiles: [
          CfProfile(pinnedIpv4: '192.0.2.4', pinnedIpv6: '2001:db8::4'),
        ],
        nodeOverrides: {
          'edge': CfNodeOverride(
            mode: CfNodeOverrideMode.fixed,
            fixedIpv4: '192.0.2.8',
          ),
        },
      );
      var opened = 0;
      await _show(
        tester,
        MyPlanCfSettingsPage(
          profileId: 1,
          plans: const [_plan],
          initialSettings: settings,
          advanced: true,
          issue: () => null,
          choiceFor: (_) => cfChoice(1, _plan, CfMode.domain, null),
          history: CfCandidateHistory(),
          customCidrs: const [],
          onSettingsChanged: (next) => settings = next,
          onApplyPlanSelection: (_, _, _, _) async {},
          onOpenPlanSheet: (_) async {
            opened++;
          },
        ),
        width: 320,
      );
      expect(find.textContaining('IPv4 优先'), findsOneWidget);
      await _capture(tester, 'fixed');
      Future<void> tap(String key) async {
        final finder = find.byKey(Key(key));
        if (finder.evaluate().isEmpty) {
          await tester.scrollUntilVisible(
            finder,
            300,
            scrollable: find.byType(Scrollable).first,
          );
        }
        await Scrollable.ensureVisible(tester.element(finder), alignment: 0.5);
        await tester.pumpAndSettle();
        await tester.tap(finder);
        await tester.pumpAndSettle();
      }

      await tap('cf_clear_profile_IPv4');
      expect(settings.activeProfile.pinnedIpv4, isNull);
      expect(settings.activeProfile.pinnedIpv6, '2001:db8::4');
      await tap('cf_clear_profile_IPv6');
      expect(find.text('自动优选'), findsOneWidget);
      await tap('cf_host_overrides_toggle');
      await tap('cf_plan_selection_edge/main');
      expect(opened, 0);
      await _capture(tester, 'host');
      await tap('cf_clear_edge_IPv4');
      expect(settings.nodeOverrides, isEmpty);
      expect(find.text('原域名'), findsOneWidget);
      await tap('cf_plan_selection_edge/main');
      expect(opened, 1);
      await _show(
        tester,
        MyPlanCfSettingsPage(
          key: const Key('basic'),
          profileId: 1,
          plans: const [_plan],
          ipv6MasterEnabled: false,
          initialSettings: const CfOptimizerSettings(
            profiles: [CfProfile(pinnedIpv6: '2001:db8::4')],
          ),
          issue: () => null,
          choiceFor: (_) => null,
          history: CfCandidateHistory(),
          customCidrs: const [],
          onSettingsChanged: (_) {},
          onApplyPlanSelection: (_, _, _, _) async {},
          onOpenPlanSheet: (_) async => fail('basic mode opened a route sheet'),
        ),
        width: 820,
      );
      expect(find.text('固定地址已暂停'), findsOneWidget);
      expect(find.byKey(const Key('cf_aux_retest_btn')), findsNothing);
      await _capture(tester, 'paused');
      await tap('cf_host_overrides_toggle');
      expect(
        find.byKey(const Key('cf_plan_selection_edge/main')),
        findsNothing,
      );
      expect(tester.takeException(), isNull);
    },
  );
  testWidgets(
    'scan separates missing and unknown regions and clears stale results on family switch',
    (tester) async {
      await _show(
        tester,
        MyPlanCfSpeedtestPage(
          plans: const [_plan],
          settings: const CfOptimizerSettings(),
          issue: () => null,
          twoStageProbeRunner:
              ({
                required ipv6,
                required sampleCount,
                required enableDownloadTest,
                required sniHost,
                required customCidrs,
                required onProgress,
              }) async => [
                for (final (ip, colo, ms) in const [
                  ('192.0.2.4', 'NRT', 48),
                  ('192.0.2.5', 'ZZZ', 65),
                  ('192.0.2.6', 'FRA', 72),
                ])
                  CfSpeedtestMeasurement.fromSweep({
                    'ip': ip,
                    'cidr': '192.0.2.0/24',
                    'actualProtocol': 'h2',
                    'colo': colo,
                    'ttfbMs': ms,
                    'probeCount': 1,
                    'successCount': 1,
                    if (colo == 'NRT') ...{
                      'h3Ok': true,
                      'h3Ms': 43,
                      'h3Colo': 'KIX',
                    },
                    if (colo == 'ZZZ') 'h3Failure': 'timeout',
                  }),
              ],
        ),
        dark: true,
      );
      await tester.tap(find.byKey(const Key('cf_speedtest_start_btn')));
      await tester.pumpAndSettle();
      await tester.drag(find.byType(ListView).first, const Offset(0, -420));
      await tester.pumpAndSettle();
      expect(find.textContaining('缺少 HK / SG / US'), findsOneWidget);
      expect(find.textContaining('未知 1'), findsOneWidget);
      expect(find.textContaining('H3 未通过'), findsOneWidget);
      expect(find.textContaining('H3 未测'), findsOneWidget);
      expect(
        find.textContaining('H2 48 ms NRT / H3 43 ms KIX'),
        findsOneWidget,
      );
      expect(
        tester.getTopLeft(find.byType(ListView).first).dy,
        greaterThanOrEqualTo(
          tester.getBottomLeft(find.text('Cloudflare 测速')).dy,
        ),
      );
      await Scrollable.ensureVisible(
        tester.element(find.byKey(const Key('cf_speedtest_sample_count'))),
      );
      await tester.pumpAndSettle();
      await _capture(tester, 'results');
      await tester.ensureVisible(find.text('IPv6'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('IPv6'));
      await tester.pumpAndSettle();
      expect(find.text('192.0.2.4'), findsNothing);
      expect(tester.takeException(), isNull);
    },
  );
}
