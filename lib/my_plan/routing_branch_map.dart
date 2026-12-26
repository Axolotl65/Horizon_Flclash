part of 'routing_tree_view.dart';

List<({String id, String title, List<String> scenes})> _routingGroups(
  MyPlanRoutingStrings strings,
) => [
  (
    id: 'basic_cn',
    title: strings.advancedGroupBasic,
    scenes: const ['AdBlock', 'CN-Direct'],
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

const _rootKey = 'default';
const _basicScenes = ['YouTube', 'Media', 'AdBlock', 'CDN'];

MyPlanSceneRoute _destination(MyPlanRoutingTree tree, String key) {
  if (key == _rootKey) {
    return MyPlanSceneRoute(
      action: 'custom',
      outboundId: tree.effectiveDefaultOutboundId,
    );
  }
  if (!key.startsWith('custom_')) return tree.sceneOf(key);
  final group = tree.customRuleGroups.firstWhere(
    (g) => 'custom_${g.id}' == key,
  );
  return MyPlanSceneRoute(action: group.action, outboundId: group.outboundId);
}

MyPlanRoutingTree _withDestination(
  MyPlanRoutingTree tree,
  String key,
  MyPlanSceneRoute route,
) {
  if (key == _rootKey) return tree.withDefaultOutbound(route.outboundId);
  if (!key.startsWith('custom_')) return tree.withScene(key, route);
  final group = tree.customRuleGroups.firstWhere(
    (g) => 'custom_${g.id}' == key,
  );
  return tree.withCustomRuleGroup(
    group.copyWith(action: route.action, outboundId: route.outboundId),
  );
}

// Keep only edited destinations. Profile edits and server refreshes supply a fresh base.
class MyPlanRoutingDraft {
  final routes = RouteDraft();
  final changes = <String, MyPlanSceneRoute>{};

  bool valid(MyPlanRoutingTree tree, bool advanced, String key) {
    if (!advanced && key != _rootKey && !_basicScenes.contains(key)) {
      return false;
    }
    if (key.startsWith('custom_') &&
        !tree.customRuleGroups.any((g) => 'custom_${g.id}' == key)) {
      return false;
    }
    final route = changes[key]!;
    return route.action != 'custom' ||
        tree.selectableOutbounds.any((ob) => ob.id == route.outboundId);
  }

  MyPlanRoutingTree apply(MyPlanRoutingTree tree, bool advanced) {
    for (final entry in changes.entries) {
      if (valid(tree, advanced, entry.key)) {
        tree = _withDestination(tree, entry.key, entry.value);
      }
    }
    return tree;
  }
}

class _RoutingBranchMap extends StatefulWidget {
  const _RoutingBranchMap({
    required this.tree,
    required this.nodes,
    required this.advanced,
    required this.desktop,
    required this.expanded,
    required this.toggle,
    required this.changes,
    required this.choose,
  });
  final MyPlanRoutingTree tree;
  final List<MyPlanNodeSummary> nodes;
  final bool advanced, desktop;
  final Set<String> expanded, changes;
  final ValueChanged<String> toggle;
  final void Function(String, MyPlanSceneRoute)? choose;
  @override
  State<_RoutingBranchMap> createState() => _RoutingBranchMapState();
}

class _RoutingBranchMapState extends State<_RoutingBranchMap> {
  String? open;
  bool more = false;
  final target = GlobalKey(), panel = GlobalKey();
  final anchor = GlobalKey();
  void _close() {
    final context = anchor.currentContext;
    if (context != null) {
      Focus.of(context).requestFocus();
      Scrollable.ensureVisible(
        context,
        alignmentPolicy: ScrollPositionAlignmentPolicy.keepVisibleAtStart,
      );
    }
    setState(() {
      open = null;
      more = false;
    });
  }

  MyPlanRoutingTree get tree => widget.tree;
  MyPlanRoutingStrings get s => myPlanRoutingStrings(context);
  ColorScheme get colors => context.colorScheme;
  TextStyle get title => AppTextStyle.subheadline
      .of(context, emphasized: true)
      .copyWith(color: colors.onSurface);
  TextStyle get caption => AppTextStyle.caption1
      .of(context)
      .copyWith(color: colors.onSurfaceVariant);
  static const shape = RoundedRectangleBorder(
    borderRadius: BorderRadius.all(Radius.circular(10)),
  );

  String _name(String key) {
    if (key.startsWith('custom_')) {
      return tree.customRuleGroups
          .firstWhere((g) => 'custom_${g.id}' == key)
          .name;
    }
    return key == _rootKey
        ? s.defaultOutboundTitle
        : formatMyPlanSceneLabel(key, isZh: s.isZh);
  }

  String _label(String key, MyPlanSceneRoute route) =>
      _routeLabel(tree, key, s, route);
  Widget _fork(
    Widget child, {
    required bool last,
    double top = 32,
    double inset = 20,
  }) => Stack(
    children: [
      Positioned(
        left: inset,
        top: 0,
        bottom: 0,
        width: 16,
        child: CustomPaint(
          painter: _ForkPainter(colors.outlineVariant, top, last),
        ),
      ),
      Padding(
        padding: EdgeInsets.only(left: inset + 20),
        child: child,
      ),
    ],
  );

  Widget _options(String key, MyPlanSceneRoute current) {
    final root = key == _rootKey;
    final ads = key == 'AdBlock';
    final profiles = [
      for (final ob in tree.selectableOutbounds)
        MyPlanSceneRoute(action: 'custom', outboundId: ob.id),
    ];
    const direct = MyPlanSceneRoute(action: 'direct');
    const reject = MyPlanSceneRoute(action: 'reject');
    final secondary = ads ? profiles : [direct, reject];
    final expandable = !root && secondary.any((r) => r != current);
    final options = [
      if (!root) const MyPlanSceneRoute(),
      if (ads) ...[reject, direct] else ...profiles,
      if (!root)
        for (final r in secondary)
          if (more || r == current) r,
    ];
    final wide = widget.desktop;
    Widget item(Widget child, {required bool last}) =>
        wide ? child : _fork(child, last: last, top: 24, inset: 10);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (!options.contains(current))
          Text(
            _label(key, current),
            style: caption.copyWith(color: colors.error),
          ),
        for (final route in options)
          item(
            _choiceButton(
              context,
              key,
              route,
              label: ads && route == reject
                  ? (s.isZh ? '始终拦截' : 'Always block')
                  : _label(key, route),
              selected: route == current,
              target: wide && route == current ? target : null,
              icons: wide,
              onPressed: widget.choose == null
                  ? null
                  : () {
                      widget.choose!(key, route);
                      if (wide) {
                        setState(() => more = false);
                      } else {
                        _close();
                      }
                    },
            ),
            last: route == options.last && !expandable,
          ),
        if (expandable)
          item(
            PressSurface(
              key: const Key('route_more'),
              fill: const Color(0x00000000),
              shape: shape,
              minimum: const BoxConstraints(minHeight: 48),
              padding: const EdgeInsets.symmetric(horizontal: 12),
              onPressed: () => setState(() => more = !more),
              child: Row(
                spacing: 6,
                children: [
                  Flexible(
                    child: Text(
                      more
                          ? (s.isZh ? '收起' : 'Less')
                          : (s.isZh ? '其他方式' : 'Other options'),
                      style: caption,
                    ),
                  ),
                  GlyphIcon(
                    more ? AppGlyphs.chevronUp : AppGlyphs.chevronDown,
                    size: 15,
                    color: colors.onSurfaceVariant,
                  ),
                ],
              ),
            ),
            last: true,
          ),
      ],
    );
  }

  Widget _icon(String key, Color color) {
    if (key == _rootKey) {
      return DecoratedBox(
        decoration: BoxDecoration(
          shape: BoxShape.circle,
          color: colors.primary,
        ),
        child: Padding(
          padding: const EdgeInsets.all(10),
          child: GlyphIcon(AppGlyphs.split, size: 20, color: colors.onPrimary),
        ),
      );
    }
    return GlyphIcon(_routeIcon(key), size: 17, color: color);
  }

  Widget _changed(Color color) => Semantics(
    label: s.isZh ? '待保存' : 'Unsaved',
    child: GlyphIcon(AppGlyphs.edit, size: 14, color: color),
  );

  Widget _horizontal() {
    final key = _basicScenes.contains(open) ? open! : _basicScenes.first;
    final step =
        74.0 +
        (MediaQuery.textScalerOf(context).scale(15) - 15).clamp(
              0,
              double.infinity,
            ) *
            2;
    final rootLabel = _routeLabel(tree, _rootKey, s);
    return Row(
      key: const Key('route_map_horizontal'),
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Expanded(
          flex: 25,
          child: Padding(
            padding: EdgeInsets.only(top: step * 2 - 34),
            child: Row(
              children: [
                ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 194),
                  child: PressSurface(
                    key: const Key('route_branch_default'),
                    shape: shape,
                    fill: const Color(0x00000000),
                    padding: const EdgeInsets.symmetric(horizontal: 8),
                    minimum: const BoxConstraints(minHeight: 68),
                    onPressed:
                        widget.choose == null ||
                            tree.selectableOutbounds.isEmpty
                        ? null
                        : () async {
                            setState(() => more = false);
                            final next = await _pickDefaultRoute(context, tree);
                            if (mounted && next != null) {
                              widget.choose?.call(_rootKey, next);
                            }
                          },
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      spacing: 8,
                      children: [
                        _icon(_rootKey, colors.primary),
                        Flexible(
                          child: Column(
                            mainAxisSize: MainAxisSize.min,
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                _name(_rootKey),
                                style: caption,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                              ),
                              Text(
                                rootLabel,
                                style: title,
                                maxLines: 2,
                                overflow: TextOverflow.ellipsis,
                              ),
                            ],
                          ),
                        ),
                        if (widget.changes.contains(_rootKey))
                          _changed(colors.primary),
                        if (tree.selectableOutbounds.isNotEmpty)
                          GlyphIcon(
                            AppGlyphs.chevronDown,
                            size: 16,
                            color: colors.onSurface,
                          ),
                      ],
                    ),
                  ),
                ),
                Expanded(
                  child: Container(height: 1, color: colors.outlineVariant),
                ),
              ],
            ),
          ),
        ),
        Expanded(
          flex: 39,
          child: CustomPaint(
            painter: _SceneForks(colors.outlineVariant),
            child: Padding(
              padding: const EdgeInsets.only(left: 32),
              child: Column(
                children: [
                  for (final scene in _basicScenes)
                    SizedBox(
                      height: step,
                      child: Center(child: _scene(scene, scene == key)),
                    ),
                ],
              ),
            ),
          ),
        ),
        Expanded(
          flex: 36,
          child: CustomPaint(
            key: panel,
            painter: _SelectionLine(
              panel,
              target,
              colors.primary,
              step * (_basicScenes.indexOf(key) + .5),
            ),
            child: Padding(
              padding: const EdgeInsets.only(left: 52),
              child: ConstrainedBox(
                constraints: BoxConstraints(
                  minHeight: step * _basicScenes.length,
                ),
                child: Align(
                  alignment: Alignment.topLeft,
                  child: Surface(
                    color: SurfaceLevel.block.colorOf(colors),
                    shape: const RoundedRectangleBorder(
                      borderRadius: BorderRadius.all(Radius.circular(18)),
                    ),
                    child: Padding(
                      padding: const EdgeInsets.all(10),
                      child: _options(key, _destination(tree, key)),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ],
    );
  }

  Widget _scene(String key, bool active) {
    final color = active ? colors.onPrimary : colors.onSurfaceVariant;
    return PressSurface(
      key: Key('route_branch_$key'),
      selected: active,
      shape: shape,
      fill: active ? colors.primary : const Color(0x00000000),
      minimum: const BoxConstraints(minHeight: 52),
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 6),
      onPressed: () => setState(() {
        open = key;
        more = false;
      }),
      child: Row(
        spacing: 8,
        children: [
          _icon(key, color),
          Expanded(
            child: Text(
              _name(key),
              style: active ? title.copyWith(color: color) : title,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
            ),
          ),
          if (widget.changes.contains(key))
            _changed(active ? color : colors.primary),
          Expanded(
            child: active
                ? const SizedBox.shrink()
                : Text(
                    _label(key, _destination(tree, key)),
                    style: caption,
                    textAlign: TextAlign.end,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                  ),
          ),
          if (active)
            RotatedBox(
              quarterTurns: 1,
              child: GlyphIcon(AppGlyphs.arrowUp, size: 17, color: color),
            )
          else
            GlyphIcon(AppGlyphs.chevronForward, size: 15, color: color),
        ],
      ),
    );
  }

  Widget _branch(String key, {bool last = false}) {
    final root = key == _rootKey;
    final current = _destination(tree, key);
    final active = open == key;
    final blocked = key == 'AI-Anthropic' && tree.anthropicGuard.autoBlocked;
    final failClosed =
        key == 'AI-Anthropic' &&
        current.action == 'custom' &&
        !(tree.outboundById(current.outboundId)?.egressFallbackEnabled ??
            false);
    final branch = Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Semantics(
          expanded: active,
          child: PressSurface(
            key: Key('route_branch_$key'),
            fill: const Color(0x00000000),
            shape: shape,
            minimum: const BoxConstraints(minHeight: 64),
            onPressed:
                widget.choose == null ||
                    (root && tree.selectableOutbounds.isEmpty)
                ? null
                : () => setState(() {
                    open = active ? null : key;
                    more = false;
                  }),
            child: LayoutBuilder(
              key: active ? anchor : null,
              builder: (context, box) => Row(
                spacing: 6,
                children: [
                  if (root || box.maxWidth >= 228)
                    _icon(
                      key,
                      active ? colors.primary : colors.onSurfaceVariant,
                    ),
                  ConstrainedBox(
                    constraints: BoxConstraints(
                      maxWidth: active
                          ? box.maxWidth - 100
                          : (box.maxWidth - (root ? 84 : 64)) * .48,
                    ),
                    child: Text(
                      _name(key),
                      style: active
                          ? title.copyWith(color: colors.primary)
                          : title,
                    ),
                  ),
                  if (widget.changes.contains(key)) _changed(colors.primary),
                  if (active) ...[
                    const Spacer(),
                    GlyphIcon(
                      AppGlyphs.chevronUp,
                      size: 16,
                      color: colors.primary,
                    ),
                  ] else ...[
                    Expanded(
                      child: root
                          ? const SizedBox.shrink()
                          : Container(height: 1, color: colors.outlineVariant),
                    ),
                    ConstrainedBox(
                      constraints: BoxConstraints(
                        maxWidth: (box.maxWidth - (root ? 84 : 64)) * .52,
                        minHeight: 44,
                      ),
                      child: Surface(
                        color: colors.surfaceContainerHighest,
                        shape: shape,
                        child: Padding(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 8,
                            vertical: 6,
                          ),
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            spacing: 4,
                            children: [
                              Flexible(
                                child: Text(
                                  _label(key, current),
                                  style: title,
                                  maxLines: 2,
                                  overflow: TextOverflow.ellipsis,
                                ),
                              ),
                              if (!root || tree.selectableOutbounds.isNotEmpty)
                                GlyphIcon(
                                  AppGlyphs.chevronDown,
                                  size: 14,
                                  color: colors.onSurfaceVariant,
                                ),
                            ],
                          ),
                        ),
                      ),
                    ),
                  ],
                ],
              ),
            ),
          ),
        ),
        if (blocked)
          MyPlanAnthropicBlockedCallout(guard: tree.anthropicGuard, strings: s)
        else if (failClosed)
          MyPlanFailClosedBadge(label: s.failClosedBadge),
        if (active) _options(key, current),
      ],
    );
    return root
        ? branch
        : _fork(branch, last: last, inset: widget.advanced ? 10 : 20);
  }

  @override
  Widget build(BuildContext context) {
    final groups = [
      ..._routingGroups(s),
      if (tree.customRuleGroups.isNotEmpty)
        (
          id: 'custom_rules',
          title: s.advancedGroupCustomRules,
          scenes: [for (final g in tree.customRuleGroups) 'custom_${g.id}'],
        ),
    ];
    final branches = Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (widget.advanced)
          for (final g in groups)
            _fork(
              Column(
                children: [
                  PressSurface(
                    key: Key('map_group_${g.id}'),
                    shape: shape,
                    fill: const Color(0x00000000),
                    minimum: const BoxConstraints(minHeight: 56),
                    onPressed: () => widget.toggle(g.id),
                    child: Row(
                      spacing: 8,
                      children: [
                        GlyphIcon(
                          widget.expanded.contains(g.id)
                              ? AppGlyphs.chevronDown
                              : AppGlyphs.chevronForward,
                          size: 16,
                          color: colors.onSurfaceVariant,
                        ),
                        Expanded(child: Text(g.title, style: title)),
                        Text('${g.scenes.length}', style: caption),
                      ],
                    ),
                  ),
                  if (widget.expanded.contains(g.id))
                    for (final key in g.scenes)
                      _branch(key, last: key == g.scenes.last),
                ],
              ),
              last: g == groups.last,
              inset: 12,
              top: 28,
            )
        else ...[
          for (final key in _basicScenes)
            _branch(key, last: key == _basicScenes.last),
        ],
      ],
    );
    return Focus(
      canRequestFocus: false,
      onKeyEvent: (_, event) {
        if (event.logicalKey != LogicalKeyboardKey.escape ||
            (widget.desktop ? !more : open == null)) {
          return KeyEventResult.ignored;
        }
        if (widget.desktop) {
          setState(() => more = false);
        } else {
          _close();
        }
        return KeyEventResult.handled;
      },
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (widget.desktop)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 16),
              child: _horizontal(),
            )
          else
            Column(
              key: const Key('route_map_vertical'),
              children: [_branch(_rootKey), branches],
            ),
          if (!widget.advanced) _ManagedSettings(tree: tree),
        ],
      ),
    );
  }
}

