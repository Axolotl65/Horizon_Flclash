part of 'routing_tree_view.dart';

extension _NodeComparison on _RouteComposerState {
  Widget comparison(String key) {
    final zh = myPlanRoutingStrings(context).isZh;
    final cs = context.colorScheme;
    final input = key == 'entry';
    final active = routeFields(choice[key]);
    final rows = options(key).toList();
    final nodes = rows.where((row) => row.$2['kind'] == 'managed').toList();
    final onlyExits =
        nodes.isNotEmpty &&
        nodes.every((row) {
          final option = tree.nodeOptions.firstWhere(
            (n) => n.nodeId == row.$2['id'],
          );
          return option.role == 'egress' || !option.canActAsEntry;
        });
    final entryId = autoEntry ? actualEntry : entry?.nodeId;
    final targets = <String, String>{};
    for (final (_, value) in nodes) {
      final id = value['id'] as String;
      if (widget.nodes[id]?.isUnavailable == true) continue;
      final source = input ? id : entryId;
      if (source == null) continue;
      final target = (entry: source, exit: input ? null : id);
      final name = matchedRouteProxy(paths, target, activeProxy);
      if (name != null) targets[id] = name;
    }
    final proxies = targets.isEmpty
        ? null
        : ref
              .watch(groupsProvider)
              .expand((group) => group.all)
              .where((proxy) => targets.containsValue(proxy.name))
              .toList();
    final testing = {
      for (final name in targets.values)
        if (ref.watch(delayTestPhaseProvider(proxyName: name)) != null) name,
    };
    final delays = {
      for (final target in targets.entries)
        target.key: ref.watch(delayProvider(proxyName: target.value)),
    };
    final entryName = widget.nodes[entryId]?.name ?? entry?.name;
    final canTest = proxies != null && proxies.isNotEmpty && testing.isEmpty;
    final disabled = saving || readOnly;
    final muted = AppTextStyle.caption1.of(context).toLighter.toTabular;
    final normal = AppTextStyle.footnote.of(context).toTabular;
    final emphasis = AppTextStyle.subheadline
        .of(context, emphasized: true)
        .toTabular;
    final usedLabel = zh ? '本期已用' : 'Host usage this period';
    final remainingLabel = zh ? '连接节点剩余' : 'Node remaining';

    Widget marker(bool selected, {bool unavailable = false}) => SizedBox.square(
      dimension: 18,
      child: selected
          ? GlyphIcon(AppGlyphs.checkCircle, size: 18, color: cs.primary)
          : unavailable || readOnly
          ? null
          : DecoratedBox(
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                border: Border.all(color: cs.outlineVariant),
              ),
            ),
    );

