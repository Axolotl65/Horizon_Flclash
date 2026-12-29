part of 'routing_tree_view.dart';

List<({String id, String title, List<String> scenes})> _routingGroups(
  MyPlanRoutingStrings strings,
) => [
  (
    id: 'basic_cn',
    title: strings.advancedGroupBasic,
    scenes: const ['DNS', 'AdBlock', 'CN-Direct', 'Final'],
  ),
  (
    id: 'ai_overseas',
    title: strings.advancedGroupAi,
    scenes: myPlanNormalAiGroupScenes,
  ),
  (
    id: 'google_services',
    title: strings.advancedGroupGoogle,
    scenes: myPlanNormalGoogleGroupScenes,
  ),
  (
    id: 'work_dev',
    title: strings.advancedGroupWork,
    scenes: myPlanNormalWorkDevGroupScenes,
  ),
  (
    id: 'social_media',
    title: strings.advancedGroupSocial,
    scenes: myPlanNormalSocialMediaGroupScenes,
  ),
];

class _RouteScenes extends ConsumerStatefulWidget {
  const _RouteScenes({
    required this.sidebar,
    this.onDns,
    required this.selected,
    required this.dirty,
    required this.available,
    required this.title,
    required this.onSelect,
  });
  final bool sidebar;
  final VoidCallback? onDns;
  final String selected;
  final Set<String> dirty, available;
  final String Function(String) title;
  final ValueChanged<String>? onSelect;
  @override
  ConsumerState<_RouteScenes> createState() => _RouteScenesState();
}

class _RouteScenesState extends ConsumerState<_RouteScenes> {
  final search = TextEditingController();
  String query = '';
  @override
  void dispose() {
    search.dispose();
    super.dispose();
  }

  bool collapsed = false;
  @override
  void didUpdateWidget(_RouteScenes oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.selected != widget.selected) collapsed = false;
  }

  @override
  Widget build(BuildContext context) {
    final cs = context.colorScheme;
    final groups = _routingGroups(myPlanRoutingStrings(context));
    final expanded = ref.watch(myPlanRoutingExpandedGroupsProvider);
    Widget row(
      String id,
      String label,
      VoidCallback? action, {
      Glyph? glyph,
      bool? open,
      bool dirty = false,
    }) {
      final active = widget.selected == id;
      final fg = active ? cs.onPrimaryContainer : cs.onSurface;
      return PressSurface(
        key: Key(open == null ? 'scene_$id' : 'group_$id'),
        fill: active ? cs.primaryContainer : const Color(0x00000000),
        shape: const StadiumBorder(),
        selected: active,
        minimum: const BoxConstraints(minHeight: 44),
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 7),
        onPressed: action,
        child: Row(
          spacing: 10,
          children: [
            if (glyph != null)
              GlyphIcon(glyph, size: 17, color: cs.onSurfaceVariant),
            Expanded(
              child: Text(
                label,
                style: AppTextStyle.subheadline
                    .of(context, emphasized: active || glyph != null)
                    .copyWith(color: fg),
              ),
            ),
            if (dirty) GlyphIcon(AppGlyphs.edit, size: 14, color: cs.primary),
            if (open != null)
              GlyphIcon(
                open ? AppGlyphs.chevronDown : AppGlyphs.chevronForward,
                size: 13,
                color: cs.onSurfaceVariant,
              ),
          ],
        ),
      );
    }

    Widget scene(String id) => id == 'DNS'
        ? row(id, 'DNS', widget.onDns)
        : row(
            id,
            widget.title(id),
            widget.onSelect == null
                ? null
                : () {
                    if (query.isNotEmpty) {
                      search.clear();
                      setState(() => query = '');
                    }
                    widget.onSelect!(id);
                  },
            glyph: id == 'Default' ? AppGlyphs.split : null,
            dirty: widget.dirty.contains(id),
          );
    final available = {...widget.available, if (widget.onDns != null) 'DNS'};
    final results = <Widget>[];
    if (query.isNotEmpty) {
      for (final id in [
        'Default',
        for (final group in groups) ...group.scenes,
      ]) {
        if (available.contains(id) &&
            '${widget.title(id)} $id'.toLowerCase().contains(query)) {
          results.add(scene(id));
        }
      }
      if (results.isEmpty) results.add(const Text('没有匹配的场景'));
    } else {
      if (widget.available.contains('Default')) results.add(scene('Default'));
      for (final group in groups) {
        final ids = group.scenes.where(available.contains).toList();
        if (ids.isEmpty) continue;
        final current = ids.contains(widget.selected);
        final open = current ? !collapsed : expanded.contains(group.id);
        results.add(
          row(
            group.id,
            group.title,
            () {
              if (current) setState(() => collapsed = open);
              if (expanded.contains(group.id) == open) {
                ref
                    .read(myPlanRoutingExpandedGroupsProvider.notifier)
                    .toggle(group.id);
              }
            },
            glyph: switch (group.id) {
              'basic_cn' => AppGlyphs.verified,
              'ai_overseas' => AppGlyphs.sparkle,
              'google_services' => AppGlyphs.proxies,
              'work_dev' => AppGlyphs.profiles,
              _ => AppGlyphs.devices,
            },
            open: open,
            dirty: !open && ids.any(widget.dirty.contains),
          ),
        );
        if (open) {
          results.add(
            Padding(
              padding: const EdgeInsets.only(left: 20),
              child: DecoratedBox(
                decoration: BoxDecoration(
                  border: Border(left: BorderSide(color: cs.outlineVariant)),
                ),
                child: Padding(
                  padding: const EdgeInsets.only(left: 8),
                  child: Column(children: ids.map(scene).toList()),
                ),
              ),
            ),
          );
        }
      }
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SearchField(
          key: const Key('route_search'),
          fill: cs.surfaceContainerLow,
          controller: search,
          hintText: '查找场景',
          onChanged: (value) =>
              setState(() => query = value.trim().toLowerCase()),
        ),
        const SizedBox(height: 12),
        if (widget.sidebar)
          ConstrainedBox(
            constraints: BoxConstraints(
              maxHeight: (MediaQuery.sizeOf(context).height * .5).clamp(
                220.0,
                520.0,
              ),
            ),
            child: SingleChildScrollView(
              key: const Key('route_scene_scroll'),
              primary: false,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: results,
              ),
            ),
          )
        else
          ...results,
      ],
    );
  }
}

