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
      for (final id in available) {
        if ('${widget.title(id)} $id'.toLowerCase().contains(query)) {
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

class _DestinationMap extends StatelessWidget {
  const _DestinationMap({
    required this.scene,
    required this.options,
    required this.saving,
  });

  final String scene;
  final List<(String, String, bool, VoidCallback)> options;
  final bool saving;

  @override
  Widget build(BuildContext context) {
    final cs = context.colorScheme;
    return Padding(
      key: const Key('route_destinations'),
      padding: const EdgeInsets.fromLTRB(6, 16, 6, 0),
      child: Column(
        children: [
          Text(scene, style: AppTextStyle.headline.of(context)),
          SizedBox(
            height: 34,
            width: double.infinity,
            child: CustomPaint(
              painter: _BranchLines(
                options.length,
                options.indexWhere((item) => item.$3),
                cs.primary,
                cs.outlineVariant,
              ),
            ),
          ),
          IntrinsicHeight(
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                for (final (id, label, selected, action) in options)
                  Expanded(
                    child: Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 4),
                      child: PressSurface(
                        key: Key(id),
                        selected: selected,
                        shape: _routeShape,
                        side: BorderSide(
                          color: selected ? cs.primary : cs.outlineVariant,
                        ),
                        fill: selected
                            ? cs.primary
                            : SurfaceLevel.card.colorOf(cs),
                        minimum: const BoxConstraints(minHeight: 50),
                        padding: const EdgeInsets.symmetric(
                          horizontal: 5,
                          vertical: 8,
                        ),
                        onPressed: saving ? null : action,
                        child: Row(
                          mainAxisAlignment: MainAxisAlignment.center,
                          spacing: 4,
                          children: [
                            if (selected)
                              GlyphIcon(
                                AppGlyphs.check,
                                size: 14,
                                color: cs.onPrimary,
                              ),
                            Flexible(
                              child: Text(
                                label,
                                textAlign: TextAlign.center,
                                style: AppTextStyle.subheadline
                                    .of(context, emphasized: selected)
                                    .copyWith(
                                      color: selected
                                          ? cs.onPrimary
                                          : cs.onSurface,
                                    ),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _BranchLines extends CustomPainter {
  const _BranchLines(this.count, this.selected, this.active, this.inactive);

  final int count, selected;
  final Color active, inactive;

  @override
  void paint(Canvas canvas, Size size) {
    final center = size.width / 2;
    final pen = Paint()
      ..style = PaintingStyle.stroke
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round;
    void branch(int index, Color color, double stroke) {
      final x = size.width * (index + .5) / count;
      final line = Path()
        ..moveTo(center, 5)
        ..cubicTo(center, 24, x, 9, x, size.height);
      canvas.drawPath(
        line,
        pen
          ..color = color
          ..strokeWidth = stroke,
      );
    }

    for (var i = 0; i < count; i++) {
      if (i != selected) branch(i, inactive, 1.5);
    }
    if (selected >= 0) branch(selected, active, 2.2);
  }

  @override
  bool shouldRepaint(_BranchLines old) =>
      old.selected != selected ||
      old.count != count ||
      old.active != active ||
      old.inactive != inactive;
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

    paint.strokeWidth = 1.2;
    canvas.drawLine(from, to, paint);
    canvas.drawLine(to - const Offset(4, 4), to, paint);
    canvas.drawLine(to - const Offset(4, -4), to, paint);
  }

  @override
  bool shouldRepaint(_RouteArrow oldDelegate) => color != oldDelegate.color;
}

class _ManagedScenes extends StatefulWidget {
  const _ManagedScenes({
    required this.wide,
    required this.selected,
    required this.available,
    required this.title,
    required this.onSelect,
  });

  final bool wide;
  final String selected;
  final Set<String> available;
  final String Function(String) title;
  final ValueChanged<String> onSelect;

  @override
  State<_ManagedScenes> createState() => _ManagedScenesState();
}

class _ManagedScenesState extends State<_ManagedScenes> {
  final active = GlobalKey();

  @override
  void initState() {
    super.initState();
    reveal();
  }

  @override
  void didUpdateWidget(_ManagedScenes oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.selected != widget.selected ||
        oldWidget.wide != widget.wide) {
      reveal();
    }
  }

  void reveal() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final context = active.currentContext;
      if (context == null) return;
      Scrollable.of(
        context,
      ).position.ensureVisible(context.findRenderObject()!, alignment: .5);
    });
  }

  @override
  Widget build(BuildContext context) {
    final cs = context.colorScheme;
    final wide = widget.wide;
    final strings = myPlanRoutingStrings(context);
    final available = widget.available;
    final children = <Widget>[];

    Widget tile(String id) {
      final selected = id == widget.selected;
      final color = !selected
          ? cs.onSurface
          : wide
          ? cs.primary
          : cs.onPrimary;
      final label = Text(
        widget.title(id),
        style: (wide ? AppTextStyle.subheadline : AppTextStyle.footnote)
            .of(context, emphasized: selected)
            .copyWith(color: color),
      );
      return PressSurface(
        key: Key('scene_$id'),
        selected: selected,
        minimum: BoxConstraints(minHeight: wide ? 45 : 36),
        shape: wide
            ? RoundedRectangleBorder(borderRadius: BorderRadius.circular(14))
            : const StadiumBorder(),
        fill: !selected
            ? const Color(0x00000000)
            : wide
            ? cs.primary.withValues(alpha: .10)
            : cs.primary,
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
        onPressed: () => widget.onSelect(id),
        child: KeyedSubtree(
          key: selected ? active : null,
          child: wide
              ? Row(
                  spacing: 10,
                  children: [
                    GlyphIcon(
                      switch (id) {
                        'Default' => AppGlyphs.split,
                        'DNS' => AppGlyphs.dns,
                        'AdBlock' => AppGlyphs.block,
                        'AI-Gemini' => AppGlyphs.star,
                        'AI-Anthropic' || 'AI-Others' => AppGlyphs.sparkle,
                        'GitHub' => AppGlyphs.code,
                        'Media' || 'YouTube' => AppGlyphs.devices,
                        'Telegram' => AppGlyphs.send,
                        'Games' => AppGlyphs.puzzle,
                        _ => AppGlyphs.language,
                      },
                      size: 16,
                      color: color,
                    ),
                    Expanded(child: label),
                  ],
                )
              : label,
        ),
      );
    }

    if (widget.available.contains('Default')) children.add(tile('Default'));
    final groups = _routingGroups(strings);
    final extra = available.difference({
      'Default',
      for (final group in groups) ...group.scenes,
    });
    for (final group in [
      ...groups.skip(1),
      groups.first,
      if (extra.isNotEmpty)
        (
          id: 'other',
          title: strings.advancedGroupOther,
          scenes: extra.toList(),
        ),
    ]) {
      final ids = group.scenes.where(available.contains).toList();
      if (ids.isEmpty) continue;
      if (wide) {
        children.add(
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 16, 4, 4),
            child: Text(
              group.title,
              style: AppTextStyle.caption1
                  .of(context, emphasized: true)
                  .copyWith(color: cs.onSurfaceVariant),
            ),
          ),
        );
      }
      children.addAll(ids.map(tile));
    }
    final scroll = SingleChildScrollView(
      key: const Key('route_scene_scroll'),
      primary: false,
      scrollDirection: wide ? Axis.vertical : Axis.horizontal,
      child: wide
          ? Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: children,
            )
          : Row(spacing: 4, children: children),
    );
    if (!wide) return scroll;
    return ConstrainedBox(
      constraints: BoxConstraints(
        maxHeight: (MediaQuery.sizeOf(context).height - 214).clamp(
          240.0,
          780.0,
        ),
      ),
      child: scroll,
    );
  }
}
