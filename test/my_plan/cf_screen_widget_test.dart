import 'dart:async';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:fl_clash/core/controller.dart';
import 'package:fl_clash/core/interface.dart';
import 'package:fl_clash/core/method.dart';
import 'package:fl_clash/core/spill.dart';
import 'package:fl_clash/my_plan/cf_screen.dart';
import 'package:fl_clash/my_plan/cf_snapshot.dart';
import 'package:fl_clash/my_plan/cf_transport_status.dart';
import 'package:fl_clash/my_plan/cf_auto_probe.dart';
import 'package:fl_clash/my_plan/cf_optimizer.dart';
import 'package:fl_clash/my_plan/cf_optimizer_sheet.dart';
import 'package:fl_clash/my_plan/cf_settings.dart';
import 'package:fl_clash/my_plan/cf_settings_page.dart';
import 'package:fl_clash/my_plan/cf_speedtest_page.dart';
import 'package:fl_clash/my_plan/port_state.dart';
import 'package:fl_clash/my_plan/ports.dart' show MyPlanPortSettings;
import 'package:fl_clash/ui/ui.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart' show FontLoader;
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../helpers/test_app.dart';

class _ManualSweep extends CoreHandlerInterface {
  late Map request;

  @override
  Future<Object?> invokeMethod({
    required CoreMethod method,
    Object? arguments,
    Duration? timeout,
    CoreResultModel? model,
  }) async {
    expect(method, CoreMethod.cfSweep);
    request = arguments as Map;
    return {
      'results': [
        for (final protocol in ['h3', 'h2'])
          {
            'ip': protocol == 'h3' ? '192.0.2.3' : '192.0.2.2',
            'protocol': 'h3',
            'actualProtocol': protocol,
            'successCount': 2,
            'probeCount': 2,
            'ttfbMs': 42,
            'colo': 'NRT',
            'h3Ok': true,
          },
      ],
    };
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

const _output = String.fromEnvironment(
  'CF_SCREENSHOTS',
  defaultValue: String.fromEnvironment('ROUTE_SCREENSHOTS'),
);
const _font = String.fromEnvironment(
  'CF_FONT',
  defaultValue: String.fromEnvironment('ROUTE_FONT'),
);
final _boundary = GlobalKey();
const CfPlan _plan = (
  name: '日本 01',
  plan: 'edge/main',
  revision: 1,
  split: false,
  server: 'edge.example.org',
  endpoints: null,
  sameAddress: false,
  automatic: (upload: false, download: false),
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
  testWidgets('only advanced devices can change the saved transport', (
    tester,
  ) async {
    var ports = const MyPlanPortSettings();
    final splitPlan = (
      name: _plan.name,
      plan: _plan.plan,
      revision: _plan.revision,
      split: true,
      server: _plan.server,
      endpoints: null,
      sameAddress: false,
      automatic: (upload: false, download: false),
      downloadServer: 'down.example.org',
      upload: _plan.upload,
      download: (sni: 'down.example.org', host: 'down.example.org', port: 443),
    );
    Future<void> show(bool advanced) => _show(
      tester,
      MyPlanCfSettingsPage(
        key: ValueKey(advanced),
        profileId: 7,
        plans: [splitPlan],
        advanced: advanced,
        initialSettings: ports.optimizerFor(7),
        issue: () => null,
        choiceFor: (_) => null,
        customCidrs: const [],
        onSettingsChanged: (_) {},
        onApplyPlanSelection: (_, _, _, _) async {},
        onOpenPlanSheet: (_) async {},
        transportStatus: CfTransportStatus(
          plan: splitPlan,
          read: () async => {
            'upload': ports.optimizerFor(7).transport == CfTransport.h2
                ? {'protocol': 'h2', 'ageSeconds': 10, 'colo': 'NRT'}
                : {
                    'protocol': 'h3',
                    'ageSeconds': 12,
                    'colo': 'HKG',
                    'bbr': true,
                  },
            if (ports.optimizerFor(7).transport == CfTransport.preferH3)
              'download': {
                'protocol': 'h2',
                'ageSeconds': 5,
                'reason': 'handshake-timeout',
                'retrySeconds': 245,
              },
          },
        ),
        onChangeTransport: (previous, next) async {
          expect(previous, ports.optimizerFor(7).transport);
          ports = ports.withOptimizer(
            7,
            ports.optimizerFor(7).copyWith(transport: next),
          );
          await saveMyPlanPortSettings(ports);
          return CfApplyResult.applied;
        },
      ),
      width: advanced ? 320 : 820,
    );
    await show(true);
    expect(find.textContaining('上行 · H3 · HKG · BBR'), findsOneWidget);
    expect(find.textContaining('下行 · H2'), findsOneWidget);
    expect(find.textContaining('握手超时 · 245 秒后可重试 H3'), findsOneWidget);
    await _capture(tester, 'cf-transport-320');
    await tester.tap(find.text('仅 H2'));
    await tester.pumpAndSettle();
    ports = await loadMyPlanPortSettings();
    expect(ports.optimizerFor(7).transport, CfTransport.h2);
    expect(ports.optimizerFor(8).transport, CfTransport.preferH3);
    expect(ports.optimizerFor(null).transport, CfTransport.preferH3);
    tester.view.physicalSize = const Size(820, 844);
    await tester.pumpAndSettle();
    expect(find.textContaining('H2 · NRT'), findsOneWidget);
    expect(find.textContaining('握手超时'), findsNothing);
    await _capture(tester, 'cf-transport-820');
    await show(false);
    expect(find.byKey(const Key('cf_transport')), findsNothing);
    expect(find.byType(CfTransportStatus), findsNothing);
    expect(tester.takeException(), isNull);
  });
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
  testWidgets('quick selection keeps download budget visible when collapsed', (
    tester,
  ) async {
    await _show(tester, MyPlanCfOptimizerSheet(plan: _plan, issue: () => null));
    expect(find.text('测速并优选').hitTestable(), findsOneWidget);
    await _capture(tester, 'cf-quick-390');
    await tester.tap(find.text('高级选项'));
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.text('下载测速'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('下载测速'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('高级选项'));
    await tester.pumpAndSettle();
    expect(find.textContaining('最多下载 3 MiB'), findsOneWidget);
    expect(find.text('下载测速'), findsNothing);
    tester.view.physicalSize = const Size(820, 1180);
    await tester.pumpAndSettle();
    await _capture(tester, 'cf-quick-820');
  });
  testWidgets(
    'managed and legacy screens probe one selected protocol and reject downgrades',
    (tester) async {
      final api = _ManualSweep();
      CoreController.test(api);
      addTearDown(CoreController.resetInstance);
      final managedScreens = CfScreen.directions(_plan, {
        'x-horizon-cf': {'transport': 'auto'},
        'alpn': ['h2'],
        'xhttp-opts': {'mode': 'packet-up'},
      }, null);
      Future<void> showManaged(List<Map> addresses) => _show(
        tester,
        MyPlanCfSpeedtestPage(
          plans: const [_plan],
          key: const Key('managed'),
          screens: managedScreens,
          snapshot: CfSnapshot.fromConfig({
            'x-horizon-cf-candidates': {
              'revision': 'r1',
              'addresses': addresses,
            },
          }),
          settings: const CfOptimizerSettings(),
          issue: () => null,
        ),
        width: 320,
      );
      await showManaged([
        {'ip': '192.0.2.3', 'expires_at': '2099-01-01T00:00:00Z'},
        {'ip': '192.0.2.4', 'expires_at': '2020-01-01T00:00:00Z'},
      ]);
      expect(find.text('初筛协议'), findsNothing);
      await tester.tap(find.text('高级选项'));
      await tester.pumpAndSettle();
      expect(find.text('初筛协议'), findsOneWidget);
      await tester.tap(find.text('开始测速'));
      await tester.pumpAndSettle();
      expect(api.request['protocols'], ['h3']);
      expect(api.request['enableH3Probe'], true);
      expect(api.request['enableDownload'], false);
      expect(find.textContaining('H3 42 ms NRT'), findsOneWidget);
      expect(api.request['candidateIps'], ['192.0.2.3']);
      await _capture(tester, 'managed-h3');
      await showManaged([
        {'ip': '192.0.2.3', 'expires_at': '2020-01-01T00:00:00Z'},
      ]);
      await tester.tap(find.text('复测'));
      await tester.pumpAndSettle();
      expect(api.request['candidateIps'], isEmpty);
      expect(find.text('192.0.2.3'), findsNothing);
      await showManaged([]);
      await tester.tap(find.text('高级选项'));
      await tester.pumpAndSettle();
      await tester.ensureVisible(find.text('H2'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('H2'));
      await tester.pumpAndSettle();
      expect(find.textContaining('H3 42 ms NRT'), findsNothing);
      await tester.tap(find.text('开始测速'));
      await tester.pumpAndSettle();
      expect(api.request['protocols'], ['h2']);
      expect(api.request['enableH3Probe'], false);
      expect(api.request['candidateIps'], isEmpty);
      await tester.tap(find.text('高级选项'));
      await tester.pumpAndSettle();
      await tester.ensureVisible(find.text('网段扫描'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('网段扫描'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('开始测速'));
      await tester.pumpAndSettle();
      expect(api.request.containsKey('candidateIps'), isFalse);
      expect(tester.takeException(), isNull);

      await _show(
        tester,
        MyPlanCfSpeedtestPage(
          key: const Key('managed-h2'),
          plans: const [_plan],
          screens: managedScreens,
          settings: const CfOptimizerSettings(transport: CfTransport.h2),
          issue: () => null,
        ),
        dark: true,
      );
      await tester.tap(find.text('高级选项'));
      await tester.pumpAndSettle();
      await _capture(tester, 'cf-screen-h2-dark');
      await tester.tap(find.text('开始测速'));
      await tester.pumpAndSettle();
      expect(api.request['protocols'], ['h2']);
      expect(api.request['enableH3Probe'], false);
      final plan = (
        name: _plan.name,
        plan: _plan.plan,
        revision: 1,
        split: true,
        server: _plan.server,
        endpoints: null,
        sameAddress: false,
        automatic: (upload: false, download: false),
        downloadServer: 'down.example.org',
        upload: _plan.upload,
        download: (
          sni: 'down.example.org',
          host: 'down.example.org',
          port: 8443,
        ),
      );
      final screens = CfScreen.directions(plan, {
        'x-horizon-cf': {},
        'alpn': ['h2'],
        'xhttp-opts': {
          'download-settings': {
            'alpn': ['h3'],
          },
        },
      }, null);
      await _show(
        tester,
        MyPlanCfSpeedtestPage(
          plans: [plan],
          screens: screens,
          settings: const CfOptimizerSettings(),
          issue: () => null,
        ),
      );
      Future<void> tap(String text) async {
        await tester.ensureVisible(find.text(text));
        await tester.pumpAndSettle();
        await tester.tap(find.text(text));
        await tester.pumpAndSettle();
      }

      await _capture(tester, 'cf-manual-390');
      await tap('高级选项');
      await tap('H3');
      expect(
        find.byKey(const Key('cf_speedtest_download_toggle')),
        findsNothing,
      );
      await tap('开始测速');
      expect(api.request['protocols'], ['h3']);
      expect(api.request['enableH3Probe'], true);
      expect(api.request['sni'], 'down.example.org');
      expect(api.request.containsKey('candidateIps'), isFalse);
      expect(api.request['port'], 8443);
      expect(api.request['enableDownload'], false);
      expect(find.text('192.0.2.2'), findsNothing);
      expect(find.textContaining('H3 42 ms NRT'), findsOneWidget);
      await _capture(tester, 'protocol-h3');
      await tap('复测');
      expect(api.request['candidateIps'], ['192.0.2.3']);
      await tap('高级选项');
      await tap('H2');
      expect(find.text('192.0.2.3'), findsNothing);
      await tap('开始测速');
      expect(api.request['protocols'], ['h2']);
      expect(api.request['sni'], 'edge.example.org');
      await tap('高级选项');
      await tap('自动');
      await tap('开始测速');
      expect(api.request.containsKey('protocols'), isFalse);
      expect(api.request['enableDownload'], isTrue);
      await _show(
        tester,
        MyPlanCfSpeedtestPage(
          key: const Key('single-protocol'),
          plans: [_plan, plan],
          initialPlan: plan,
          defaultRoute: 'Direct choice',
          screens: [
            CfScreen(_plan, _plan.upload!, null, const ['h3'], null, false),
            screens.first,
          ],
          settings: const CfOptimizerSettings(),
          issue: () => null,
        ),
        width: 1600,
        dark: true,
      );
      tester.view.physicalSize = const Size(820, 1180);
      await tester.pumpAndSettle();
      await _capture(tester, 'cf-manual-820');
      await tap('高级选项');
      expect(find.text('H3'), findsNothing);
      expect(find.textContaining('订阅仅提供 H2'), findsOneWidget);
      expect(find.textContaining('当前使用 Direct choice'), findsOneWidget);
      expect(find.byKey(const Key('cf_speedtest_plan')), findsOneWidget);
      expect(find.text('H2'), findsOneWidget);
      await _capture(tester, 'protocol-single');
    },
  );
  testWidgets(
    'a switch during a sweep leaves view-only results until a fresh test',
    (tester) async {
      CoreController.test(_ManualSweep());
      addTearDown(CoreController.resetInstance);
      final recovery = Completer<void>();
      String? issue;
      await _show(
        tester,
        MyPlanCfSpeedtestPage(
          plans: const [_plan],
          settings: const CfOptimizerSettings(),
          issue: () => issue,
          pending: () => recovery.future,
        ),
      );
      final start = find.byKey(const Key('cf_speedtest_start_btn'));
      await tester.tap(start);
      await tester.pump();
      expect(find.text('192.0.2.3'), findsNothing);
      issue = '网络已变化，请重新测速';
      recovery.complete();
      await tester.pumpAndSettle();
      expect(find.text(issue), findsOneWidget);
      expect(find.text('已测结果，仅供参考'), findsOneWidget);
      expect(
        find.byKey(const Key('cf_speedtest_retest_192.0.2.3')),
        findsNothing,
      );
      final item = find.byKey(const Key('cf_speedtest_result_192.0.2.3'));
      expect(tester.widget<ListItem>(item).onTap, isNull);
      issue = null;
      await tester.tap(start);
      await tester.pumpAndSettle();
      expect(tester.widget<ListItem>(item).onTap, isNotNull);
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
      await _capture(tester, 'cf-results-390');
      tester.view.physicalSize = const Size(820, 1180);
      await tester.pumpAndSettle();
      await _capture(tester, 'cf-results-820');
      await tester.tap(find.text('高级选项'));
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
