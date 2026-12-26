import 'package:fl_clash/my_plan/models.dart';
import 'package:fl_clash/my_plan/plan_sections.dart';
import 'package:fl_clash/my_plan/privacy_probe.dart';
import 'package:fl_clash/my_plan/state.dart';
import 'package:fl_clash/ui/ui.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../helpers/test_app.dart';

void main() {
  testWidgets(
    'stale results and missing checks stay visible without addresses',
    (tester) async {
      SharedPreferences.setMockInitialValues(const {});
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(320, 800);
      addTearDown(tester.view.reset);
      final cache = MyPlanPrivacyProbeCache.instance;
      addTearDown(cache.clearMemory);
      await cache.save(
        'panel.example_alice',
        LocalPrivacyProbeReport.fromJson({
          'checked_at': DateTime.now()
              .subtract(const Duration(days: 2))
              .toIso8601String(),
          'status': 'warn',
          'summary': 'Unexpected response from 2001:db8::1',
          'domestic_stun': {'status': 'pass', 'summary': '192.0.2.1'},
          'overseas_stun': {
            'status': 'warn',
            'summary': 'IPv6 response 2001:db8::1',
          },
          'dns_leak_check': {
            'status': 'pass',
            'dns_leak_api': {'status': 'warn', 'summary': 'Timeout'},
          },
        }),
      );
      await tester.pumpWidget(
        TestApp(
          locale: const Locale('en'),
          overrides: [
            myPlanPrivacyProbeAutoStartProvider.overrideWithValue(false),
          ],
          child: Scaffold(
            title: 'Test',
            body: ListView(
              children: [
                MyPlanAdvancedPrivacySection(
                  session: MyPlanSession(
                    server: Uri.parse('https://panel.example'),
                    username: 'alice',
                    userAccessToken: '',
                    plan: null,
                  ),
                  routing: const MyPlanSmartRouting(),
                  onSaveRouting: (_) async => true,
                ),
              ],
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.textContaining('Out of date'), findsOneWidget);
      expect(find.text('Overseas STUN (IPv4)'), findsOneWidget);
      expect(find.text('Overseas STUN (IPv6)'), findsOneWidget);
      expect(find.text('Upstream DNS'), findsOneWidget);
      expect(find.text('Cloud Audit'), findsOneWidget);
      expect(find.text('Domestic STUN (IPv4)'), findsNothing);
      expect(find.textContaining('2001:db8::1'), findsNothing);
      expect(find.textContaining('192.0.2.1'), findsNothing);
      await tester.tap(find.text('Check details'));
      await tester.pumpAndSettle();
      expect(find.textContaining('2001:db8::1'), findsOneWidget);
      expect(find.textContaining('192.0.2.1'), findsOneWidget);
    },
  );
}
