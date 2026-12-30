import 'package:fl_clash/common/common.dart';
import 'package:fl_clash/enum/enum.dart';
import 'package:fl_clash/providers/providers.dart';
import 'package:fl_clash/ui/icons/icons.dart';
import 'package:fl_clash/ui/ui.dart';
import 'package:fl_clash/views/dashboard/widgets/card.dart';
import 'package:fl_clash/views/dashboard/layout.dart';
import 'package:fl_clash/widgets/widgets.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:fl_clash/views/dashboard/widgets/widgets.dart';
import 'package:fl_clash/views/dashboard/style.dart';
import 'package:prism_ui/shapes/shapes.dart';

import 'models.dart';
import 'route_focus.dart';
import 'route_measurements.dart';
import 'traffic_breakdown_sheet.dart';
import 'cf_selection.dart';
import 'connect_entry.dart';
import 'managed_surface.dart';
import 'forms.dart';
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

    final dashboard = session == null
        ? null
        : ref.watch(myPlanDashboardProvider(session)).value;
    final usage = dashboard?.usage;
    final quota =
        usage?.periodQuotaBillableBytes ?? session?.plan?.periodQuotaBytes;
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
      null => zh ? '在服务网页点击「打开 FlClash」' : 'Choose Open FlClash on the website',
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
      _ => null,
    };
    final title = session == null
        ? (zh ? '未登录' : 'Signed out')
        : (zh ? '我的订阅' : 'My subscription');
    final limited = quota != null && quota > 0;
    final progress = limited && used != null
        ? (used / quota).clamp(0.0, 1.0)
        : 0.0;
    final amount = used == null
        ? title
        : limited
        ? '${zh ? "剩余" : "Remaining"} ${dashboardTraffic((quota - used).clamp(0, quota))}'
        : '${zh ? "已用" : "Used"} ${dashboardTraffic(used)}';
    final detail = used == null
        ? null
        : limited
        ? '${zh ? "已用" : "Used"} ${dashboardTraffic(used)} / ${dashboardTraffic(quota)}'
        : quota == null
        ? (zh ? '未配置额度' : 'Quota unknown')
        : (zh ? '不限量' : 'Unlimited');
    final caption = DashboardText.label(context);
    return DashboardCard(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
      semanticLabel: title,
      onTap: session == null
          ? () => openSubscriptionService(context, ref)
          : dashboard == null
          ? () => openPlanRoute(ref)
          : () => showFormSheet<void>(
              context: context,
              builder: (_) => MyPlanTrafficBreakdownSheet(
                session: session,
                usage: dashboard.usage,
                plan: session.plan,
                nodes: dashboard.nodes,
              ),
            ),
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        spacing: 6,
        children: [
          Row(
            spacing: 5,
            children: [
              const GlyphIcon(AppGlyphs.dataUsage, size: 16),
              Expanded(
                child: FittedBox(
                  fit: BoxFit.scaleDown,
                  alignment: Alignment.centerLeft,
                  child: Text(amount, style: DashboardText.rowTitle(context)),
                ),
              ),
              if (detail != null)
                Expanded(
                  child: FittedBox(
                    alignment: Alignment.centerRight,
                    fit: BoxFit.scaleDown,
                    child: Text(detail, style: caption),
                  ),
                ),
              const GlyphIcon(AppGlyphs.chevronForward, size: 14),
            ],
          ),
          if (limited && used != null)
            ClipRRect(
              borderRadius: BorderRadius.circular(8),
              child: LinearProgressIndicator(
                key: const Key('dashboard_usage_progress'),
                value: progress,
                minHeight: 5,
                backgroundColor: SurfaceLevel.block.colorOf(
                  context.colorScheme,
                ),
              ),
            ),
          if (label != null)
            Text(
              label,
              style: caption,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
            ),
        ],
      ),
    );
  }
}