class _RouteDots extends CustomPainter {
  const _RouteDots(this.color);
  final Color color;
  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint()..color = color;
    for (double x = 8; x < size.width; x += 16) {
      for (double y = 8; y < size.height; y += 16) {
        canvas.drawCircle(Offset(x, y), 1, paint);
      }
    }
  }

  @override
  bool shouldRepaint(_RouteDots oldDelegate) => color != oldDelegate.color;
}

class _RouteArrow extends CustomPainter {
  const _RouteArrow(this.color);
  final Color color;
  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint()..color = color;
    final from = size.centerLeft(Offset.zero);
    final to = size.centerRight(Offset.zero);
    canvas.drawCircle(from, 2, paint);
    paint.strokeWidth = 1.2;
    canvas.drawLine(from, to, paint);
    canvas.drawLine(to - const Offset(4, 4), to, paint);
    canvas.drawLine(to - const Offset(4, -4), to, paint);
  }

  @override
  bool shouldRepaint(_RouteArrow oldDelegate) => color != oldDelegate.color;
}

class _RouteFork extends CustomPainter {
  const _RouteFork(
    this.colors,
    this.part,
    this.inset,
    this.spacing,
    this.cols,
    this.gap,
    this.selected,
  );
  final ColorScheme colors;
  final int part, cols, selected;
  final double inset, spacing, gap;
  @override
  void paint(Canvas canvas, Size size) {
    final from =
        inset +
        (size.width - 2 * inset + spacing) * (part + .5) / 3 -
        spacing / 2;
    final mid = size.height * .46;
    for (final i in [
      for (int i = 0; i < cols; i++)
        if (i != selected) i,
      if (selected >= 0 && selected < cols) selected,
    ]) {
      final to = (size.width + gap) * (i + .5) / cols - gap / 2;
      final radius = ((to - from) / 2).clamp(-mid * .38, mid * .38);
      final path = Path()
        ..moveTo(from, 0)
        ..lineTo(from, mid - radius.abs())
        ..quadraticBezierTo(from, mid, from + radius, mid)
        ..lineTo(to - radius, mid)
        ..quadraticBezierTo(to, mid, to, mid + radius.abs())
        ..lineTo(to, size.height);
      final paint = Paint()
        ..color = i == selected ? colors.primary : colors.outlineVariant
        ..style = PaintingStyle.stroke
        ..strokeWidth = i == selected ? 1.6 : 1.2;
      canvas.drawPath(path, paint);
      canvas.drawCircle(
        Offset(to, size.height),
        2.3,
        paint..style = PaintingStyle.fill,
      );
    }
  }

  @override
  bool shouldRepaint(_RouteFork oldDelegate) => true;
}
