import 'package:dio/dio.dart';
import 'package:fl_clash/common/common.dart';
import 'package:fl_clash/providers/action.dart';
import 'package:fl_clash/providers/app.dart';
import 'package:fl_clash/providers/config.dart';
import 'package:fl_clash/state.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:prism_ui/common_button.dart';

import '../helpers/test_app.dart';
import '../helpers/host_scaffold.dart';

const _runningVersion = '0.9.5-horizon.14';

Future<ProviderContainer> pumpApp(WidgetTester tester, {Locale? locale}) async {
  final container = ProviderContainer();
  addTearDown(container.dispose);
  globalState.container = container;
  // appSettingProvider is autoDispose; in the app `configProvider` keeps it
  // alive, so the test has to hold a listener or edits are dropped.
  container.listen(appSettingProvider, (_, _) {}, fireImmediately: true);
  container
      .read(viewSizeProvider.notifier)
      .update((_) => const Size(1200, 800));

  await tester.pumpWidget(
    UncontrolledProviderScope(
      container: container,
      child: TestApp(
        locale: locale,
        child: const HostScaffold(body: SizedBox.shrink()),
      ),
    ),
  );
  await tester.pump();
  return container;
}

/// The dialog blocks until the user answers, so tests must close it before
/// awaiting the call that opened it.
Future<void> tapCancel(WidgetTester tester) async {
  await tester.tap(find.byType(TextButton).first);
  await tester.pumpAndSettle();
}

void main() {
  setUpAll(() {
    globalState.packageInfo = PackageInfo(
      appName: 'FlClash',
      packageName: 'com.follow.clash',
      version: _runningVersion,
      buildNumber: '1',
    );
  });

  for (final confirm in [true, false]) {
    testWidgets(
      'automatic prompt opens the fixed page only on confirmation ($confirm)',
      (tester) async {
        final container = await pumpApp(tester);
        final previous = launchReleasePage;
        final opened = <Uri>[];
        launchReleasePage = (uri) async {
          opened.add(uri);
          return true;
        };
        addTearDown(() => launchReleasePage = previous);
        final interceptor = InterceptorsWrapper(
          onRequest: (options, handler) {
            handler.resolve(
              Response(
                requestOptions: options,
                statusCode: 200,
                data: {
                  'draft': false,
                  'prerelease': false,
                  'tag_name': 'v0.9.5-horizon.15',
                  'body': 'untrusted notes',
                  'html_url': 'https://panel.example',
                },
              ),
            );
          },
        );
        request.releaseDio.interceptors.add(interceptor);
        addTearDown(() => request.releaseDio.interceptors.remove(interceptor));
        final action = container.read(commonActionProvider.notifier);
        final shown = action.autoCheckUpdate();
        await tester.pumpAndSettle();
        expect(find.textContaining('v0.9.5-horizon.15'), findsOneWidget);
        expect(find.textContaining('untrusted notes'), findsNothing);
        expect(opened, isEmpty);
        if (confirm) {
          await tester.tap(find.widgetWithText(TextButton, 'View'));
          await tester.pumpAndSettle();
        } else {
          await tapCancel(tester);
        }
        expect(await shown, isTrue);
        expect(container.read(updateDownloadStateProvider), isNull);
        expect(container.read(appSettingProvider).autoCheckUpdate, confirm);
        if (confirm) {
          expect(
            opened.single.toString(),
            'https://github.com/Axolotl65/Horizon_Flclash/releases/tag/v0.9.5-horizon.15',
          );
        } else {
          expect(opened, isEmpty);
          expect(await action.autoCheckUpdate(), isFalse);
        }
      },
    );
  }

  testWidgets('a manual check keeps the setting and reports a failure', (
    tester,
  ) async {
    final container = await pumpApp(tester);

    final shown = container
        .read(commonActionProvider.notifier)
        .checkUpdateResultHandle(isUser: true);
    await tester.pumpAndSettle();

    expect(find.text('Check for updates'), findsOneWidget);

    await tapCancel(tester);
    await shown;
    expect(container.read(appSettingProvider).autoCheckUpdate, isTrue);
  });
}
