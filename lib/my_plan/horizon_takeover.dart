import 'package:fl_clash/common/common.dart';
import 'package:fl_clash/providers/providers.dart';
import 'package:fl_clash/ui/icons/icons.dart';
import 'package:fl_clash/ui/ui.dart';
import 'package:fl_clash/views/dashboard/style.dart';
import 'package:fl_clash/views/dashboard/widgets/card.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'managed_surface.dart';
import 'routing_strings.dart';

typedef _Preferences = ({bool? basicTun, bool advancedTun, bool advancedProxy});

class _HorizonTakeover extends Notifier<_Preferences> {
  static const _basic = 'horizon.takeover.basicTun';
  static const _tun = 'horizon.takeover.advancedTun';
  static const _proxy = 'horizon.takeover.advancedProxy';

  @override
  _Preferences build() =>
      (basicTun: true, advancedTun: true, advancedProxy: false);

  Future<void> restore() async {
    final prefs = await SharedPreferences.getInstance();
    state = (
      basicTun: prefs.getBool(_basic) ?? true,
      advancedTun: prefs.getBool(_tun) ?? true,
      advancedProxy: prefs.getBool(_proxy) ?? false,
    );
  }

  // Keep the saved preference for next launch. Until the user retries,
  // neither basic option is selected after a failed authorization.
  void denied(bool advanced) {
    if (advanced) {
      state = (
        basicTun: state.basicTun,
        advancedTun: false,
        advancedProxy: state.advancedProxy,
      );
    } else if (state.basicTun == true) {
      state = (
        basicTun: null,
        advancedTun: state.advancedTun,
        advancedProxy: state.advancedProxy,
      );
    }
  }

  Future<void> set({required bool tun, required bool value}) async {
    if (!ref.read(managedTakeoverProvider)) return;
    final advanced = ref.read(horizonAdvancedProvider);
    final key = advanced ? (tun ? _tun : _proxy) : _basic;
    final enabled = !advanced && !tun ? !value : value;
    state = (
      basicTun: advanced ? state.basicTun : enabled,
      advancedTun: advanced && tun ? enabled : state.advancedTun,
      advancedProxy: advanced && !tun ? enabled : state.advancedProxy,
    );
    try {
      final prefs = await SharedPreferences.getInstance();
      if (await prefs.setBool(key, enabled)) return;
    } catch (error) {
      commonPrint.log('Horizon takeover preferences: ${error.runtimeType}');
    }
    dialogs.showBanner('接管设置仅本次有效，未能保存到本机', level: BannerLevel.error);
  }
}

final horizonTakeoverProvider =
    NotifierProvider<_HorizonTakeover, _Preferences>(_HorizonTakeover.new);
final managedTakeoverProvider = Provider<bool>(
  (ref) =>
      system.isDesktop &&
      !ref.watch(safeModeProvider) &&
      ref.watch(horizonWorkspaceProvider),
);

final effectiveTunProvider = Provider<bool>((ref) {
  if (!ref.watch(managedTakeoverProvider)) {
    return ref.watch(
      patchClashConfigProvider.select((state) => state.tun.enable),
    );
  }
  final choice = ref.watch(horizonTakeoverProvider);
  return ref.watch(horizonAdvancedProvider)
      ? choice.advancedTun
      : choice.basicTun == true;
});

final effectiveSystemProxyProvider = Provider<bool>((ref) {
  if (!ref.watch(managedTakeoverProvider)) {
    return ref.watch(
      networkSettingProvider.select((state) => state.systemProxy),
    );
  }
  final choice = ref.watch(horizonTakeoverProvider);
  return ref.watch(horizonAdvancedProvider)
      ? choice.advancedProxy
      : choice.basicTun == false;
});

class HorizonTakeoverCard extends ConsumerWidget {
  const HorizonTakeoverCard({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final selected = ref.watch(
      horizonTakeoverProvider.select((s) => s.basicTun),
    );
    final colors = context.colorScheme;
    final zh = myPlanRoutingStrings(context).isZh;
    final title = zh ? '接管范围' : 'Traffic capture';
    Widget option(bool tun, bool icon) {
      final active = tun == selected;
      final ink = active ? colors.primary : colors.onSurface;
      return Semantics(
        checked: active,
        inMutuallyExclusiveGroup: true,
        child: PressSurface(
          fill: active
              ? colors.primary.withValues(alpha: .09)
              : DashboardColors.of(context).tone,
          shape: AppShape.md,
          side: active ? BorderSide(color: ink) : BorderSide.none,
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
          minimum: const BoxConstraints(minHeight: 60),
          selected: active,
          onPressed: () {
            if (!active) {
              ref
                  .read(horizonTakeoverProvider.notifier)
                  .set(tun: true, value: tun);
            }
          },
          child: Row(
            spacing: 8,
            children: [
              if (icon)
                GlyphIcon(
                  tun ? AppGlyphs.devices : AppGlyphs.shuffle,
                  size: 18,
                  color: ink,
                ),
              Expanded(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      zh
                          ? (tun ? '整机接管' : '仅兼容应用')
                          : (tun ? 'Entire device' : 'Supported apps'),
                      style: AppTextStyle.callout
                          .of(context, emphasized: true)
                          .copyWith(color: ink),
                    ),
                    Text(
                      tun
                          ? selected == null
                                ? (zh ? '未授权 · 重试' : 'Denied · Retry')
                                : (zh ? '虚拟网卡 · TUN' : 'TUN adapter')
                          : (zh ? '系统代理' : 'System proxy'),
                      style: AppTextStyle.footnote
                          .of(context)
                          .copyWith(
                            color: active ? ink : colors.onSurfaceVariant,
                          ),
                    ),
                  ],
                ),
              ),
              if (active)
                GlyphIcon(AppGlyphs.checkCircle, size: 18, color: ink)
              else
                Container(
                  width: 17,
                  height: 17,
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    border: Border.all(color: colors.outline),
                  ),
                ),
            ],
          ),
        ),
      );
    }

    return DashboardCard(
      padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 16),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        spacing: 14,
        children: [
          DashboardCardHeader(
            glyph: AppGlyphs.vpn,
            title: title,
            trailing: [
              DashboardIconButton(
                glyph: AppGlyphs.info,
                tooltip: zh ? '了解接管范围' : 'About traffic capture',
                onPressed: () => dialogs.showAlert(
                  title: title,
                  message: TextSpan(
                    text: zh
                        ? '整机接管通过虚拟网卡（TUN）处理流量，需要系统授权，适合游戏等不读取系统代理的应用。\n\n仅兼容应用使用系统代理。未遵循系统代理设置的应用可能直接联网。'
                        : 'Device-wide capture uses a virtual network adapter (TUN) and may need permission. It also covers apps that ignore the system proxy.\n\nWith the system proxy, apps that ignore proxy settings may connect directly.',
                  ),
                ),
              ),
            ],
          ),
          LayoutBuilder(
            builder: (context, box) {
              final width =
                  box.maxWidth / MediaQuery.textScalerOf(context).scale(1);
              if (width < (zh ? 280 : 340)) {
                return Column(
                  spacing: 8,
                  children: [option(true, true), option(false, true)],
                );
              }
              return Row(
                spacing: 10,
                children: [
                  for (final tun in [true, false])
                    Expanded(child: option(tun, width >= (zh ? 350 : 410))),
                ],
              );
            },
          ),
        ],
      ),
    );
  }
}
