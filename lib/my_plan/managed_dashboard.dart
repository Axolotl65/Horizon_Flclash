import 'package:fl_clash/common/common.dart';
import 'package:fl_clash/enum/enum.dart';
import 'package:fl_clash/models/models.dart';
import 'package:fl_clash/providers/providers.dart';
import 'package:fl_clash/ui/icons/icons.dart';
import 'package:fl_clash/ui/ui.dart';
import 'package:fl_clash/views/dashboard/widgets/card.dart';
import 'package:fl_clash/views/dashboard/layout.dart';
import 'package:fl_clash/widgets/widgets.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'cf_selection.dart';
import 'connect_entry.dart';
import 'managed_surface.dart';
import 'profile_integrity.dart';
import 'routing_strings.dart';
import 'routing_tree_models.dart';
import 'state.dart';
import 'subscription_sync.dart';

String routePartLabel(
  MyPlanRoutingTree tree,
  RouteFields part, {
  bool zh = true,
}) {
  final id = part['id'];
  return switch (part['kind']) {
    'auto' => zh ? '自动' : 'Auto',
    'direct' => zh ? '入口直出' : 'Direct from entry',
    'warp' => 'WARP',
    'managed' =>
      tree.nodeOptions.where((node) => node.nodeId == id).firstOrNull?.name ??
          (zh ? '不可用' : 'Unavailable'),
    'external' =>
      tree.externalNodes.where((node) => node.id == id).firstOrNull?.name ??
          (zh ? '不可用' : 'Unavailable'),
    _ => zh ? '待确认' : 'Unconfirmed',
  };
}

String basicRouteSummary(
  MyPlanRoutingTree tree,
  String scene,
  RouteFields choice,
  RouteFields? intent, {
  required bool zh,
}) {
  if (choice['action'] == 'direct') return zh ? '本机直连' : 'Local direct';
  if (choice['action'] == 'reject') return zh ? '拦截' : 'Block';
  final exit = routeFields(choice['exit']);
  final selected = routeFields(intent?['exit']);
  if (selected['kind'] == 'managed' &&
      (selected['id'] != exit['id'] ||
          !tree.preferences!.permits(scene, 'exit', selected['id']))) {
    return zh ? '指定出口不可用' : 'Selected exit unavailable';
  }
  if (exit['kind'] == 'managed' || exit['kind'] == 'external') {
    return routePartLabel(tree, exit, zh: zh);
  }
  if (selected['kind'] == 'direct') return zh ? '线路直出' : 'Route exit';
  if (exit['kind'] == 'warp') return 'WARP';
  if (intent?['source'] == 'recommendation') {
    final recommendation = tree.preferences!.recommendations
        .where((r) => r['id'] == intent?['source_id'])
        .firstOrNull;
    if (recommendation?['name'] case final String name) return name;
  }
  if (scene != 'Default' && choice['source'] == 'default') {
    return zh ? '跟随默认' : 'Follow default';
  }
  return zh ? '跟随推荐' : 'Recommended';
}

String routeSummary(
  MyPlanRoutingTree tree,
  String scene, {
  required bool zh,
  required bool advanced,
}) {
  final choice = tree.preferences?.resolved[scene];
  if (choice == null) return zh ? '待确认' : 'Unconfirmed';
  final intent = tree.preferences?.overrides[scene];
  if (!advanced) return basicRouteSummary(tree, scene, choice, intent, zh: zh);
  if (scene != 'Default' &&
      choice['action'] == 'custom' &&
      intent?['exit'] == null &&
      intent?['entry'] == null) {
    if (choice['source'] == 'default') return zh ? '跟随默认' : 'Default';
    if (choice['source'] == 'recommendation' && intent?['source'] == null) {
      return zh ? '跟随推荐' : 'Recommended';
    }
  }
  return switch (choice['action']) {
    'direct' => zh ? '直连' : 'Direct',
    'reject' => zh ? '拦截' : 'Block',
    _ => routePartLabel(
      tree,
      routeFields(choice[scene == 'Default' ? 'entry' : 'exit']),
      zh: zh,
    ),
  };
}

