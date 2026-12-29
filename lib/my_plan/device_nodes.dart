import 'dart:async';

import 'package:fl_clash/providers/providers.dart';
import 'package:fl_clash/ui/icons/icons.dart';
import 'package:fl_clash/widgets/widgets.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'cf_settings.dart';
import 'forms.dart';
import 'models.dart';
import 'port_state.dart';

enum _Panel { plans, ip }

class MyPlanDeviceNodes extends ConsumerStatefulWidget {
  const MyPlanDeviceNodes({
    super.key,
    this.deviceProfileId,
    required this.plans,
    required this.edgeNodes,
    required this.onSelectPlan,
  });

  final int? deviceProfileId;
  final List<MyPlanNodePlans> plans;
  final List<MyPlanNodeSummary> edgeNodes;
  final void Function(String nodeId, String planId) onSelectPlan;

  @override
  ConsumerState<MyPlanDeviceNodes> createState() => _DeviceNodesState();
}

class _DeviceNodesState extends ConsumerState<MyPlanDeviceNodes> {
  _Panel? _expanded;

  Widget _disclosure(_Panel panel, String title, String summary) {
    final open = _expanded == panel;
    return Semantics(
      expanded: open,
      child: ListItem(
        key: ValueKey('device_nodes_${panel.name}'),
        title: Text(title),
        subtitle: Text(
          summary,
          style: AppTextStyle.footnote.of(context).toTabular,
        ),
        trailing: GlyphIcon(open ? AppGlyphs.chevronUp : AppGlyphs.chevronDown),
        onTap: () => setState(() => _expanded = open ? null : panel),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final zh = Localizations.localeOf(context).languageCode == 'zh';
    final plans = widget.plans
        .where((n) => n.canActAsEntry && n.plans.isNotEmpty)
        .toList();
    final nodes = widget.edgeNodes;
    if (plans.isEmpty && nodes.isEmpty) return const SizedBox.shrink();
    final invalid = plans
        .where(
          (n) =>
              n.hasMissingPlans ||
              n.availablePlans.isEmpty ||
              n.plans.any((p) => p.selected && !p.enabledForUsers),
        )
        .length;
    final ipv6 = ref.watch(patchClashConfigProvider.select((c) => c.ipv6));
    final overrides = ref.watch(
      myPlanPortSettingsProvider.select((v) => v.nodeIpVersionOverrides),
    );
    final device = widget.deviceProfileId;
    String nodeKey(String id) => device == null ? id : 'device:$device:$id';
    final count = nodes
        .where((n) => overrides.containsKey(nodeKey(n.nodeId)))
        .length;
    return generateSection(
      title: zh ? '节点设置' : 'Node settings',
      items: [
        if (plans.isNotEmpty) ...[
          _disclosure(
            _Panel.plans,
            zh ? '节点方案' : 'Connection plans',
            invalid > 0
                ? (zh ? '$invalid 个节点需检查' : '$invalid need review')
                : (zh ? '${plans.length} 个入口' : 'Entries: ${plans.length}'),
          ),
          if (_expanded == _Panel.plans)
            for (final node in plans)
              MyPlanConnectionPlanRow(
                key: ValueKey(node.nodeId),
                node: node,
                onChanged: (id) => widget.onSelectPlan(node.nodeId, id),
              ),
        ],
        if (nodes.isNotEmpty)
          ListItem.toggle(
            key: const Key('my_plan_ipv6_master_toggle'),
            title: Text(zh ? '本机 IPv6' : 'IPv6 on this device'),
            subtitle: ipv6
                ? Text(
                    zh
                        ? '跟随订阅和节点的地址偏好'
                        : 'Follow subscription and node preferences',
                  )
                : Text(zh ? '所有节点仅使用 IPv4' : 'All nodes use IPv4 only'),
            value: ipv6,
            onChanged: (enabled) {
              if (!enabled && _expanded == _Panel.ip) {
                setState(() => _expanded = null);
              }
              ref
                  .read(patchClashConfigProvider.notifier)
                  .update((state) => state.copyWith(ipv6: enabled));
              unawaited(
                ref
                    .read(setupActionProvider.notifier)
                    .applyProfile(silence: true),
              );
            },
          ),
        if (nodes.isNotEmpty && ipv6) ...[
          _disclosure(
            _Panel.ip,
            zh ? '节点 IP 版本' : 'Node IP versions',
            count == 0
                ? (zh ? '跟随订阅' : 'Use subscription defaults')
                : (zh ? '$count 个节点已指定' : 'Overrides: $count'),
          ),
          if (_expanded == _Panel.ip)
            for (final node in nodes)
              ListItem<String>.options(
                key: Key('my_plan_node_ip_version_${node.nodeId}'),
                title: Text(node.name),
                value: overrides[nodeKey(node.nodeId)] ?? '',
                options: const ['', ...allowedNodeIpVersions],
                textBuilder: (v) => zh
                    ? formatNodeIpVersionLabel(v.isEmpty ? null : v)
                    : switch (v) {
                        'ipv4-only' => 'IPv4 only',
                        'ipv6-only' => 'IPv6 only',
                        'ipv4-prefer' => 'Prefer IPv4',
                        'ipv6-prefer' => 'Prefer IPv6',
                        _ => 'Default',
                      },
                onChanged: (next) {
                  ref
                      .read(myPlanPortSettingsProvider.notifier)
                      .update(
                        (state) => state.withNodeIpVersionOverride(
                          nodeKey(node.nodeId),
                          next.isEmpty ? null : next,
                        ),
                      );
                  unawaited(
                    ref
                        .read(setupActionProvider.notifier)
                        .applyProfile(silence: true),
                  );
                },
              ),
        ],
      ],
    );
  }
}
