part of 'routing_tree_view.dart';

extension _RouteDiagram on _RouteComposerState {
  Widget pathDiagram(double width, {_DestinationMap? branches}) {
    final cs = context.colorScheme;
    final vertical = width < 680;
    final access = routeFields(choice['access']);
    final caps = customTransport('access')
        ? filteredCapabilities(entry!)
        : null;
    final transport = currentTransport;
    final custom = caps != null && transport != null && transport.isCustom;
    final split = custom && transport.split;
    final exit = routeFields(choice['exit']);
    final backups = [
      for (final item in exit['fallbacks'] as List? ?? const [])
        routePartLabel(tree, routeFields(item)),
    ];
    final down = cs.brightness == Brightness.dark
        ? const Color(0xff50d9c4)
        : const Color(0xff007969);
    final disabled = saving || readOnly;
    final restored =
        diagramPart != null && !readOnly && intent.containsKey(activePart)
        ? draft.preview(prefs, scene, override: withoutPart(activePart))
        : null;

    Widget node(
      String part,
      Glyph glyph,
      String label,
      String value, {
      bool backup = false,
    }) {
      final fixed = part == 'local';
      final selected = backup ? showFallbacks : part == diagramPart;
      final compact = vertical && !(backups.isNotEmpty && part == 'exit');
      final icon = GlyphIcon(glyph, size: compact ? 26 : 30, color: cs.primary);
      final name = Column(
        crossAxisAlignment: compact
            ? CrossAxisAlignment.start
            : CrossAxisAlignment.center,
        spacing: 4,
        children: [
          Text(
            label,
            style: AppTextStyle.caption1
                .of(context)
                .copyWith(color: cs.onSurfaceVariant),
          ),
          Row(
            mainAxisSize: MainAxisSize.min,
            spacing: 3,
            children: [
              Flexible(
                child: Text(
                  value,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: AppTextStyle.subheadline.of(context, emphasized: true),
                ),
              ),
              if (!fixed) const GlyphIcon(AppGlyphs.chevronDown, size: 12),
            ],
          ),
        ],
      );
      return PressSurface(
        key: Key(backup ? 'route_backup_node' : 'part_$part'),
        selected: selected,
        fill: SurfaceLevel.card.colorOf(cs),
        shape: _routeShape,
        side: BorderSide(color: selected ? cs.primary : cs.outlineVariant),
        padding: EdgeInsets.symmetric(
          vertical: compact ? 9 : 16,
          horizontal: 9,
        ),
        onPressed: saving || fixed
            ? null
            : () => openDiagramPart(part, backup: backup),
        child: compact
            ? Row(
                mainAxisAlignment: MainAxisAlignment.center,
                spacing: 14,
                children: [
                  icon,
                  Flexible(child: name),
                ],
              )
            : Column(
                mainAxisSize: MainAxisSize.min,
                spacing: 12,
                children: [icon, name],
              ),
      );
    }

    Widget lanes(List<Widget> items) {
      if (items.length == 1) return items.single;
      return vertical
          ? IntrinsicHeight(
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                spacing: 10,
                children: [for (final item in items) Expanded(child: item)],
              ),
            )
          : Column(
              mainAxisSize: MainAxisSize.min,
              spacing: 22,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: items,
            );
    }

    Widget wired(Widget child, {bool outbound = false}) {
      final fork = outbound ? backups.isNotEmpty : split;
      final gap = vertical ? (fork ? 38.0 : 28.0) : 36.0;
      return CustomPaint(
        painter: _RouteWires(
          vertical: vertical,
          fork: fork,
          outbound: outbound,
          paired: custom && transport.sameAddress,
          gap: gap,
          up: cs.primary,
          down: down,
          muted: cs.outline,
        ),
        child: Padding(
          padding: vertical
              ? EdgeInsets.only(top: gap, bottom: outbound ? 0 : gap)
              : EdgeInsets.only(left: gap, right: outbound ? 0 : gap),
          child: child,
        ),
      );
    }

