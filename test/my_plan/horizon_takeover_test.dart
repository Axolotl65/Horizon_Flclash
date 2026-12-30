import 'package:fl_clash/common/common.dart';
import 'package:fl_clash/enum/enum.dart';
import 'package:fl_clash/my_plan/horizon_takeover.dart';
import 'package:fl_clash/my_plan/managed_surface.dart';
import 'package:fl_clash/providers/providers.dart';
import 'package:fl_clash/state.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../helpers/test_app.dart';
import '../helpers/test_profiles.dart';

class _DeniedSetup extends SetupAction {
  @override
  Future<AuthorizeCode> authorizeCore() async => AuthorizeCode.error;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  ProviderContainer scope({bool safe = false}) {
    final container = ProviderContainer(
      overrides: [
        profilesProvider.overrideWith(TestProfiles.new),
        horizonWorkspaceProvider.overrideWith(
          (ref) => ref.watch(currentProfileIdProvider) != 2,
        ),
        horizonAdvancedProvider.overrideWith(
          (ref) => ref.watch(currentProfileIdProvider) == 1,
        ),
        safeModeProvider.overrideWithValue(safe),
        setupActionProvider.overrideWith(_DeniedSetup.new),
      ],
    );
    addTearDown(container.dispose);
    globalState.container = container;
    return container;
  }

  setUp(() => SharedPreferences.setMockInitialValues({}));

  test(
    'managed choices survive restart and leave ordinary preferences intact',
    () async {
      final c = scope();
      final original = c.read(patchClashConfigProvider);
      final network = c.read(networkSettingProvider);
      expect(c.read(updateParamsProvider).tun.enable, isTrue);
      expect(c.read(proxyStateProvider).systemProxy, isFalse);
      await c
          .read(horizonTakeoverProvider.notifier)
          .set(tun: true, value: false);
      final resumed = scope();
      await resumed.read(horizonTakeoverProvider.notifier).restore();
      expect(resumed.read(updateParamsProvider).tun.enable, isFalse);
      expect(resumed.read(proxyStateProvider).systemProxy, isTrue);
      c.read(currentProfileIdProvider.notifier).value = 1;
      c.read(systemActionProvider.notifier).updateSystemProxy(true);
      expect(c.read(updateParamsProvider).tun.enable, isTrue);
      expect(c.read(proxyStateProvider).systemProxy, isTrue);
      c.read(currentProfileIdProvider.notifier).value = 2;
      expect(c.read(patchClashConfigProvider), original);
      expect(c.read(networkSettingProvider), network);
      expect(c.read(updateParamsProvider).tun.enable, original.tun.enable);
      expect(c.read(proxyStateProvider).systemProxy, network.systemProxy);
      expect(scope(safe: true).read(proxyStateProvider).systemProxy, isFalse);
    },
  );

  testWidgets('denial allows a manual switch without changing native TUN', (
    tester,
  ) async {
    loadAppLocalizations(const Locale('en'));
    final c = scope();
    c
        .read(patchClashConfigProvider.notifier)
        .update((s) => s.copyWith.tun(enable: true));
    await c.read(setupActionProvider.notifier).requestAdmin(true);
    expect(c.read(effectiveTunProvider), isFalse);
    expect(c.read(patchClashConfigProvider).tun.enable, isTrue);
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: c,
        child: const TestApp(
          locale: Locale('zh'),
          child: Center(
            child: SizedBox(width: 302, child: HorizonTakeoverCard()),
          ),
        ),
      ),
    );
    expect(find.text('未授权 · 重试'), findsOneWidget);
    await tester.tap(find.text('仅兼容应用'));
    await tester.pumpAndSettle();
    expect(c.read(effectiveSystemProxyProvider), isTrue);
    expect(find.text('未授权 · 重试'), findsNothing);
  });
}
