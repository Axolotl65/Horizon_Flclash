import 'package:fl_clash/common/common.dart';
import 'package:fl_clash/enum/enum.dart';
import 'package:fl_clash/models/models.dart';
import 'package:fl_clash/providers/providers.dart';
import 'package:fl_clash/ui/icons/icons.dart';
import 'package:fl_clash/views/dashboard/widgets/card.dart';
import 'package:fl_clash/views/dashboard/widgets/profile_detail.dart';
import 'package:fl_clash/widgets/widgets.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'managed_surface.dart';
import 'profile_integrity.dart';
import 'routing_strings.dart';
import 'routing_tree_models.dart';
import 'state.dart';
import 'subscription_sync.dart';

class RouteShortcut extends Notifier<(int, String?)> {
  @override
  (int, String?) build() {
    ref.watch(myPlanSessionProvider);
    return (0, null);
  }

  void open(String? scene) {
    state = (state.$1 + 1, scene);
    ref.read(currentPageLabelProvider.notifier).toPage(PageLabel.myPlan);
  }
}

final routeShortcutProvider = NotifierProvider<RouteShortcut, (int, String?)>(
  RouteShortcut.new,
);

String routePartLabel(MyPlanRoutingTree tree, RouteFields part) {
  final id = part['id'];
  return switch (part['kind']) {
    'auto' => '自动',
    'direct' => '入口直出',
    'warp' => 'WARP',
    'managed' =>
      tree.nodeOptions.where((node) => node.nodeId == id).firstOrNull?.name ??
          '不可用',
    'external' =>
      tree.externalNodes.where((node) => node.id == id).firstOrNull?.name ??
          '不可用',
    _ => '待确认',
  };
}

String routeSummary(MyPlanRoutingTree tree, String scene) {
  final choice = tree.preferences?.resolved[scene];
  if (choice == null) {
    final route = tree.sceneOf(scene);
    if (scene != 'Default' && route.action != 'custom') {
      return switch (route.action) {
        'direct' => '直连',
        'reject' => '拦截',
        _ => '跟随默认',
      };
    }
    return (scene == 'Default'
                ? tree.defaultOutbound
                : tree.outboundById(route.outboundId))
            ?.name ??
        '待确认';
  }
  final intent = tree.preferences?.overrides[scene];
  if (scene != 'Default' &&
      choice['action'] == 'custom' &&
      intent?['exit'] == null &&
      intent?['entry'] == null) {
    if (choice['source'] == 'default') return '跟随默认';
    if (choice['source'] == 'recommendation' && intent?['source'] == null) {
      return '跟随推荐';
    }
  }
  return switch (choice['action']) {
    'direct' => '直连',
    'reject' => '拦截',
    _ => routePartLabel(
      tree,
      routeFields(choice[scene == 'Default' ? 'entry' : 'exit']),
    ),
  };
}