    final local = node('local', AppGlyphs.devices, '本机', 'FlClash');
    final ingress = node(
      'entry',
      AppGlyphs.layers,
      partTitle('entry'),
      describe('entry', routeFields(choice['entry'])),
    );
    final connection = wired(
      custom
          ? lanes([
              _lane(caps, transport, false, vertical && split, cs.primary),
              if (split) _lane(caps, transport, true, vertical, down),
            ])
          : node('access', AppGlyphs.link, '接入方式', describe('access', access)),
    );
    final end = wired(
      lanes([
        node(
          'exit',
          AppGlyphs.proxies,
          backups.isEmpty ? '出口' : '主出口',
          describe('exit', exit),
        ),
        if (backups.isNotEmpty)
          node(
            'exit',
            AppGlyphs.proxies,
            '备用出口',
            backups.join(' → '),
            backup: true,
          ),
      ]),
      outbound: true,
    );

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      spacing: 12,
      children: [
        ?branches,
        if (!disabled && entry?.fixedPlanId.isEmpty == true)
          _protocols(access, caps, transport),
        if (custom) ...[
          if (!disabled)
            Wrap(
              crossAxisAlignment: WrapCrossAlignment.center,
              spacing: 12,
              runSpacing: 6,
              children: [
                Text(
                  '上下行路径',
                  style: AppTextStyle.footnote.of(context, emphasized: true),
                ),
                SegmentedControl<bool>(
                  size: TonalButtonSize.compact,
                  segments: const [(false, '同一路径'), (true, '分别选路')],
                  value: split,
                  onChanged: (value) => applyTransport(
                    transportDraft.setSplit(caps, transport, value),
                  ),
                ),
              ],
            ),
          if (caps.validateXhttpTransport(transport, zh: true)
              case final warning?)
            Text(
              warning,
              style: AppTextStyle.footnote
                  .of(context)
                  .copyWith(color: cs.error),
            ),
        ],
        Container(
          padding: EdgeInsets.symmetric(
            horizontal: vertical ? 10 : 16,
            vertical: vertical ? 14 : 28,
          ),
          decoration: BoxDecoration(
            color: cs.primary.withValues(alpha: .035),
            border: Border.all(color: cs.outlineVariant),
            borderRadius: BorderRadius.circular(18),
          ),
          child: CustomPaint(
            painter: _RouteDots(cs.primary.withValues(alpha: .16)),
            child: vertical
                ? Column(
                    children: [
                      SizedBox(width: 188, child: local),
                      SizedBox(width: split ? 420 : 328, child: connection),
                      SizedBox(width: 188, child: ingress),
                      SizedBox(width: backups.isEmpty ? 188 : 394, child: end),
                    ],
                  )
                : Row(
                    children: [
                      Expanded(flex: 11, child: local),
                      Expanded(flex: 31, child: connection),
                      Expanded(flex: 12, child: ingress),
                      Expanded(flex: 16, child: end),
                    ],
                  ),
          ),
        ),
        Wrap(
          spacing: 6,
          children: [
            for (final (key, label) in const [
              ('entry', '比较入口'),
              ('exit', '比较出口'),
              ('access', '接入方式'),
            ])
              PressSurface(
                key: Key('route_compare_$key'),
                selected: key == diagramPart,
                shape: _routeShape,
                minimum: const BoxConstraints(minHeight: 44),
                padding: const EdgeInsets.symmetric(horizontal: 4),
                fill: const Color(0x00000000),
                onPressed: saving ? null : () => openDiagramPart(key),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  spacing: 4,
                  children: [
                    Text(
                      label,
                      style: AppTextStyle.footnote
                          .of(context)
                          .copyWith(
                            color: key == diagramPart
                                ? cs.primary
                                : cs.onSurfaceVariant,
                          ),
                    ),
                    GlyphIcon(
                      key == diagramPart
                          ? AppGlyphs.chevronUp
                          : AppGlyphs.chevronDown,
                      size: 12,
                      color: cs.onSurfaceVariant,
                    ),
                  ],
                ),
              ),
          ],
        ),
        if (diagramPart != null) candidates(activePart),
        if (restored != null)
          Center(
            child: TextButton.icon(
              key: Key('clear_$activePart'),
              onPressed: saving ? null : () => field(activePart, null),
              icon: const GlyphIcon(AppGlyphs.undo, size: 14),
              label: Text(
                '恢复${_RouteComposerState.parts[activePart]} / ${switch (restored['action']) {
                  'reject' => '拦截',
                  'direct' => '本机直连',
                  _ => describe(activePart, routeFields(restored[activePart])),
                }}',
              ),
            ),
          ),
      ],
    );
  }

  Widget _protocols(
    RouteFields access,
    MyPlanNodeXhttpCapabilities? caps,
    MyPlanXhttpTransport? current,
  ) {
    final cs = context.colorScheme;
    final plans = <String, List<MyPlanEntryPlan>>{};
    String selected = current != null || access['xhttp_directions'] != null
        ? 'xhttp'
        : access['protocol'] ?? 'auto';
    for (final plan in entry!.entryPlans ?? const <MyPlanEntryPlan>[]) {
      if (!prefs.permitsPlan(scene, entry!.nodeId, 'plans', plan.id)) continue;
      final protocol = plan.protocol.startsWith('xhttp')
          ? 'xhttp'
          : plan.protocol;
      (plans[protocol] ??= []).add(plan);
      if (access['entry_plan_id'] == plan.id) selected = protocol;
    }
    final protocols = {'auto', if (caps != null) 'xhttp', ...plans.keys};
    if (protocols.length < 2) return const SizedBox.shrink();
    return Wrap(
      spacing: 6,
      children: [
        for (final protocol in protocols)
          PressSurface(
            key: Key('route_protocol_$protocol'),
            selected: protocol == selected,
            shape: _routeShape,
            fill: protocol == selected
                ? cs.primaryContainer
                : const Color(0x00000000),
            minimum: const BoxConstraints(minHeight: 42),
            padding: const EdgeInsets.symmetric(horizontal: 12),
            onPressed: () {
              if (protocol == selected &&
                  (protocol != 'xhttp' || current?.isCustom == true)) {
                openDiagramPart('access');
              } else if (protocol == 'auto') {
                field('access', {'protocol': 'auto'});
              } else if (protocol == 'xhttp' && caps != null) {
                applyTransport(transportDraft.custom(caps, current));
              } else {
                final available = plans[protocol]!;
                if (available.length == 1) {
                  field('access', {
                    'protocol': 'auto',
                    'entry_plan_id': available.single.id,
                  });
                } else {
                  openDiagramPart('access');
                }
              }
            },
            child: Row(
              mainAxisSize: MainAxisSize.min,
              spacing: 6,
              children: [
                GlyphIcon(
                  protocol == 'auto'
                      ? AppGlyphs.sparkle
                      : protocol == 'xhttp'
                      ? AppGlyphs.split
                      : AppGlyphs.bolt,
                  size: 15,
                ),
                Text(
                  protocol == 'auto'
                      ? '自动推荐'
                      : formatMyPlanProtocolLabel(protocol),
                  style: AppTextStyle.footnote.of(context, emphasized: true),
                ),
              ],
            ),
          ),
      ],
    );
  }

  Widget _lane(
    MyPlanNodeXhttpCapabilities caps,
    MyPlanXhttpTransport value,
    bool download,
    bool narrow,
    Color accent,
  ) {
    final cs = context.colorScheme;
    final editor = transportDraft;
    final endpoint = download ? value.downlink : value.uplink;
    final kind = endpoint?.kind ?? '';
    final relay = endpoint?.relayNodeId ?? '';
    final disabled = readOnly || saving;
    final key = value.split ? (download ? 'down' : 'up') : 'common';
    final options = <String, String>{
      for (final door in caps.availableDownlinkKinds)
        door: switch (door) {
          'direct_tls' => '直连 TLS',
          'cf' => 'CF 优选',
          _ => 'REALITY',
        },
      if (value.split && !download)
        for (final item in caps.availableRelayUplinks)
          if (item.l4Ready || item.nodeId == relay)
            'relay:${item.nodeId}': item.l4Ready
                ? '中转 · ${item.name}'
                : '${item.name}（L4 未就绪）',
    };
    final alpns = caps.alpnOptions(kind);

    Widget menu(
      String suffix,
      String current,
      Map<String, String> items,
      ValueChanged<String> apply,
    ) {
      final text = Text(
        items[current] ?? '不可用',
        maxLines: 2,
        overflow: TextOverflow.ellipsis,
        style: suffix == 'door'
            ? AppTextStyle.subheadline.of(context, emphasized: true)
            : AppTextStyle.caption1
                  .of(context)
                  .copyWith(color: cs.onSurfaceVariant),
      );
      if (disabled || items.length == 1 && items.containsKey(current)) {
        return text;
      }
      return PopupAnchor(
        key: Key('route_${key}_$suffix'),
        targetBuilder: (open) => PressSurface(
          minimum: const BoxConstraints(minHeight: 40),
          shape: _routeShape,
          fill: const Color(0x00000000),
          onPressed: open,
          child: Row(
            mainAxisSize: MainAxisSize.min,
            spacing: 4,
            children: [
              Flexible(child: text),
              const GlyphIcon(AppGlyphs.chevronDown, size: 12),
            ],
          ),
        ),
        popupBuilder: (_) => PopupMenu(
          items: [
            for (final option in items.entries)
              PopupMenuItem(
                label: option.value,
                checked: current == option.key,
                onPressed: () => apply(option.key),
              ),
          ],
        ),
      );
    }

    final door = menu(
      'door',
      kind == 'relay_node' ? 'relay:$relay' : kind,
      options,
      (next) {
        final via = next.startsWith('relay:');
        applyTransport(
          editor.setDoor(
            caps,
            value,
            via ? 'relay_node' : next,
            download: download,
            relayNodeId: via ? next.substring(6) : '',
          ),
        );
      },
    );
    final alpn = menu(
      'alpn',
      endpoint?.effectiveAlpn ?? '',
      {
        for (final item in alpns)
          item: item == 'auto'
              ? (alpns.contains('h3') ? '自动 · 优先 H3' : '自动 · H2')
              : '仅 ${item.toUpperCase()}',
      },
      (next) => applyTransport(editor.setAlpn(value, next, download: download)),
    );
    return Container(
      key: Key('route_lane_$key'),
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
      decoration: BoxDecoration(
        color: SurfaceLevel.card.colorOf(cs),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: accent.withValues(alpha: .48)),
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (value.split)
            Row(
              spacing: 5,
              children: [
                GlyphIcon(
                  download ? AppGlyphs.arrowDown : AppGlyphs.arrowUp,
                  size: 15,
                  color: accent,
                ),
                Text(
                  download ? '下行' : '上行',
                  style: AppTextStyle.footnote
                      .of(context, emphasized: true)
                      .copyWith(color: accent),
                ),
              ],
            ),
          if (narrow) ...[
            door,
            alpn,
          ] else
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              spacing: 4,
              children: [
                Flexible(child: door),
                Flexible(child: alpn),
              ],
            ),
          if (!value.split && caps.supportsSameAddress(kind)) ...[
            Container(height: 1, color: cs.outlineVariant),
            Row(
              children: [
                Expanded(
                  child: Text(
                    '上传和下载分开连接',
                    style: AppTextStyle.footnote.of(context),
                  ),
                ),
                Switch(
                  key: const Key('route_separate'),
                  semanticLabel: '上传和下载分开连接',
                  value: value.sameAddress,
                  onChanged: disabled
                      ? null
                      : (on) => applyTransport(
                          editor.setSameAddress(caps, value, on),
                        ),
                ),
              ],
            ),
          ],
        ],
      ),
    );
  }
}

