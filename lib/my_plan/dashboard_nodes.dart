import 'package:fl_clash/ui/icons/icons.dart';
import 'package:fl_clash/ui/ui.dart';
import 'package:fl_clash/views/dashboard/layout.dart';
import 'package:fl_clash/views/dashboard/style.dart';
import 'package:fl_clash/views/dashboard/widgets/card.dart';
import 'package:fl_clash/widgets/widgets.dart';
import 'package:flutter/widgets.dart';

import 'forms.dart';
import 'models.dart';
import 'route_measurements.dart';
import 'routing_strings.dart';

typedef NodeImpact = ({String scene, MyPlanNodeSummary? node});

List<NodeImpact> affectedRoutes(
  List<MyPlanNodeSummary> nodes,
  Map<String, RoutePath> paths,
  Set<String> timedOutScenes,
) {
  final impaired = {
    for (final node in nodes)
      if (node.isUnavailable ||
          node.healthSummary == 'unstable' ||
          node.isQuotaProtected)
        node.nodeId: node,
  };
  final impacts = <NodeImpact>[];
  for (final scene in {'Default', ...paths.keys}) {
    final path = paths[scene];
    if (path == null) continue;
    final node = impaired[path.entry] ?? impaired[path.exit];
    if (node != null || timedOutScenes.contains(scene)) {
      impacts.add((scene: scene, node: node));
    }
  }
  return impacts;
}

class DashboardNodes extends StatefulWidget {
  const DashboardNodes({
    super.key,
    required this.dashboard,
    required this.advanced,
    required this.timeouts,
    required this.missing,
    required this.refresh,
    required this.defaultPath,
    required this.impact,
    required this.switchRoute,
  });
  final MyPlanDashboard? dashboard;
  final bool advanced;
  final Set<String> timeouts;
  final String missing;
  final VoidCallback? refresh;
  final ({String scene, VoidCallback apply})? switchRoute;
  final RoutePath? defaultPath;
  final NodeImpact? impact;

  @override
  State<DashboardNodes> createState() => _DashboardNodesState();
}

class _DashboardNodesState extends State<DashboardNodes> {
  bool personal = false;

