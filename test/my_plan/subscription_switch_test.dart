import 'dart:typed_data';

import 'package:fl_clash/enum/enum.dart';
import 'package:fl_clash/models/models.dart';
import 'package:fl_clash/my_plan/managed_surface.dart';
import 'package:fl_clash/my_plan/models.dart';
import 'package:fl_clash/my_plan/profile_integrity.dart';
import 'package:fl_clash/my_plan/state.dart';
import 'package:fl_clash/my_plan/subscription_switch.dart';
import 'package:fl_clash/providers/providers.dart';
import 'package:fl_clash/state.dart';
import 'package:fl_clash/ui/ui.dart';
import 'package:fl_clash/views/profiles/profiles.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import '../helpers/test_app.dart';
import '../helpers/test_profiles.dart';

const managed = Profile(
  id: 1,
  label: 'Managed',
  type: ProfileType.url,
  url: 'https://example.test/sub/one',
  autoUpdateDuration: Duration.zero,
);
const ordinary = Profile(
  id: 2,
  label: '123',
  autoUpdateDuration: Duration.zero,
);
final pending = managed.copyWith(
  id: 3,
  label: 'Pending',
  url: 'https://example.test/sub/two',
);
final session = MyPlanSession(
  server: Uri.parse('https://example.test'),
  username: 'demo',
  plan: null,
);

ProviderContainer setup(List<Profile> profiles, int current) {
  final container = ProviderContainer(
    overrides: [
      profilesProvider.overrideWith(() => TestProfiles(profiles)),
      currentProfileIdProvider.overrideWithBuild((_, _) => current),
      safeModeProvider.overrideWithValue(false),
      myPlanProfileBytesReaderProvider.overrideWithValue(
        (_) async => Uint8List.fromList([1]),
      ),
    ],
  );
  addTearDown(container.dispose);
  container.read(myPlanSessionProvider.notifier).signIn(session);
  container
      .read(myPlanSubscriptionSourceProvider.notifier)
      .accept(Uri.parse(managed.url));
  return container;
}

void main() {
  testWidgets(
    'picker confirms before leaving and returning, import preserves selection',
    (tester) async {
      final container = setup([managed], managed.id);
      globalState.container = container;
      container.read(viewSizeProvider.notifier).value = const Size(800, 600);
      container.read(profilesActionProvider.notifier).putProfile(ordinary);
      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: const TestApp(
            locale: Locale('zh', 'CN'),
            child: Column(
              children: [HorizonOtherSubscriptionsRow(), HorizonReturnButton()],
            ),
          ),
        ),
      );
      Future<void> tap(String label) async {
        await tester.tap(find.text(label));
        await tester.pumpAndSettle();
      }

      await tap('使用其他订阅');
      expect(find.text('Managed'), findsNothing);
      expect(find.text('添加订阅'), findsOneWidget);
      await tap('123');
      expect(container.read(currentProfileIdProvider), managed.id);
      await tap('切换');
      expect(container.read(currentProfileIdProvider), ordinary.id);
      await tap('返回 Horizon');
      expect(container.read(currentProfileIdProvider), ordinary.id);
      await tap('返回');
      expect(container.read(currentProfileIdProvider), managed.id);
      expect(container.read(profilesProvider), [managed, ordinary]);
    },
  );

  testWidgets('native grid and fallback only use ordinary entries', (
    tester,
  ) async {
    final second = ordinary.copyWith(id: 4, label: 'Work');
    final container = setup([managed, ordinary, pending, second], 404);
    globalState.container = container;
    container.read(viewSizeProvider.notifier).value = const Size(800, 600);
    expect(
      container.read(horizonOwnershipProvider(pending)),
      HorizonOwnership.unverified,
    );
    expect(
      container.read(setupActionProvider.notifier).recoverMissingProfile(),
      ordinary,
    );
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: const TestApp(locale: Locale('zh', 'CN'), child: ProfilesView()),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('123'), findsOneWidget);
    expect(find.text('Managed'), findsNothing);
    expect(find.text('Pending'), findsNothing);
    final closed = showNestedSheet<void>(
      tester.element(find.byType(ProfilesView)),
      builder: (_) => ReorderableProfilesSheet(profiles: [second, ordinary]),
    );
    await tester.pumpAndSettle();
    final sheet = find.descendant(
      of: find.byType(ReorderableProfilesSheet),
      matching: find.byType(Scaffold),
    );
    tester.widget<Scaffold>(sheet).confirmationAction!.onPressed!();
    await tester.pumpAndSettle();
    await closed;
    expect(container.read(profilesProvider), [
      managed,
      second,
      pending,
      ordinary,
    ]);
  });
}