class _RouteWires extends CustomPainter {
  const _RouteWires({
    required this.vertical,
    required this.fork,
    required this.outbound,
    required this.paired,
    required this.gap,
    required this.up,
    required this.down,
    required this.muted,
  });
  final bool vertical, fork, outbound, paired;
  final double gap;
  final Color up, down, muted;

  @override
  void paint(Canvas canvas, Size size) {
    final length = vertical ? size.height : size.width;
    final middle = (vertical ? size.width : size.height) / 2;
    Offset point(double along, double across) => vertical
        ? Offset(middle + across, along)
        : Offset(along, middle + across);
    final pen = Paint()
      ..style = PaintingStyle.stroke
      ..strokeCap = StrokeCap.round
      ..strokeWidth = 1.7;
    void line(
      bool end,
      double offset,
      Color color, {
      bool reverse = false,
      bool dashed = false,
      bool both = false,
    }) {
      final a = end ? length - gap : 0.0;
      final b = a + gap;
      final inside = fork ? offset.sign * (middle / 2 + 2.5) : offset;
      final from = end ? inside : offset;
      final to = end ? offset : inside;
      final start = point(a, from);
      final finish = point(b, to);
      pen.color = color;
      final path = Path()..moveTo(start.dx, start.dy);
      final left = point(a + gap * .65, from);
      final right = point(b - gap * .65, to);
      path.cubicTo(left.dx, left.dy, right.dx, right.dy, finish.dx, finish.dy);
      final metric = path.computeMetrics().first;
      if (dashed) {
        for (double i = 0; i < metric.length; i += 8) {
          canvas.drawPath(metric.extractPath(i, i + 4), pen);
        }
      } else {
        canvas.drawPath(path, pen);
      }
      for (final p in [start, finish]) {
        canvas.drawCircle(p, 2.5, pen);
      }
      void arrow(bool backwards) {
        final t = metric.getTangentForOffset(
          metric.length * (both ? (backwards ? .31 : .69) : .5),
        )!;
        final along = t.vector * (backwards ? -1 : 1);
        final across = Offset(-along.dy, along.dx);
        for (final side in [-1.0, 1.0]) {
          canvas.drawLine(
            t.position + along * 2,
            t.position - along * 2 + across * 3.5 * side,
            pen,
          );
        }
      }

      arrow(reverse);
      if (both) arrow(true);
    }

    if (outbound) {
      line(false, fork ? -12 : 0, muted);
      if (fork) line(false, 12, muted, dashed: true);
    } else {
      for (final end in [false, true]) {
        if (fork || paired) {
          line(end, -16, up);
          line(end, 16, down, reverse: true);
        } else {
          line(end, 0, up, both: true);
        }
      }
    }
  }

  @override
  bool shouldRepaint(_RouteWires old) =>
      vertical != old.vertical ||
      fork != old.fork ||
      outbound != old.outbound ||
      paired != old.paired ||
      gap != old.gap ||
      up != old.up ||
      down != old.down ||
      muted != old.muted;
}