class _ForkPainter extends CustomPainter {
  const _ForkPainter(this.color, this.top, this.last);
  final Color color;
  final double top;
  final bool last;
  @override
  void paint(Canvas canvas, Size size) {
    final path = Path()
      ..moveTo(0, 0)
      ..lineTo(0, top - 12)
      ..quadraticBezierTo(0, top, 12, top)
      ..lineTo(size.width, top);
    if (!last) {
      path
        ..moveTo(0, top - 12)
        ..lineTo(0, size.height);
    }
    canvas.drawPath(
      path,
      Paint()
        ..color = color
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1,
    );
  }

  @override
  bool shouldRepaint(_ForkPainter old) =>
      old.color != color || old.top != top || old.last != last;
}

String _routeLabel(
  MyPlanRoutingTree tree,
  String key,
  MyPlanRoutingStrings s, [
  MyPlanSceneRoute? override,
]) {
  final route = override ?? _destination(tree, key);
  return switch (route.action) {
    'custom' => s.routeName(tree, route.outboundId),
    'direct' ||
    'reject' => formatMyPlanSceneActionLabel(route.action, isZh: s.isZh),
    _ => s.inheritedDestination(key),
  };
}

Glyph _routeIcon(String key) => switch (key) {
  _rootKey => AppGlyphs.split,
  'YouTube' => AppGlyphs.playPause(0),
  'Media' => AppGlyphs.photos,
  'AdBlock' => AppGlyphs.verified,
  'CDN' => AppGlyphs.dns,
  _ => AppGlyphs.layers,
};