    Widget option(String label, RouteFields value, bool wide) {
      final selected = !terminal && matchesPart(key, active, value);
      final kind = value['kind'];
      if (kind != 'auto' && kind != 'direct') {
        return item(
          'pick_${key}_${kind}_${value['id'] ?? ''}',
          label,
          disabled ? null : () => field(key, value),
          selected: selected,
        );
      }
      final automatic = kind == 'auto';
      return PressSurface(
        key: Key('pick_${key}_${kind}_'),
        selected: selected,
        shape: const RoundedRectangleBorder(
          borderRadius: BorderRadius.all(Radius.circular(16)),
        ),
        fill: selected
            ? cs.primary.withValues(alpha: .09)
            : SurfaceLevel.card.colorOf(cs),
        onPressed: disabled ? null : () => field(key, value),
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
        minimum: BoxConstraints(minHeight: wide ? 54 : 44),
        child: Row(
          spacing: wide ? 12 : 8,
          children: [
            Container(
              width: wide ? 34 : 26,
              height: wide ? 34 : 26,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                color: cs.primary.withValues(alpha: .06),
              ),
              child: Center(
                child: Transform.rotate(
                  angle: automatic ? 0 : .7854,
                  child: GlyphIcon(
                    automatic ? AppGlyphs.bolt : AppGlyphs.arrowUp,
                    size: 17,
                    color: cs.primary,
                  ),
                ),
              ),
            ),
            Expanded(
              child: Wrap(
                spacing: 8,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  Text(
                    automatic
                        ? (zh ? '自动选择' : 'Automatic')
                        : (zh ? '入口直出' : 'Direct via entry'),
                    style: selected
                        ? emphasis.copyWith(color: cs.primary)
                        : emphasis,
                  ),
                  if (automatic &&
                      selected &&
                      actualEntry != null &&
                      entryName != null)
                    Text('${zh ? "当前" : "Current"} $entryName', style: muted),
                ],
              ),
            ),
            marker(selected),
          ],
        ),
      );
    }

    Widget identity(String label, MyPlanNodeSummary? node, bool wide) {
      final offline = node?.isUnavailable == true;
      final statusColor = offline
          ? cs.error
          : node?.isHealthy == true
          ? cs.success
          : cs.onSurfaceVariant;
      final content = [
        Text(label, style: offline ? emphasis.toLighter : emphasis),
        if (node != null)
          Row(
            mainAxisSize: MainAxisSize.min,
            spacing: 4,
            children: [
              Container(
                width: 6,
                height: 6,
                decoration: BoxDecoration(
                  color: statusColor,
                  shape: BoxShape.circle,
                ),
              ),
              Flexible(
                child: Text(
                  node.healthLabel(zh),
                  style: offline ? muted.copyWith(color: cs.error) : muted,
                ),
              ),
            ],
          ),
      ];
      if (!wide) {
        return Wrap(
          spacing: 6,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: content,
        );
      }
      return Row(
        spacing: 9,
        children: [
          NodeCountryBadge(node: node),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: content,
            ),
          ),
        ],
      );
    }

    Widget cells(
      bool wide,
      Widget name,
      Widget delay,
      Widget rate,
      Widget used,
      Widget remaining,
      Widget tick,
    ) {
      Widget right(Widget child) =>
          Align(alignment: Alignment.centerRight, child: child);
      return Row(
        spacing: wide ? 10 : 6,
        children: [
          Expanded(flex: 32, child: name),
          if (wide) ...[
            Expanded(flex: 16, child: right(delay)),
            Expanded(flex: 12, child: right(rate)),
            Expanded(flex: 18, child: right(used)),
            Expanded(flex: 22, child: right(remaining)),
          ] else ...[
            SizedBox(width: 68, child: right(delay)),
            SizedBox(width: 55, child: right(rate)),
          ],
          SizedBox(width: 18, child: tick),
        ],
      );
    }

    Widget row(String label, RouteFields value, bool wide, double inset) {
      final id = value['id'] as String;
      final node = widget.nodes[id];
      final offline = node?.isUnavailable == true;
      final selected = !terminal && matchesPart(key, active, value);
      final measured = delays[id];
      final delay = testing.contains(targets[id])
          ? '…'
          : measured == null || measured == 0
          ? '—'
          : measured < 0
          ? (zh ? '超时' : 'Timeout')
          : '$measured ms';
      final rate = node == null
          ? '—'
          : (node.billingMultiplierLabel ?? '1x').replaceFirst('x', '×');
      final number = offline ? normal.toLighter : normal;
      final used = node?.bandwidthUsedBytes;
      final quota = node?.bandwidthQuotaBytes;
      final usedText = used?.traffic.show ?? '—';
      final remaining = switch (quota) {
        _ when node?.unlimitedBandwidth == true => zh ? '不限量' : 'Unlimited',
        _ when used == null => '—',
        null => '—',
        _ => (quota - used).clamp(0, quota).traffic.show,
      };
      return PressSurface(
        key: Key('pick_${key}_managed_$id'),
        selected: selected,
        shape: _routeShape,
        fill: selected
            ? cs.primary.withValues(alpha: .09)
            : SurfaceLevel.card.colorOf(cs),
        onPressed: disabled || offline ? null : () => field(key, value),
        padding: EdgeInsets.symmetric(horizontal: inset, vertical: 8),
        minimum: const BoxConstraints(minHeight: 68),
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          mainAxisSize: MainAxisSize.min,
          spacing: 6,
          children: [
            cells(
              wide,
              identity(label, node, wide),
              Text(
                delay,
                style: (measured ?? 0) < 0
                    ? number.copyWith(color: cs.warning)
                    : number,
              ),
              Text(rate, style: number),
              Text(usedText, style: number),
              Text(remaining, style: number),
              marker(selected, unavailable: offline),
            ),
            if (!wide)
              SizedBox(
                width: double.infinity,
                child: Wrap(
                  spacing: 12,
                  alignment: WrapAlignment.spaceBetween,
                  children: [
                    Text('$usedLabel $usedText', style: muted),
                    Text('$remainingLabel $remaining', style: muted),
                  ],
                ),
              ),
          ],
        ),
      );
    }

    return LayoutBuilder(
      builder: (context, box) {
        final wide =
            box.maxWidth >= 520 * MediaQuery.textScalerOf(context).scale(1);
        final large = box.maxWidth >= 800;
        final inset = large ? 14.0 : 9.0;
        return Card(
          inert: true,
          fill: SurfaceLevel.card.colorOf(cs),
          radius: wide ? 26 : 21,
          padding: EdgeInsets.fromLTRB(
            large ? 22 : 10,
            12,
            large ? 22 : 10,
            16,
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(4, 0, 4, 10),
                child: Wrap(
                  spacing: 10,
                  alignment: WrapAlignment.spaceBetween,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    Text(
                      input
                          ? (zh ? '入口节点' : 'Entry nodes')
                          : (zh
                                ? (onlyExits ? '纯出口节点' : '出口节点')
                                : 'Exit nodes'),
                      style: AppTextStyle.callout.of(context, emphasized: true),
                    ),
                    if (nodes.isNotEmpty)
                      TextButton.icon(
                        icon: const GlyphIcon(AppGlyphs.sync, size: 14),
                        label: Text(
                          zh
                              ? (testing.isNotEmpty ? '探测中' : '复测')
                              : (testing.isNotEmpty ? 'Testing' : 'Retest'),
                          style: normal.copyWith(
                            color: canTest ? cs.primary : cs.onSurfaceVariant,
                          ),
                        ),
                        onPressed: !canTest
                            ? null
                            : () => ref
                                  .read(proxiesActionProvider.notifier)
                                  .delayTest(proxies),
                      ),
                  ],
                ),
              ),
              for (final (label, value) in rows)
                if (value['kind'] != 'managed') option(label, value, wide),
              if (nodes.isNotEmpty) ...[
                Padding(
                  padding: EdgeInsets.fromLTRB(inset, 9, inset, 5),
                  child: cells(
                    wide,
                    Text(zh ? '节点' : 'Node', style: muted),
                    Text(zh ? '实测延迟' : 'Latency', style: muted),
                    Text(zh ? '倍率' : 'Rate', style: muted),
                    Text(usedLabel, style: muted),
                    Text(remainingLabel, style: muted),
                    const SizedBox.shrink(),
                  ),
                ),
                for (final (label, value) in nodes)
                  row(label, value, wide, inset),
                if (!input && onlyExits)
                  Padding(
                    padding: const EdgeInsets.fromLTRB(6, 10, 6, 0),
                    child: Text(
                      zh ? '出口单独计费' : 'Exit billed separately',
                      style: muted,
                    ),
                  ),
              ],
            ],
          ),
        );
      },
    );
  }
}