class ManagedSubscriptionCard extends ConsumerWidget {
  const ManagedSubscriptionCard({super.key});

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
    final strings = myPlanRoutingStrings(context);
    final zh = strings.isZh;
    final l = context.appLocalizations;
    final usage = session == null
        ? null
        : ref.watch(myPlanDashboardProvider(session)).value?.usage;
    final quota = usage?.periodQuotaBillableBytes;
    final used = usage?.periodUsedBillableBytes;
    final integrity = session == null
        ? null
        : ref.watch(
            myPlanProfileIntegrityProvider((
              profile: profile,
              remoteUpdatedAt: tree?.updatedAt,
              isZh: zh,
            )),
          );
    final report = integrity?.value;
    final outcome = ref.watch(myPlanSubscriptionSyncProvider);
    final applied = ref.watch(myPlanAppliedSubscriptionProvider);
    final baseline = report?.baseline;
    final label = switch (session) {
      null => zh ? '需要重新授权' : 'Reauthorization required',
      _ when integrity?.hasError == true => zh ? '校验失败' : 'Verification failed',
      _ when report?.isModified == true => zh ? '保留本机修改' : 'Local changes kept',
      _ when report?.isOutdated == true => zh ? '待同步' : 'Sync pending',
      _ when report == null || ref.watch(loadingProvider(LoadingTag.proxies)) =>
        zh ? '正在核对' : 'Checking',
      _
          when baseline == null ||
              baseline.accountKey != myPlanAccountKey(session) ||
              baseline.url != profile.url ||
              baseline.downloadedVersion.isEmpty ||
              baseline.yamlSha256 != report.currentYamlSha256 =>
        zh ? '版本待确认' : 'Version unconfirmed',
      _
          when outcome?.success == false &&
              outcome?.input.accountKey == baseline.accountKey &&
              outcome?.input.profileId == profile.id &&
              outcome?.input.downloadedVersion == baseline.downloadedVersion =>
        zh ? '应用失败' : 'Apply failed',
      _ when applied?.version != baseline.downloadedVersion =>
        zh ? '待应用' : 'Apply pending',
      _ => zh ? '已应用' : 'Applied',
    };
    final devicePlan =
        session?.grant != null &&
            baseline?.accountKey == myPlanAccountKey(session!) &&
            baseline?.url == profile.url &&
            baseline?.yamlSha256 == report?.currentYamlSha256
        ? baseline?.devicePlan
        : null;

    final title = session == null
        ? (zh ? '重新连接订阅服务' : 'Reconnect subscription service')
        : (zh ? '我的订阅' : 'My subscription');
    final desktop = DashboardDensityScope.of(context).isDesktop;
    final details = [
      label,
      if (devicePlan != null && !DashboardDensityScope.of(context).isCompact)
        devicePlanLabel(devicePlan, zh),
    ].join(' · ');
    final amount = used == null
        ? null
        : quota != null && quota > 0
        ? '${zh ? "剩余" : "Remaining"} ${(quota - used).clamp(0, quota).traffic.show}'
        : '${l.usedTraffic} ${used.traffic.show}';
    final caption = AppTextStyle.footnote.of(context).toLighter.toTabular;
    final status = Text(
      details,
      style: caption,
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
    );
    return DashboardCard(
      padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 12),
      semanticLabel: title,
      onTap: session == null
          ? () => openSubscriptionService(context, ref)
          : () => ref
                .read(currentPageLabelProvider.notifier)
                .toPage(PageLabel.myPlan),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        mainAxisAlignment: MainAxisAlignment.center,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        spacing: 4,
        children: [
          Row(
            spacing: 8,
            children: [
              const GlyphIcon(AppGlyphs.account, size: 18),
              if (desktop && session != null) ...[
                Text(
                  title,
                  style: AppTextStyle.body.of(context, emphasized: true),
                ),
                Expanded(child: status),
              ] else
                Expanded(
                  child: Text(
                    title,
                    style: AppTextStyle.body.of(context, emphasized: true),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
              if (amount != null) Text(amount, style: caption),
              const GlyphIcon(AppGlyphs.chevronForward, size: 18),
            ],
          ),
          if (!desktop && session != null)
            Padding(
              padding: const EdgeInsetsDirectional.only(start: 26),
              child: status,
            ),
        ],
      ),
    );
  }
}