Widget _choiceButton(
  BuildContext context,
  String key,
  MyPlanSceneRoute route, {
  required String label,
  required bool selected,
  required VoidCallback? onPressed,
  GlobalKey? target,
  bool icons = false,
}) {
  final colors = context.colorScheme;
  final color = selected ? colors.onPrimaryContainer : colors.onSurface;
  return PressSurface(
    key: Key('route_choice_${key}_${route.action}_${route.outboundId}'),
    selected: selected,
    fill: selected ? colors.primaryContainer : const Color(0x00000000),
    shape: _RoutingBranchMapState.shape,
    minimum: const BoxConstraints(minHeight: 48),
    padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 7),
    onPressed: onPressed,
    child: Row(
      key: target,
      spacing: 9,
      children: [
        if (icons)
          GlyphIcon(
            switch (route.action) {
              'custom' => AppGlyphs.pin,
              'inherit' => AppGlyphs.redo,
              'reject' => AppGlyphs.block,
              _ => AppGlyphs.openExternal,
            },
            size: 16,
            color: selected ? color : colors.onSurfaceVariant,
          ),
        Expanded(
          child: Text(
            label,
            style: AppTextStyle.subheadline
                .of(context, emphasized: true)
                .copyWith(color: color),
          ),
        ),
        if (selected) GlyphIcon(AppGlyphs.check, size: 16, color: color),
      ],
    ),
  );
}