class ManagedDashboard extends ConsumerWidget {
  const ManagedDashboard({
    super.key,
    required this.platform,
    required this.controller,
  });
  final SupportPlatform platform;
  final ScrollController controller;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final profile = ref.watch(currentProfileProvider);
    if (profile == null) return const SizedBox.shrink();
    final session =
        ref.watch(horizonOwnershipProvider(profile)) == HorizonOwnership.current
        ? ref.watch(myPlanSessionProvider)
        : null;
    final routes = session == null
        ? null
        : ref.watch(myPlanRoutingTreeProvider(session));
    final account = session == null
        ? null
        : ref.watch(myPlanDashboardProvider(session));
    final dashboard = account?.value;
    final tree = routes?.value;
    final zh = myPlanRoutingStrings(context).isZh;
    final mode = ref.watch(effectiveOutboundModeProvider);
    final mapping = session == null || mode != Mode.rule
        ? null
        : ref.watch(routePathsProvider);
    final paths = mapping == null || mapping.isLoading ? null : mapping.value;
    final proxy = paths == null || paths.isEmpty
        ? null
        : ref.watch(realSelectedProxyStateProvider('PROXY')).proxyName;
    final path = paths?[proxy];
    final delay = proxy == null || path == null
        ? null
        : ref.watch(delayProvider(proxyName: proxy));
    final timeouts = <String>{};
    if (paths != null && paths.isNotEmpty && dashboard != null) {
      final entry = routeFields(
        tree?.preferences?.resolved['Default']?['entry'],
      );
      final entryId = entry['kind'] == 'managed'
          ? entry['id'] as String?
          : path?.entry;
      for (final node in dashboard.nodes.where((n) => n.isHealthy)) {
        final exit = node.role == 'egress' || !node.canActAsEntry;
        if (exit && entryId == null) continue;
        final target = exit
            ? (entry: entryId!, exit: node.nodeId)
            : (entry: node.nodeId, exit: null);
        final name = matchedRouteProxy(paths, target, proxy);
        if (name != null &&
            ref.watch(delayTestPhaseProvider(proxyName: name)) == null &&
            (ref.watch(delayProvider(proxyName: name)) ?? 0) < 0) {
          timeouts.add(node.nodeId);
        }
      }
    }
    final advanced = session != null && ref.watch(horizonAdvancedProvider);
    final activity = advanced ? ref.watch(cfActivityProvider) : null;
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
    final scale = DashboardDensityScope.scaleOf(context);
    String unavailable(bool error) => session == null
        ? (zh ? '需授权查看线路' : 'Authorization required')
        : error
        ? (zh ? '加载失败' : 'Load failed')
        : context.appLocalizations.loading;
    return LayoutBuilder(
      builder: (context, box) {
        final width = box.maxWidth / scale;
        final wide = width >= 760;
        final large = width >= 1040;
        final gap = large ? 16.0 : 12.0;
        Widget pair(Widget left, Widget right) => Row(
          spacing: gap,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Expanded(child: left),
            Expanded(child: right),
          ],
        );
        Widget section(Widget a, Widget b) => wide
            ? IntrinsicHeight(child: pair(a, b))
            : Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                spacing: gap,
                children: [a, b],
              );
        final height =
            (large
                ? 204
                : wide
                ? 182
                : 164) *
            scale;
        final hero = _DefaultRoute(
          tree: tree,
          path: path,
          delay: delay,
          mode: mode,
          missing: unavailable(routes?.hasError == true),
          authorized: session != null,
        );
        final speeds = pair(
          forSpeed(TrafficDirection.upload, wide, large),
          forSpeed(TrafficDirection.download, wide, large),
        );
        final controls =
            DashboardWidget.networkTakeover.platforms.contains(platform)
            ? pair(
                const NetworkTakeoverTile(TakeoverSwitch.systemProxy),
                const NetworkTakeoverTile(TakeoverSwitch.tun),
              )
            : const VpnTile();
        final usage = ConstrainedBox(
          constraints: BoxConstraints(minHeight: 76 * scale),
          child: const ManagedSubscriptionCard(),
        );
        Widget group(bool entry) {
          final nodes =
              (entry ? dashboard?.entries : dashboard?.exits)?.toList() ?? [];
          final title = entry
              ? (zh ? '入口节点' : 'Entry nodes')
              : (zh ? '纯出口节点' : 'Exit only');
          return DashboardCard(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                _heading(
                  context,
                  title,
                  dashboard == null
                      ? '—'
                      : '${nodes.where((n) => n.isHealthy).length}/${nodes.length} ${zh ? "在线" : "online"}',
                  !advanced
                      ? null
                      : () =>
                            openPlanRoute(ref, part: entry ? 'entry' : 'exit'),
                ),
                const SizedBox(height: 8),
                if (nodes.isEmpty)
                  Text(
                    dashboard == null
                        ? unavailable(account?.hasError == true)
                        : zh
                        ? '暂无节点'
                        : 'No nodes',
                    style: DashboardText.label(context),
                  ),
                for (int i = 0; i < nodes.length; i += wide && entry ? 2 : 1)
                  Row(
                    spacing: 16,
                    children: [
                      for (int j = i; j < i + (wide && entry ? 2 : 1); j++)
                        Expanded(
                          child: j >= nodes.length
                              ? const SizedBox.shrink()
                              : _NodeLine(
                                  node: nodes[j],
                                  large: large || !wide,
                                  timeout: timeouts.contains(nodes[j].nodeId),
                                ),
                        ),
                    ],
                  ),
              ],
            ),
          );
        }

        final prefs = tree?.preferences;
        final scenes =
            {'AI-OpenAI', 'YouTube', 'Media', ...?prefs?.resolved.keys}
                .where(
                  (id) =>
                      id != 'Default' &&
                      (advanced || id != 'Final') &&
                      prefs?.resolved.containsKey(id) == true,
                )
                .take(3);
        final sceneCard = DashboardCard(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              _heading(
                context,
                zh ? '场景分流' : 'Routing',
                advanced
                    ? (zh ? '设置分流' : 'Edit routes')
                    : (zh ? '管理员设置' : 'Managed'),
                advanced ? () => openPlanRoute(ref) : null,
              ),
              const SizedBox(height: 8),
              if (mode != Mode.rule)
                _line(
                  context,
                  mode == Mode.global
                      ? (zh ? '全局（保留保护规则）' : 'Protected global')
                      : context.appLocalizations.direct,
                  zh ? '恢复分流' : 'Restore routing',
                  () => ref
                      .read(setupActionProvider.notifier)
                      .changeMode(Mode.rule),
                )
              else if (tree == null || scenes.isEmpty)
                Text(
                  tree == null
                      ? unavailable(routes?.hasError == true)
                      : zh
                      ? '暂无场景'
                      : 'No scenes',
                  style: DashboardText.label(context),
                )
              else
                for (final id in scenes)
                  _line(
                    context,
                    formatMyPlanSceneLabel(id, isZh: zh),
                    _sceneValue(tree, id, zh, advanced),
                    advanced
                        ? () => openPlanRoute(ref, scene: id, part: 'exit')
                        : null,
                    key: Key('dashboard_scene_$id'),
                  ),
              if (advanced &&
                  (activity != null || (meta != null && meta.mode != 'off')))
                _line(
                  context,
                  zh ? '最近优选' : 'Latest selection',
                  activity?.message ?? (zh ? '暂无记录' : 'No history'),
                  meta == null || meta.mode == 'off'
                      ? null
                      : () => openCfOptimizer(
                          context,
                          profile: profile,
                          advanced: advanced,
                          customCidrs: meta.customCidrs,
                          quick: true,
                        ),
                ),
            ],
          ),
        );
        return SingleChildScrollView(
          controller: controller,
          padding: EdgeInsets.fromLTRB(
            16,
            context.contentTopPadding,
            16,
            16 + context.bottomInset,
          ),
          child: Center(
            child: ConstrainedBox(
              constraints: BoxConstraints(maxWidth: 1140 * scale),
              child: Column(
                spacing: gap,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  if (wide)
                    SizedBox(height: height, child: pair(hero, speeds))
                  else ...[
                    SizedBox(height: height, child: hero),
                    SizedBox(height: 118 * scale, child: speeds),
                  ],
                  if (wide)
                    Row(
                      spacing: gap,
                      children: [
                        Expanded(child: usage),
                        Expanded(
                          child: SizedBox(height: 76 * scale, child: controls),
                        ),
                      ],
                    )
                  else ...[
                    usage,
                    SizedBox(height: 62 * scale, child: controls),
                  ],
                  section(group(true), group(false)),
                  section(sceneCard, const ServiceStatusCard(listRows: 3)),
                ],
              ),
            ),
          ),
        );
      },
    );
  }

  Widget forSpeed(TrafficDirection direction, bool wide, bool large) =>
      SpeedCard(direction: direction, small: !wide, hidePeak: !large);
}

