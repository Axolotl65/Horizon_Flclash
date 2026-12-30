import 'package:fl_clash/common/common.dart';
import 'package:fl_clash/pages/scan.dart';
import 'package:fl_clash/providers/providers.dart';
import 'package:fl_clash/state.dart';
import 'package:fl_clash/ui/icons/icons.dart';
import 'package:fl_clash/views/dashboard/dashboard.dart';
import 'package:fl_clash/widgets/widgets.dart';
import 'package:flutter/services.dart' show Clipboard;
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'connect_entry.dart';
import 'managed_surface.dart';

const _classicKey = 'subscription.guide.skipped';
final _classicProvider = FutureProvider<bool>((ref) async {
  final prefs = await SharedPreferences.getInstance();
  return prefs.getBool(_classicKey) ?? false;
});

class ConnectHome extends ConsumerWidget {
  const ConnectHome({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    if (ref.watch(myPlanManagedActiveProvider)) {
      return const DashboardView(managed: true);
    }
    if (ref.watch(safeModeProvider) ||
        ref.watch(profilesProvider.select((profiles) => profiles.isNotEmpty))) {
      return const DashboardView();
    }
    return ref
        .watch(_classicProvider)
        .when(
          data: (skipped) =>
              skipped ? const DashboardView() : const SubscriptionGuide(),
          loading: () => const SizedBox.shrink(),
          error: (_, _) => const DashboardView(),
        );
  }
}

Future<void> scanSubscription(BuildContext context, WidgetRef ref) async {
  final String? url = system.isDesktop
      ? await globalState.safeRun<String?>(picker.pickerConfigQRCode)
      : await BaseNavigator.push(context, const ScanPage());
  if (url == null || !context.mounted) return;
  if (!system.isDesktop) await whenRouteUncovered(context);
  if (context.mounted) await _import(context, ref, url);
}

Future<void> _import(BuildContext context, WidgetRef ref, String? url) async {
  final uri = url == null ? null : Uri.tryParse(url);
  if (uri?.scheme == 'flclash-sub' && !ref.read(safeModeProvider)) {
    await handleSubscriptionLink(context, ref, uri!);
  } else if (url == null || uri?.scheme == 'flclash-sub') {
    await dialogs.showAlert(
      message: TextSpan(text: context.appLocalizations.invalidLinkTip),
    );
  } else {
    await ref.read(profilesActionProvider.notifier).addProfileFromLink(url);
  }
}

class SubscriptionGuide extends ConsumerWidget {
  const SubscriptionGuide({super.key, this.reopened = false});
  final bool reopened;

  Future<void> _paste(BuildContext context, WidgetRef ref) async {
    final data = await globalState.safeRun(
      () => Clipboard.getData(Clipboard.kTextPlain),
    );
    if (!context.mounted) return;
    await _import(context, ref, profileUrlFromQrCodes([data?.text]));
  }

  Future<void> _useClassic(BuildContext context, WidgetRef ref) async {
    final saved = await globalState.safeRun(() async {
      final prefs = await SharedPreferences.getInstance();
      return prefs.setBool(_classicKey, true);
    });
    if (!context.mounted || saved == null) return;
    if (!saved) {
      await dialogs.showAlert(
        message: TextSpan(
          text: context.appLocalizations.databaseWriteFailedTip,
        ),
      );
      return;
    }
    ref.invalidate(_classicProvider);
    if (reopened) Navigator.of(context).pop();
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final zh = Localizations.localeOf(context).languageCode == 'zh';
    return Scaffold(
      title: 'FlClash',
      body: Builder(
        builder: (context) => ListView(
          padding: EdgeInsets.fromLTRB(
            20,
            context.contentTopPadding + 48,
            20,
            context.bottomInset + 24,
          ),
          children: [
            Center(
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 440),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    GlyphIcon(
                      AppGlyphs.link,
                      size: 44,
                      color: context.colorScheme.primary,
                    ),
                    const SizedBox(height: 16),
                    Text(
                      zh ? '添加订阅' : 'Add subscription',
                      textAlign: TextAlign.center,
                      style: AppTextStyle.title2.of(context, emphasized: true),
                    ),
                    const SizedBox(height: 12),
                    Text(
                      zh
                          ? '在订阅服务网页选择「连接 FlClash」，按提示在这里输入六位配对码。'
                          : 'Select Connect FlClash on the service website and enter the six-digit code here if prompted.',
                      textAlign: TextAlign.center,
                    ),
                    const SizedBox(height: 24),
                    FilledButton(
                      onPressed: () => scanSubscription(context, ref),
                      child: Text(zh ? '扫码添加' : 'Scan QR code'),
                    ),
                    const SizedBox(height: 16),
                    generateSection(
                      atTop: true,
                      items: [
                        ListItem(
                          leading: const GlyphIcon(AppGlyphs.paste),
                          title: Text(zh ? '从剪贴板添加' : 'Paste from clipboard'),
                          onTap: () => _paste(context, ref),
                        ),
                        ListItem(
                          leading: const GlyphIcon(AppGlyphs.keyboard),
                          title: Text(zh ? '手动输入' : 'Enter manually'),
                          trailing: const GlyphIcon(AppGlyphs.chevronForward),
                          onTap: () => openSubscriptionService(context, ref),
                        ),
                      ],
                    ),
                    if (!reopened || ref.watch(profilesProvider).isEmpty) ...[
                      const SizedBox(height: 20),
                      TextButton(
                        onPressed: () => _useClassic(context, ref),
                        child: Text(
                          zh ? '使用经典版 FlClash' : 'Use classic FlClash',
                        ),
                      ),
                    ],
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