Future<MyPlanSceneRoute?> _pickDefaultRoute(
  BuildContext context,
  MyPlanRoutingTree tree,
) {
  final strings = myPlanRoutingStrings(context);
  return showFloatingDialog<MyPlanSceneRoute>(
    context: context,
    child: AlertDialog(
      title: strings.defaultOutboundTitle,
      child: Builder(
        builder: (dialog) => Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (tree.selectableOutbounds.isEmpty)
              Text(strings.isZh ? '暂无线路' : 'No routes'),
            for (final ob in tree.selectableOutbounds)
              _choiceButton(
                context,
                _rootKey,
                MyPlanSceneRoute(action: 'custom', outboundId: ob.id),
                label: ob.name,
                selected: ob.id == tree.effectiveDefaultOutboundId,
                onPressed: () => Navigator.of(
                  dialog,
                ).pop(MyPlanSceneRoute(action: 'custom', outboundId: ob.id)),
              ),
          ],
        ),
      ),
    ),
  );
}

class _ManagedSettings extends StatelessWidget {
  const _ManagedSettings({required this.tree});
  final MyPlanRoutingTree tree;
  @override
  Widget build(BuildContext context) {
    final s = myPlanRoutingStrings(context);
    final colors = context.colorScheme;
    final title = s.isZh ? '管理员设置' : 'Managed settings';

    String managedLabel(String key) {
      final route = tree.adminBaseline?.sceneOf(key);
      // Administrator and personal routes can share an ID. Only the server
      // resolves the administrator's profiles and their availability.
      if (route?.action == 'custom') {
        return s.isZh ? '由管理员指定' : 'Admin assigned';
      }
      return _routeLabel(tree, key, s, route);
    }

    return Align(
      alignment: Alignment.centerLeft,
      child: PressSurface(
        key: const Key('narrow_admin_managed_summary'),
        shape: _RoutingBranchMapState.shape,
        fill: const Color(0x00000000),
        minimum: const BoxConstraints(minHeight: 48),
        padding: const EdgeInsets.symmetric(horizontal: 6),
        onPressed: () => showFloatingDialog<void>(
          context: context,
          child: AlertDialog(
            title: title,
            child: Column(
              children: [
                for (final key in myPlanNormalHiddenSceneKeys)
                  Padding(
                    padding: const EdgeInsets.symmetric(vertical: 10),
                    child: Row(
                      spacing: 8,
                      children: [
                        Expanded(
                          child: Text(
                            formatMyPlanSceneLabel(key, isZh: s.isZh),
                          ),
                        ),
                        Flexible(
                          child:
                              key == 'AI-Anthropic' &&
                                  tree.anthropicGuard.autoBlocked
                              ? Text(
                                  s.anthropicAutoBlockedBadge,
                                  style: TextStyle(color: colors.error),
                                )
                              : Text(
                                  managedLabel(key),
                                  textAlign: TextAlign.end,
                                ),
                        ),
                      ],
                    ),
                  ),
              ],
            ),
          ),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          spacing: 7,
          children: [
            GlyphIcon(AppGlyphs.lock, size: 14, color: colors.onSurfaceVariant),
            Flexible(
              child: Text(
                '$title (${myPlanNormalHiddenSceneKeys.length})',
                style: AppTextStyle.caption1
                    .of(context)
                    .copyWith(color: colors.onSurfaceVariant),
              ),
            ),
            GlyphIcon(
              AppGlyphs.chevronForward,
              size: 14,
              color: colors.onSurfaceVariant,
            ),
          ],
        ),
      ),
    );
  }
}