String _sceneValue(MyPlanRoutingTree tree, String id, bool zh, bool advanced) {
  final choice = tree.preferences!.resolved[id]!;
  final entry = routeFields(choice['entry']);
  final exit = routeFields(choice['exit']);
  if (choice['action'] == 'custom' && entry['kind'] == 'managed') {
    final name = routePartLabel(tree, entry, zh: zh);
    if (exit['kind'] == 'direct') return name;
    if (exit['kind'] == 'managed' || exit['kind'] == 'external') {
      return '$name → ${routePartLabel(tree, exit, zh: zh)}';
    }
  }
  return routeSummary(tree, id, zh: zh, advanced: advanced);
}

Widget _heading(
  BuildContext context,
  String title,
  String action,
  VoidCallback? tap,
) => PressRegion(
  onTap: tap,
  child: Row(
    spacing: 8,
    children: [
      Expanded(
        child: Text(
          title,
          style: AppTextStyle.body.of(context, emphasized: true),
        ),
      ),
      if (tap != null) ...[
        Expanded(
          child: Text(
            action,
            textAlign: TextAlign.end,
            style: AppTextStyle.footnote
                .of(context)
                .toTabular
                .copyWith(color: context.colorScheme.primary),
          ),
        ),
        GlyphIcon(
          AppGlyphs.chevronForward,
          size: 14,
          color: context.colorScheme.primary,
        ),
      ],
    ],
  ),
);