class ManagedRoutesCard extends ConsumerWidget {
  const ManagedRoutesCard({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final profile = ref.watch(currentProfileProvider);
    if (profile == null) return const SizedBox.shrink();
    final owner = ref.watch(horizonOwnershipProvider(profile));
    final session = owner == HorizonOwnership.current
        ? ref.watch(myPlanSessionProvider)
        : null;
    final mode = ref.watch(effectiveOutboundModeProvider);
    final tree = session == null
        ? null
        : ref.watch(myPlanRoutingTreeProvider(session)).value;
    final strings = myPlanRoutingStrings(context);
    final zh = strings.isZh;
    final l = context.appLocalizations;
    final advanced = session != null && ref.watch(horizonAdvancedProvider);
    final activity = !advanced ? null : ref.watch(cfActivityProvider);
    final meta = !advanced
        ? null
        : ref
              .watch(
                myPlanCfHeaderMetaProvider((
                  profileId: profile.id,
                  url: profile.url,
                )),
              )
              .value;

    final title = strings.routingTreeTitle;
    final caption = AppTextStyle.footnote.of(context).toLighter.toTabular;
    final canOptimize = meta != null && meta.mode != 'off';
    Widget line(String name, String value, {Key? key, VoidCallback? onTap}) {
      final row = Row(
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        spacing: 10,
        children: [
          Flexible(
            child: Text(
              name,
              style: AppTextStyle.body.of(context),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
          ),
          Flexible(
            child: Text(
              value,
              textAlign: TextAlign.end,
              style: caption,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
          ),
          if (onTap != null)
            const GlyphIcon(AppGlyphs.chevronForward, size: 16),
        ],
      );
      if (onTap == null) {
        return Padding(
          key: key,
          padding: const EdgeInsets.symmetric(vertical: 4),
          child: row,
        );
      }
      return TextButton(key: key, onPressed: onTap, child: row);
    }

    return DashboardCard(
      padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 12),
      child: LayoutBuilder(
        builder: (context, box) {
          final compact =
              box.maxHeight < 140 * MediaQuery.textScalerOf(context).scale(1);
          final rows = Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              DashboardCardHeader(glyph: AppGlyphs.split, title: title),
              if (mode != Mode.rule)
                line(
                  mode == Mode.global
                      ? (zh ? '全局（保留保护规则）' : 'Protected global')
                      : l.direct,
                  zh ? '恢复分流' : 'Restore routing',
                  onTap: () => ref
                      .read(setupActionProvider.notifier)
                      .changeMode(Mode.rule),
                )
              else if (session == null)
                line(l.rule, zh ? '需授权查看线路' : 'Authorization required')
              else
                for (final id in [
                  'Default',
                  if (advanced &&
                      !compact &&
                      tree?.preferences?.resolved.containsKey('Final') == true)
                    'Final',
                  if (!compact) ...['YouTube', 'Media', 'CDN', 'AdBlock'],
                ])
                  if (id == 'Default' ||
                      (tree?.preferences?.editable(id) ?? false))
                    line(
                      id == 'Default'
                          ? (zh ? '默认线路' : 'Default route')
                          : formatMyPlanSceneLabel(id, isZh: zh),
                      tree == null
                          ? '—'
                          : routeSummary(tree, id, zh: zh, advanced: advanced),
                      key: Key('dashboard_scene_$id'),
                    ),
              if (advanced)
                line(
                  zh ? '最近优选' : 'Latest selection',
                  activity == null
                      ? (zh ? '暂无记录' : 'No history')
                      : activity.message,
                  onTap: !canOptimize
                      ? null
                      : () => openCfOptimizer(
                          context,
                          profile: profile,
                          advanced: ref.read(horizonAdvancedProvider),
                          customCidrs: meta.customCidrs,
                          quick: true,
                        ),
                ),
            ],
          );
          return box.hasBoundedHeight
              ? SingleChildScrollView(child: rows)
              : rows;
        },
      ),
    );
  }
}