  @override
  Widget build(BuildContext context) {
    final zh = myPlanRoutingStrings(context).isZh;
    final cs = context.colorScheme;
    final scale = DashboardDensityScope.scaleOf(context);
    final caption = DashboardText.label(context).toTabular;
    final dashboard = widget.dashboard;
    final nodes = dashboard?.nodes ?? const <MyPlanNodeSummary>[];
    final count = nodes.where((n) => n.isHealthy).length;
    final online = '$count / ${nodes.length} ${zh ? "在线" : "online"}';
    final impact = widget.impact;
    final scene = impact?.scene == 'Default'
        ? (zh ? '默认' : 'Default')
        : formatMyPlanSceneLabel(impact?.scene ?? '', isZh: zh);
    final route = zh
        ? (impact?.scene == 'Default' ? '默认线路' : '$scene 线路')
        : '$scene route';
    final failed = impact?.node;
    final issue = failed == null
        ? (zh ? '本机超时' : 'Local timeout')
        : '${failed.name} ${failed.protectionStatusLabel(isZh: zh) ?? failed.healthLabel(zh)}';
    final unknown =
        nodes.isEmpty ||
        nodes.every(
          (n) =>
              !n.isHealthy &&
              !n.isUnavailable &&
              n.healthSummary != 'unstable' &&
              !n.isQuotaProtected,
        );
    final missing = dashboard == null
        ? widget.missing
        : zh
        ? '暂未获取状态'
        : 'Status unavailable';
    final title = zh ? '节点状态' : 'Node status';
    void showNodes(List<MyPlanNodeSummary> selected) => showFormSheet<void>(
      context: context,
      builder: (_) => MyPlanNodesSheet(nodes: selected),
    );
    final alternate = widget.switchRoute?.scene;
    final switchLabel = alternate == null || alternate == impact?.scene
        ? (zh ? '切换线路' : 'Switch route')
        : '${zh ? "切换" : "Switch"} ${formatMyPlanSceneLabel(alternate, isZh: zh)}';
    final switchButton = TonalButton(
      size: TonalButtonSize.compact,
      onPressed: widget.switchRoute?.apply,
      label: switchLabel,
    );
    if (!widget.advanced) {
      final healthy =
          impact == null &&
          count == nodes.length &&
          widget.timeouts.isEmpty &&
          !nodes.any((n) => n.isQuotaProtected);
      final path = widget.defaultPath;
      bool verified(String? id) => nodes.any(
        (n) =>
            n.nodeId == id &&
            n.isHealthy &&
            !n.isQuotaProtected &&
            !widget.timeouts.contains(id),
      );
      final defaultOk =
          path != null &&
          verified(path.entry) &&
          (path.exit == null || verified(path.exit));
      final (headline, detail, color) = impact != null
          ? (
              zh ? '$route异常' : '$route affected',
              defaultOk && impact.scene != 'Default'
                  ? (zh ? '$issue，默认线路正常' : '$issue · Default route OK')
                  : issue,
              cs.error,
            )
          : unknown
          ? (
              missing,
              zh ? '无法确认节点是否在线' : 'Node availability unknown',
              cs.onSurfaceVariant,
            )
          : healthy
          ? (
              zh ? '全部正常' : 'All online',
              zh ? '$count 个节点均在线' : '$count nodes online',
              cs.success,
            )
          : (
              zh ? '部分节点异常' : 'Some nodes need attention',
              defaultOk
                  ? (zh ? '不影响默认线路' : 'Default route unaffected')
                  : online,
              cs.warning,
            );
      return DashboardCard(
        semanticLabel: title,
        onTap: nodes.isEmpty ? null : () => showNodes(nodes),
        child: ConstrainedBox(
          constraints: BoxConstraints(minHeight: 100 * scale),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            spacing: 14,
            children: [
              DashboardCardHeader(
                glyph: AppGlyphs.nodeGroup,
                title: title,
                trailing: [
                  if (!unknown && !healthy) Text(online, style: caption),
                ],
              ),
              Row(
                spacing: 10,
                children: [
                  Container(
                    padding: const EdgeInsets.all(9),
                    decoration: BoxDecoration(
                      shape: BoxShape.circle,
                      color: color.withValues(alpha: .10),
                    ),
                    child: GlyphIcon(
                      !unknown && healthy
                          ? AppGlyphs.checkCircle
                          : AppGlyphs.info,
                      color: color,
                      size: 22,
                    ),
                  ),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      spacing: 4,
                      children: [
                        Text(
                          headline,
                          style: AppTextStyle.body.of(
                            context,
                            emphasized: true,
                          ),
                        ),
                        Text(detail, style: caption),
                      ],
                    ),
                  ),
                  if (widget.switchRoute != null)
                    Flexible(child: switchButton)
                  else if (unknown && widget.refresh != null)
                    TonalButton(
                      size: TonalButtonSize.compact,
                      onPressed: widget.refresh,
                      label: zh ? '重试' : 'Retry',
                    )
                  else if (nodes.isNotEmpty)
                    const GlyphIcon(AppGlyphs.chevronForward, size: 16),
                ],
              ),
            ],
          ),
        ),
      );
    }
    final entries = dashboard?.entries.toList() ?? const <MyPlanNodeSummary>[];
    final exits = dashboard?.exits.toList() ?? const <MyPlanNodeSummary>[];
    final divider = Container(
      height: 1,
      color: cs.outlineVariant,
      margin: const EdgeInsets.symmetric(vertical: 6),
    );
    Widget columns(Widget name, Widget state, Widget usage) => Row(
      spacing: 6,
      children: [
        Expanded(flex: 35, child: name),
        Expanded(flex: 21, child: state),
        Expanded(flex: 44, child: usage),
      ],
    );
    Widget group(String name, List<MyPlanNodeSummary> rows) => Column(
      children: [
        Padding(
          padding: const EdgeInsets.symmetric(vertical: 6),
          child: columns(
            Text(name, style: caption),
            Text(zh ? '状态' : 'Status', style: caption),
            Text(
              personal
                  ? (zh ? '本期个人扣量' : 'Billed this period')
                  : (zh ? '已用 / 节点额度' : 'Used / node quota'),
              style: caption,
              textAlign: TextAlign.end,
            ),
          ),
        ),
        for (final node in rows)
          PressRegion(
            onTap: () => showNodes([node]),
            child: ConstrainedBox(
              constraints: BoxConstraints(minHeight: 32 * scale),
              child: columns(
                Row(
                  spacing: 4,
                  children: [
                    Flexible(
                      child: Text(
                        node.name,
                        style: AppTextStyle.footnote.of(
                          context,
                          emphasized: true,
                        ),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                    if (node.nodeId == widget.defaultPath?.entry)
                      Text(
                        zh ? '默认' : 'Default',
                        style: caption.copyWith(color: cs.primary),
                      ),
                  ],
                ),
                _status(context, node, zh),
                _usage(context, node, zh),
              ),
            ),
          ),
      ],
    );
    return DashboardCard(
      padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 12),
      child: Column(
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Wrap(
            alignment: WrapAlignment.spaceBetween,
            crossAxisAlignment: WrapCrossAlignment.center,
            runSpacing: 6,
            spacing: 8,
            children: [
              Row(
                mainAxisSize: MainAxisSize.min,
                spacing: 6,
                children: [
                  const GlyphIcon(AppGlyphs.nodeGroup, size: 17),
                  Text(
                    title,
                    style: AppTextStyle.body.of(context, emphasized: true),
                  ),
                ],
              ),
              SegmentedControl<bool>(
                size: TonalButtonSize.compact,
                segments: [
                  (false, zh ? '节点用量' : 'Node usage'),
                  (true, zh ? '我的扣量' : 'My charges'),
                ],
                value: personal,
                onChanged: (value) => setState(() => personal = value),
              ),
            ],
          ),
          if (entries.isNotEmpty) group(zh ? '入口' : 'Entry', entries),
          if (entries.isNotEmpty && exits.isNotEmpty) divider,
          if (exits.isNotEmpty) group(zh ? '出口' : 'Exit', exits),
          divider,
          Row(
            spacing: 8,
            children: [
              Expanded(
                child: Text(
                  impact != null
                      ? (zh ? '$issue，影响$route' : '$issue · $scene affected')
                      : unknown
                      ? missing
                      : online,
                  style: impact == null
                      ? caption
                      : caption.copyWith(color: cs.error),
                ),
              ),
              if (widget.switchRoute != null) Flexible(child: switchButton),
              IconButton(
                tooltip: zh ? '刷新' : 'Refresh',
                icon: const GlyphIcon(AppGlyphs.refresh, size: 16),
                onPressed: widget.refresh,
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _status(BuildContext context, MyPlanNodeSummary node, bool zh) {
    final cs = context.colorScheme;
    final timeout = widget.timeouts.contains(node.nodeId);
    final label =
        node.protectionStatusLabel(isZh: zh) ??
        (timeout ? (zh ? '本机超时' : 'Local timeout') : node.healthLabel(zh));
    final color = node.isUnavailable || node.isQuotaProtected
        ? cs.error
        : timeout || node.healthSummary == 'unstable'
        ? cs.warning
        : node.isHealthy
        ? cs.success
        : cs.onSurfaceVariant;
    return Row(
      spacing: 4,
      children: [
        Container(
          width: 6,
          height: 6,
          decoration: BoxDecoration(color: color, shape: BoxShape.circle),
        ),
        Expanded(
          child: Text(
            label,
            style: DashboardText.label(
              context,
              color: node.isHealthy && !timeout && !node.isQuotaProtected
                  ? cs.onSurface
                  : color,
            ),
          ),
        ),
      ],
    );
  }

  Widget _usage(BuildContext context, MyPlanNodeSummary node, bool zh) {
    final style = AppTextStyle.footnote.of(context).toTabular;
    String bytes(int? value) => value == null ? '—' : dashboardTraffic(value);
    if (personal) {
      return Text(
        bytes(node.periodBillableBytes),
        style: style,
        textAlign: TextAlign.end,
      );
    }
    final quota = node.bandwidthQuotaBytes;
    final limit = quota == null
        ? (zh ? '未知' : 'Unknown')
        : quota == 0
        ? (zh ? '不限量' : 'Unlimited')
        : bytes(quota);
    final percent = node.effectiveTrafficPercent;
    return Row(
      spacing: 8,
      children: [
        Expanded(
          flex: 1,
          child: percent == null || quota == null
              ? const SizedBox.shrink()
              : ClipRRect(
                  borderRadius: BorderRadius.circular(4),
                  child: LinearProgressIndicator(
                    value: (percent / 100).clamp(0.0, 1.0),
                    minHeight: 4,
                    backgroundColor: DashboardColors.of(context).track,
                  ),
                ),
        ),
        Expanded(
          flex: 3,
          child: FittedBox(
            fit: BoxFit.scaleDown,
            alignment: Alignment.centerRight,
            child: Text(
              '${bytes(node.bandwidthUsedBytes)} / $limit',
              style: style,
            ),
          ),
        ),
      ],
    );
  }
}