class ManagedDashboardCard extends ConsumerWidget {
  const ManagedDashboardCard(this.item, {super.key, this.compact = false});
  final DashboardWidget item;
  final bool compact;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final profile = ref.watch(currentProfileProvider);
    if (profile == null) return const SizedBox.shrink();
    final owner = ref.watch(horizonOwnershipProvider(profile));
    final session = owner == HorizonOwnership.current
        ? ref.watch(myPlanSessionProvider)
        : null;
    final tree = session == null
        ? null
        : ref.watch(myPlanRoutingTreeProvider(session)).value;
    final mode = ref.watch(effectiveOutboundModeProvider);
    final rule = mode == Mode.rule;
    final colors = context.colorScheme;
    final heading = AppTextStyle.subheadline.of(context, emphasized: true);
    final note = AppTextStyle.footnote
        .of(context)
        .toTabular
        .copyWith(color: colors.onSurfaceVariant);
    final shortcuts = ref.read(routeShortcutProvider.notifier);
    Widget line(String title, String detail, {bool active = false}) => Row(
      spacing: 8,
      mainAxisAlignment: MainAxisAlignment.spaceBetween,
      children: [
        Expanded(
          child: Text(
            title,
            style: heading,
            maxLines: rule ? 1 : 2,
            overflow: TextOverflow.ellipsis,
          ),
        ),
        if (detail.isNotEmpty)
          ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 128),
            child: Text(
              detail,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: active ? heading.copyWith(color: colors.primary) : note,
            ),
          ),
        GlyphIcon(
          AppGlyphs.chevronForward,
          size: 14,
          color: colors.onSurfaceVariant,
        ),
      ],
    );
    if (item == DashboardWidget.outboundMode) {
      return DashboardCard(
        onTap: rule
            ? () => shortcuts.open(session == null ? null : 'Default')
            : () =>
                  ref.read(setupActionProvider.notifier).changeMode(Mode.rule),
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
        child: ConstrainedBox(
          constraints: const BoxConstraints(minHeight: 48),
          child: Center(
            child: line(
              rule
                  ? '默认线路'
                  : mode == Mode.global
                  ? '全局 · 国内流量也走代理'
                  : '直连模式',
              !rule
                  ? '恢复分流'
                  : tree == null
                  ? '查看'
                  : routeSummary(tree, 'Default'),
              active: true,
            ),
          ),
        ),
      );
    }
    if (item == DashboardWidget.profiles) {
      final usage = session == null
          ? null
          : ref.watch(myPlanDashboardProvider(session)).value?.usage;
      final quota = usage?.periodQuotaBillableBytes;
      final integrity = ref.watch(
        myPlanProfileIntegrityProvider((
          profile: profile,
          remoteUpdatedAt: tree?.updatedAt,
          isZh: true,
        )),
      );
      final report = integrity.value;
      final outcome = ref.watch(myPlanSubscriptionSyncProvider);
      final applied = ref.watch(myPlanAppliedSubscriptionProvider);
      final baseline = report?.baseline;
      final label = switch (session) {
        null => '需登录所属账号',
        _ when integrity.hasError => '校验失败',
        _ when report?.isModified == true => '保留本机修改',
        _ when report?.isOutdated == true => '待同步',
        _
            when report == null ||
                ref.watch(loadingProvider(LoadingTag.proxies)) =>
          '应用中',
        _
            when baseline == null ||
                baseline.accountKey != myPlanAccountKey(session) ||
                baseline.url != profile.url ||
                baseline.downloadedVersion.isEmpty ||
                baseline.yamlSha256 != report.currentYamlSha256 =>
          '版本待确认',
        _
            when outcome?.success == false &&
                outcome?.input.accountKey == baseline.accountKey &&
                outcome?.input.profileId == profile.id &&
                outcome?.input.downloadedVersion ==
                    baseline.downloadedVersion =>
          '应用失败',
        _ when applied?.version != baseline.downloadedVersion => '待应用',
        _ when !ref.watch(isStartProvider) || ref.watch(suspendProvider) =>
          '已应用 · 已暂停',
        _ => '已应用',
      };
      return DashboardCard(
        onTap: () => showProfilesSheet(context),
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          mainAxisSize: MainAxisSize.min,
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          spacing: 6,
          children: [
            line('配置', ''),
            Text(
              profile.realLabel,
              style: heading,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
            Text(
              label,
              style: note,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
            if (quota != null && quota > 0) ...[
              Text(
                '剩余 ${(quota - usage!.periodUsedBillableBytes).clamp(0, quota).traffic.show}',
                style: note,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
              LinearProgressIndicator(
                value: (usage.periodUsedBillableBytes / quota).clamp(0.0, 1.0),
              ),
            ],
          ],
        ),
      );
    }
    final scenes = ['YouTube', 'Media', 'CDN', 'AdBlock'].where(
      (key) =>
          tree?.preferences?.resolved.containsKey(key) ??
          tree?.scenes.containsKey(key) ??
          false,
    );
    return DashboardCard(
      onTap: compact ? () => shortcuts.open(null) : null,
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
      child: LayoutBuilder(
        builder: (context, constraints) {
          final count = constraints.hasBoundedHeight
              ? ((constraints.maxHeight - 44) / 44).floor().clamp(0, 4)
              : 4;
          return Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              PressSurface(
                fill: const Color(0x00000000),
                shape: const RoundedRectangleBorder(),
                minimum: const BoxConstraints(minHeight: 44),
                onPressed: () => shortcuts.open(null),
                child: line('场景分流', '查看全部', active: true),
              ),
              if (!rule || scenes.isEmpty || compact)
                Text(
                  !rule
                      ? '分流暂停'
                      : scenes.isEmpty
                      ? '暂无可用场景'
                      : scenes
                            .take(2)
                            .map((id) => formatMyPlanSceneLabel(id, isZh: true))
                            .join(' · '),
                  style: note,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                )
              else
                for (final id in scenes.take(count))
                  PressSurface(
                    key: Key('dashboard_scene_$id'),
                    fill: const Color(0x00000000),
                    shape: const RoundedRectangleBorder(),
                    minimum: const BoxConstraints(minHeight: 44),
                    onPressed: () => shortcuts.open(id),
                    child: line(
                      formatMyPlanSceneLabel(id, isZh: true),
                      routeSummary(tree!, id),
                    ),
                  ),
            ],
          );
        },
      ),
    );
  }
}