Widget _line(
  BuildContext context,
  String name,
  String value,
  VoidCallback? tap, {
  Key? key,
}) => PressRegion(
  key: key,
  onTap: tap,
  child: ConstrainedBox(
    constraints: BoxConstraints(
      minHeight:
          (DashboardDensityScope.of(context).isDesktop ? 34 : 38) *
          DashboardDensityScope.scaleOf(context),
    ),
    child: Row(
      spacing: 6,
      children: [
        Expanded(
          child: Text(
            name,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: AppTextStyle.footnote.of(context),
          ),
        ),
        Expanded(
          flex: 2,
          child: Text(
            value,
            textAlign: TextAlign.end,
            style: AppTextStyle.footnote.of(context).toLighter.toTabular,
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
          ),
        ),
        if (tap != null) const GlyphIcon(AppGlyphs.chevronForward, size: 14),
      ],
    ),
  ),
);

class _NodeLine extends StatelessWidget {
  const _NodeLine({
    required this.node,
    required this.large,
    required this.timeout,
  });
  final MyPlanNodeSummary node;
  final bool large, timeout;
  @override
  Widget build(BuildContext context) {
    final zh = myPlanRoutingStrings(context).isZh;
    final cs = context.colorScheme;
    final health = node.healthLabel(zh);
    final warning = timeout && node.isHealthy;
    final color = node.isUnavailable
        ? cs.error
        : warning || !node.isHealthy
        ? cs.warning
        : cs.success;
    return PressRegion(
      onTap: () => showFormSheet<void>(
        context: context,
        builder: (_) => MyPlanNodesSheet(nodes: [node]),
      ),
      child: SizedBox(
        height:
            (DashboardDensityScope.of(context).isDesktop ? 44 : 39) *
            DashboardDensityScope.scaleOf(context),
        child: Row(
          spacing: 6,
          children: [
            if (large) NodeCountryBadge(node: node, size: 28),
            Expanded(
              child: Text(
                node.name,
                style: AppTextStyle.footnote.of(context, emphasized: true),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
            ),
            Expanded(
              child: Text(
                '• $health${warning ? (zh ? " · 本机超时" : " · Local timeout") : ""}',
                textAlign: TextAlign.end,
                style: DashboardText.label(context, color: color),
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _DefaultRoute extends ConsumerWidget {
  const _DefaultRoute({
    required this.tree,
    required this.path,
    required this.delay,
    required this.mode,
    required this.missing,
    required this.authorized,
  });
  final MyPlanRoutingTree? tree;
  final RoutePath? path;
  final int? delay;
  final Mode mode;
  final String missing;
  final bool authorized;
  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final zh = myPlanRoutingStrings(context).isZh;
    final l = context.appLocalizations;
    final running = ref.watch(isStartProvider);
    final paused = running && ref.watch(suspendProvider);
    final uptime = running ? getTimeText(ref.watch(runTimeProvider)) : '—';
    final cs = context.colorScheme;
    final scale = DashboardDensityScope.scaleOf(context);
    final (status, tone) = paused
        ? (l.suspended, DashboardChipTone.warn)
        : running
        ? (l.running, DashboardChipTone.ok)
        : (l.notRunning, DashboardChipTone.idle);
    final data = tree;
    final choice = data?.preferences?.resolved['Default'];
    final entry = path == null
        ? routeFields(choice?['entry'])
        : {'kind': 'managed', 'id': path!.entry};
    final exit = path == null
        ? routeFields(choice?['exit'])
        : path!.exit == null
        ? {'kind': 'direct'}
        : {'kind': 'managed', 'id': path!.exit};
    final direct = exit['kind'] == 'direct';
    final name = data == null
        ? missing
        : mode == Mode.direct
        ? l.direct
        : mode == Mode.global
        ? (zh ? '全局' : 'Global')
        : choice == null ||
              choice['action'] == 'direct' ||
              choice['action'] == 'reject'
        ? routeSummary(data, 'Default', zh: zh, advanced: true)
        : routePartLabel(data, direct ? entry : exit, zh: zh);
    final via =
        data == null || mode != Mode.rule || choice?['action'] != 'custom'
        ? ''
        : direct
        ? '${choice?['entry']?['kind'] == 'auto' ? (zh ? '智能选择' : 'Auto') : (zh ? '手动指定' : 'Manual')} · ${zh ? '入口直出' : 'Direct from entry'}'
        : zh
        ? '经${routePartLabel(data, entry, zh: zh)}接入'
        : 'Via ${routePartLabel(data, entry, zh: zh)}';
    final measured = delay;
    final latency = measured == null || measured == 0
        ? '—'
        : measured < 0
        ? l.timeout
        : '$measured ms';
    Widget metric(String label, String value) => Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      spacing: 3,
      children: [
        Text(label, style: DashboardText.label(context)),
        Text(value, style: DashboardText.rowTitle(context).toTabular),
      ],
    );
    return DashboardCard(
      padding: EdgeInsets.zero,
      clipBehavior: Clip.antiAlias,
      child: LayoutBuilder(
        builder: (context, box) {
          final width = box.maxWidth / scale;
          final size = (width * 0.20).clamp(56.0, 100.0) * scale;
          final inset = width > 450 ? 24.0 : 18.0;
          return Stack(
            alignment: Alignment.centerRight,
            children: [
              Positioned(
                right: -size * 2.1,
                child: ShapeBadge(
                  shape: MaterialShapes.cookie12Sided,
                  color: cs.primary.withValues(alpha: .10),
                  size: size * 4,
                ),
              ),
              Padding(
                padding: EdgeInsets.symmetric(horizontal: inset, vertical: 14),
                child: Row(
                  spacing: 12,
                  children: [
                    Expanded(
                      child: Column(
                        mainAxisAlignment: MainAxisAlignment.spaceBetween,
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          FittedBox(
                            fit: BoxFit.scaleDown,
                            child: Row(
                              spacing: 8,
                              children: [
                                const GlyphIcon(AppGlyphs.split, size: 16),
                                Text(
                                  zh ? '默认线路' : 'Default route',
                                  style: DashboardText.cardTitle(context),
                                ),
                                DashboardChip(
                                  label: status,
                                  tone: tone,
                                  dot: running,
                                ),
                              ],
                            ),
                          ),
                          Flexible(
                            child: PressRegion(
                              key: const Key('dashboard_scene_Default'),
                              onTap: authorized
                                  ? () => openPlanRoute(ref, part: 'entry')
                                  : () => openSubscriptionService(context, ref),
                              child: FittedBox(
                                fit: BoxFit.scaleDown,
                                alignment: Alignment.centerLeft,
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Row(
                                      spacing: 6,
                                      children: [
                                        Text(
                                          name,
                                          style:
                                              (width > 450
                                                      ? AppTextStyle.title1
                                                      : AppTextStyle.title2)
                                                  .of(
                                                    context,
                                                    emphasized: true,
                                                  ),
                                        ),
                                        const GlyphIcon(
                                          AppGlyphs.chevronForward,
                                          size: 18,
                                        ),
                                      ],
                                    ),
                                    if (via.isNotEmpty)
                                      Text(
                                        via,
                                        style: AppTextStyle.footnote
                                            .of(context, emphasized: true)
                                            .copyWith(color: cs.primary),
                                      ),
                                  ],
                                ),
                              ),
                            ),
                          ),
                          FittedBox(
                            fit: BoxFit.scaleDown,
                            child: Row(
                              spacing: 22,
                              children: [
                                metric(zh ? '本机探测' : 'Local latency', latency),
                                metric(zh ? '运行时长' : 'Uptime', uptime),
                              ],
                            ),
                          ),
                        ],
                      ),
                    ),
                    Padding(
                      padding: EdgeInsets.only(right: size * .18),
                      child: DashboardStartToggle(
                        size: size,
                        enabled: true,
                        running: running,
                        suspended: paused,
                      ),
                    ),
                  ],
                ),
              ),
            ],
          );
        },
      ),
    );
  }
}

String? matchedRouteProxy(
  Map<String, RoutePath> paths,
  RoutePath target,
  String? active,
) => paths[active] == target
    ? active
    : paths.keys.where((key) => paths[key] == target).singleOrNull;

class NodeCountryBadge extends StatelessWidget {
  const NodeCountryBadge({super.key, required this.node, this.size = 35});
  final MyPlanNodeSummary? node;
  final double size;
  @override
  Widget build(BuildContext context) {
    final cs = context.colorScheme;
    final muted = AppTextStyle.caption1.of(context).toLighter.toTabular;
    final flag = node?.countryEmoji.runes;
    final code =
        flag != null &&
            flag.length == 2 &&
            flag.every((rune) => rune >= 0x1f1e6 && rune <= 0x1f1ff)
        ? String.fromCharCodes(flag.map((rune) => rune - 0x1f1e6 + 65))
        : null;
    return Container(
      width: size,
      height: size,
      alignment: Alignment.center,
      decoration: BoxDecoration(
        color: cs.surfaceContainer,
        borderRadius: BorderRadius.circular(size / 3),
      ),
      child: code == null
          ? GlyphIcon(AppGlyphs.nodeGroup, size: 17, color: cs.onSurfaceVariant)
          : Text(code, style: muted.copyWith(fontWeight: FontWeight.w600)),
    );
  }
}
