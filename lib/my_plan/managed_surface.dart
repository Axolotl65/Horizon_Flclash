import 'package:fl_clash/my_plan/profile_integrity.dart';
import 'package:fl_clash/models/models.dart';
import 'package:fl_clash/common/provider_reader.dart';
import 'package:fl_clash/common/window.dart';
import 'package:fl_clash/enum/enum.dart';
import 'package:fl_clash/providers/providers.dart';
import 'package:fl_clash/ui/icons/icons.dart';
import 'package:fl_clash/ui/ui.dart';
import 'package:fl_clash/widgets/widgets.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter/foundation.dart' show compute;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:rust_api/tray.dart';

import 'cf_optimizer.dart';
import 'connect_access.dart';
import 'connect_protocol.dart';
import 'device_trust.dart';
import 'state.dart';
import 'subscription_sync.dart';

bool isHorizonManagedProfile({
  required int? profileId,
  required String? profileUrl,
  required String? sessionServerHost,
  required Set<int> managedProfileIds,
  required int? appliedProfileId,
  required bool hasHorizonCfHeader,
}) {
  if (profileId == null) return false;
  if (managedProfileIds.contains(profileId)) return true;
  if (appliedProfileId != null && appliedProfileId == profileId) return true;
  if (hasHorizonCfHeader) return true;
  final rawUrl = profileUrl?.trim() ?? '';
  final host = sessionServerHost?.trim().toLowerCase() ?? '';
  if (rawUrl.isNotEmpty && host.isNotEmpty) {
    final parsed = Uri.tryParse(rawUrl);
    if (parsed != null &&
        parsed.host.toLowerCase() == host &&
        parsed.path.contains('/sub/')) {
      return true;
    }
  }
  return false;
}

enum HorizonOwnership { ordinary, unverified, bound, current }

HorizonOwnership horizonOwnership({
  required Profile profile,
  required MyPlanProfileBaseline? baseline,
  required String? account,
  required String? subscription,
  required bool hint,
}) {
  if (baseline != null &&
      baseline.profileId == profile.id &&
      baseline.url == profile.url &&
      baseline.accountKey.isNotEmpty) {
    return baseline.accountKey == account
        ? HorizonOwnership.current
        : HorizonOwnership.bound;
  }
  if (profile.url.isEmpty) return HorizonOwnership.ordinary;
  if (account != null &&
      profile.url == subscription &&
      (baseline == null ||
          baseline.accountKey.isEmpty ||
          baseline.accountKey == account)) {
    return HorizonOwnership.current;
  }
  return hint || baseline?.url == profile.url
      ? HorizonOwnership.unverified
      : HorizonOwnership.ordinary;
}

final horizonOwnershipProvider = Provider.autoDispose
    .family<HorizonOwnership, Profile>((ref, profile) {
      ref.watch(myPlanProfileIntegrityTickProvider);
      final session = ref.watch(myPlanSessionProvider);
      final store = ref.watch(myPlanProfileIntegrityStoreProvider);
      final url = ref.watch(myPlanSubscriptionSourceProvider);
      return horizonOwnership(
        profile: profile,
        baseline: store.cached(profile.id),
        account: session == null ? null : myPlanAccountKey(session),
        subscription: url?.toString(),
        hint: isHorizonManagedProfile(
          profileId: profile.id,
          profileUrl: profile.url,
          sessionServerHost: session?.server.host,
          managedProfileIds:
              MyPlanDeviceTrustStore.instance.cachedManagedProfileIds,
          appliedProfileId: ref
              .watch(myPlanAppliedSubscriptionProvider)
              ?.profileId,
          hasHorizonCfHeader:
              MyPlanCfHeaderCache.instance.getMemoryByProfileId(profile.id) !=
              null,
        ),
      );
    });

// 旧版本可能已缓存零节点的设备订阅。切换前仍保留当前可用配置。
Future<String?> deviceSelectionError(WidgetRef ref, Profile profile) async {
  final grant = ref.read(myPlanSessionProvider)?.grant;
  if (grant == null || grant.profileUrl != profile.url) return null;
  final bytes = await ref.read(myPlanProfileBytesReaderProvider)(profile);
  if (bytes == null) return '未找到设备配置，请先同步';
  try {
    await compute(validateConnectedProfile, (bytes, grant.issuer));
  } on ConnectException catch (error) {
    if (error.code != 'nodes_pending') rethrow;
    return '设备配置没有可用节点，请先同步';
  } on FormatException {
    return '设备配置无效，请先同步';
  }
  return null;
}

final myPlanManagedActiveProvider = Provider<bool>((ref) {
  if (ref.watch(safeModeProvider) ||
      ref.watch(currentProfileIdProvider) == null) {
    return false;
  }
  final profile = ref.watch(currentProfileProvider);
  return profile != null &&
      switch (ref.watch(horizonOwnershipProvider(profile))) {
        HorizonOwnership.current || HorizonOwnership.bound => true,
        _ => false,
      };
});