class _SceneForks extends CustomPainter {
  const _SceneForks(this.color);
  final Color color;
  @override
  void paint(Canvas canvas, Size size) {
    final step = size.height / _basicScenes.length;
    final top = step / 2, bottom = size.height - top;
    final path = Path()
      ..moveTo(32, top)
      ..lineTo(18, top)
      ..quadraticBezierTo(0, top, 0, top + 18)
      ..lineTo(0, bottom - 18)
      ..quadraticBezierTo(0, bottom, 18, bottom)
      ..lineTo(32, bottom);
    for (var i = 1; i < _basicScenes.length - 1; i++) {
      path
        ..moveTo(0, top + step * i)
        ..relativeLineTo(32, 0);
    }
    canvas.drawPath(
      path,
      Paint()
        ..color = color
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1,
    );
  }

  @override
  bool shouldRepaint(_SceneForks old) => old.color != color;
}

class _SelectionLine extends CustomPainter {
  const _SelectionLine(this.panel, this.target, this.color, this.start);
  final GlobalKey panel, target;
  final Color color;
  final double start;
  @override
  void paint(Canvas canvas, Size size) {
    final row = target.currentContext?.findRenderObject() as RenderBox?;
    if (row == null) return;
    final end = row
        .localToGlobal(
          row.size.center(Offset.zero),
          ancestor: panel.currentContext!.findRenderObject(),
        )
        .dy;
    canvas.drawPath(
      Path()
        ..moveTo(0, start)
        ..cubicTo(26, start, 26, end, 52, end),
      Paint()
        ..color = color
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.5,
    );
  }

  @override
  bool shouldRepaint(_SelectionLine old) => true;
}