final horizonWorkspaceProvider = Provider<bool>((ref) {
  if (!ref.watch(myPlanManagedActiveProvider)) return false;
  final profile = ref.watch(currentProfileProvider)!;
  return ref.watch(myPlanSessionProvider)?.grant?.profileUrl == profile.url &&
      ref.watch(horizonOwnershipProvider(profile)) == HorizonOwnership.current;
});

final horizonAdvancedProvider = Provider<bool>((ref) {
  if (!ref.watch(myPlanManagedActiveProvider)) return false;
  final session = ref.watch(myPlanSessionProvider);
  final profile = ref.watch(currentProfileProvider)!;
  if (session == null ||
      ref.watch(horizonOwnershipProvider(profile)) !=
          HorizonOwnership.current) {
    return false;
  }
  if (session.grant case final grant?) {
    // A device can be rebound without changing its profile URL or YAML.
    ref.watch(myPlanProfileIntegrityTickProvider);
    final baseline = ref
        .watch(myPlanProfileIntegrityStoreProvider)
        .cached(profile.id);
    return grant.profileUrl == profile.url &&
        baseline?.profileId == profile.id &&
        baseline?.url == profile.url &&
        baseline?.accountKey == myPlanAccountKey(session) &&
        baseline?.devicePlan?.mode == 'advanced';
  }
  final localMode = ref.watch(myPlanLocalWorkspaceModeProvider);
  return (localMode ??
          ref.watch(myPlanPreferencesProvider(session)).value?.workspaceMode) ==
      'advanced';
});

// Temporary per selection. The upstream preference always belongs to ordinary profiles.
class _ManagedMode extends Notifier<Mode> {
  @override
  Mode build() {
    ref.watch(currentProfileProvider.select((p) => (p?.id, p?.url)));
    ref.watch(myPlanManagedActiveProvider);
    if (ref.watch(myPlanSessionProvider.select((s) => s?.grant)) != null) {
      ref.watch(horizonAdvancedProvider);
    }
    return Mode.rule;
  }

  void select(Mode mode) => state = mode;
}

final horizonModeProvider = NotifierProvider<_ManagedMode, Mode>(
  _ManagedMode.new,
);
final effectiveOutboundModeProvider = Provider<Mode>(
  (ref) => ref.watch(myPlanManagedActiveProvider)
      ? ref.watch(horizonModeProvider)
      : ref.watch(patchClashConfigProvider.select((state) => state.mode)),
);

// An explicit MATCH override is compiled as one member of Final.
// The ordinary default and protected global mode keep their PROXY group.
final ruleCatchAllGroupProvider = Provider<String>((ref) {
  final group = ref.watch(
    groupsProvider.select((groups) => groups.getGroup('Final')),
  );
  return group?.all.length == 1 ? 'Final' : 'PROXY';
});

List<TrayMenuItem> buildMyPlanTrayGroupMenu({required ProviderReader read}) {
  return [
    TrayMenuAction(
      label: '进入 Horizon 配置',
      onSelected: () {
        window?.show();
        read(currentPageLabelProvider.notifier).toPage(PageLabel.myPlan);
      },
    ),
    const TrayMenuSeparator(),
  ];
}

class MyPlanManagedProxiesPlaceholder extends ConsumerWidget {
  const MyPlanManagedProxiesPlaceholder({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final cs = context.colorScheme;
    final mode = ref.watch(effectiveOutboundModeProvider);
    final group = switch (mode) {
      Mode.rule => ref.watch(ruleCatchAllGroupProvider),
      Mode.global => 'PROXY',
      Mode.direct => null,
    };
    final routeName = group == null || !ref.watch(horizonAdvancedProvider)
        ? null
        : ref.watch(realSelectedProxyStateProvider(group)).proxyName;
    final modeLabel = switch (mode) {
      Mode.rule => '规则模式',
      Mode.global => '全局模式',
      Mode.direct => '直连模式',
    };
    final subtitle = (routeName != null && routeName.isNotEmpty)
        ? '$modeLabel · $routeName'
        : modeLabel;

    return Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 420),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              GlyphIcon(AppGlyphs.cloudSync, size: 36, color: cs.primary),
              const SizedBox(height: 12),
              Text(
                '正在使用 Horizon 托管代理',
                key: const Key('my_plan_managed_proxies_title'),
                textAlign: TextAlign.center,
                style: AppTextStyle.title3.of(context, emphasized: true),
              ),
              const SizedBox(height: 6),
              Text(
                subtitle,
                key: const Key('my_plan_managed_proxies_subtitle'),
                textAlign: TextAlign.center,
                style: AppTextStyle.footnote
                    .of(context)
                    .toTabular
                    .copyWith(color: cs.onSurfaceVariant),
              ),
              const SizedBox(height: 18),
              TonalButton(
                key: const Key('my_plan_open_horizon_from_proxies_btn'),
                size: TonalButtonSize.bar,
                glyph: AppGlyphs.sliders,
                label: '前往 Horizon 配置',
                onPressed: () {
                  ref
                      .read(currentPageLabelProvider.notifier)
                      .toPage(PageLabel.myPlan);
                },
              ),
            ],
          ),
        ),
      ),
    );
  }
}
