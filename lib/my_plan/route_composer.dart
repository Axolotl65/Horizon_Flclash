part of 'routing_tree_view.dart';

const _routeShape = RoundedRectangleBorder(
  borderRadius: BorderRadius.all(Radius.circular(10)),
);

class _RouteComposer extends ConsumerStatefulWidget {
  const _RouteComposer({
    this.cfShortcut,
    required this.nodes,
    required this.tree,
    required this.draft,
    required this.advanced,
    required this.list,
    required this.onOpenWeb,
    required this.save,
    required this.saveFavorite,
  });
  final Widget? cfShortcut;
  final Map<String, MyPlanNodeSummary> nodes;
  final MyPlanRoutingTree tree;
  final RouteDraft draft;
  final bool advanced, list;
  final VoidCallback? onOpenWeb;
  bool get managed => onOpenWeb != null;
  bool get readOnly => managed && tree.devicePlanVersion == null;
  final Future<bool> Function(MyPlanRoutingTree) save;
  final ValueChanged<MyPlanOutboundProfile> saveFavorite;
  @override
  ConsumerState<_RouteComposer> createState() => _RouteComposerState();
}

class _RouteComposerState extends ConsumerState<_RouteComposer> {
  RouteDraft get draft => widget.draft;
  MyPlanRoutingTree get tree => widget.tree;
  RoutePreferences get prefs => tree.preferences!;
  bool visible(String id) =>
      (id != 'Final' || widget.advanced) &&
      (widget.managed ? prefs.resolved.containsKey(id) : prefs.editable(id));
  String get scene => visible(draft.scene)
      ? draft.scene
      : visible('Default')
      ? 'Default'
      : prefs.resolved.keys.where(visible).firstOrNull ?? 'Default';
  RouteFields get choice => draft.preview(prefs, scene);
  RouteFields get intent => draft.intent(prefs, scene);
  Map<String, RoutePath> paths = {};
  String? activeProxy;
  String? get actualEntry =>
      draft.edits.isEmpty ? paths[activeProxy]?.entry : null;
  bool get autoEntry => choice['entry']?['kind'] == 'auto';
  String partTitle(String key) =>
      key == 'entry' && autoEntry && actualEntry != null ? '自动入口' : parts[key]!;
  bool saving = false;
  String? error;
  bool sources = false;
  bool selecting = false;
  bool details = false;
  String title(String id) => id == 'Default'
      ? myPlanRoutingStrings(context).defaultOutboundTitle
      : formatMyPlanSceneLabel(id, isZh: myPlanRoutingStrings(context).isZh);
  bool get conflict =>
      draft.base != null &&
      (draft.base!.revision != prefs.revision ||
          draft.base!.templateRevision != prefs.templateRevision ||
          draft.base!.policyRevision != prefs.policyRevision);
  bool get terminal =>
      choice['action'] == 'direct' || choice['action'] == 'reject';
  MyPlanRoutingTreeNodeOption? get entry => tree.nodeOptions
      .where(
        (n) =>
            n.nodeId == choice['entry']?['id'] &&
            choice['entry']?['kind'] == 'managed',
      )
      .firstOrNull;

  void change(RouteFields value) {
    setState(() {
      draft.replace(
        prefs,
        scene,
        value,
        devicePlanVersion: tree.devicePlanVersion,
      );
      error = null;
    });
  }

  RouteFields withoutPart(String key) {
    final next = {...intent}..remove(key);
    if (next['source'] == 'fixed') next.remove('source');
    return next;
  }

  void field(String key, RouteFields? value) {
    final next = value == null ? withoutPart(key) : {...intent};
    if (value != null) {
      if (terminal) next['action'] = 'custom';
      next[key] = value;
    }
    if (key == 'entry' && entry != null) {
      final access = next['access'];
      final plan = access?['entry_plan_id'] as String?;
      final selected = draft.preview(prefs, scene, override: next)['entry'];
      final newId = selected?['kind'] == 'managed'
          ? selected['id'] as String
          : null;
      if (newId != entry!.nodeId &&
          plan != null &&
          plan.isNotEmpty &&
          !isEntryPlanIntent(plan) &&
          access['xhttp_transport'] == null &&
          access['xhttp_directions'] == null &&
          (newId == null || !prefs.permitsPlan(scene, newId, 'plans', plan))) {
        next['access'] = {'protocol': 'auto'};
      }
    }
    change(next);
  }

  void source(String? type, [String? id]) {
    final next = {...intent}
      ..remove('source')
      ..remove('source_id');
    if (type != null) next['source'] = type;
    if (id != null) next['source_id'] = id;
    if (next['action'] == 'reject' || next['action'] == 'direct') {
      next.remove('action');
    }
    sources = false;
    change(next);
  }

  String describe(String key, RouteFields value) {
    if (key == 'entry' && value['kind'] == 'auto' && actualEntry != null) {
      return widget.nodes[actualEntry]?.name ??
          routePartLabel(tree, {'kind': 'managed', 'id': actualEntry});
    }
    if (key != 'access') return routePartLabel(tree, value);
    final plan = value['entry_plan_id'] as String?;
    if (plan != null && plan.isNotEmpty) {
      final plans = entry?.entryPlans ?? const <MyPlanEntryPlan>[];
      if (isEntryPlanIntent(plan)) {
        final error = plans.validateTransport((
          planId: plan,
          directions: null,
        ), zh: true);
        if (error != null) return '方案不可用';
        return switch (plan) {
          entryPlanIntentRelay => '自动中转',
          entryPlanIntentDirect => '自动直连',
          _ => '自动推荐',
        };
      }
      return plans.where((p) => p.id == plan).firstOrNull?.label ?? '方案不可用';
    }
    if (value['xhttp_transport']?['same_address'] == true) {
      return myPlanRoutingStrings(context).isZh
          ? 'XHTTP 同址双连接'
          : 'XHTTP · Same address';
    }
    if (value['xhttp_transport'] != null || value['xhttp_directions'] != null) {
      return 'XHTTP ↕';
    }
    return value['protocol'] == 'auto'
        ? '自动推荐'
        : formatMyPlanProtocolLabel(value['protocol'] as String? ?? '');
  }

  String summary(String id) => basicRouteSummary(
    tree,
    id,
    draft.preview(prefs, id),
    draft.intent(prefs, id),
    zh: myPlanRoutingStrings(context).isZh,
  );

  Widget item(
    String id,
    String label,
    VoidCallback? onTap, {
    bool selected = false,
    String? detail,
    bool dirty = false,
  }) {
    final colors = context.colorScheme;
    final fg = selected ? colors.onPrimaryContainer : colors.onSurface;
    return PressSurface(
      key: ValueKey(id),
      selected: selected,
      shape: _routeShape,
      fill: selected ? colors.primaryContainer : const Color(0x00000000),
      minimum: const BoxConstraints(minHeight: 48),
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 7),
      onPressed: saving ? null : onTap,
      child: Row(
        spacing: 6,
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  label,
                  style: AppTextStyle.subheadline
                      .of(context, emphasized: true)
                      .copyWith(color: fg),
                ),
                if (detail != null)
                  Text(
                    detail,
                    style: AppTextStyle.footnote
                        .of(context)
                        .copyWith(color: fg),
                  ),
              ],
            ),
          ),
          if (dirty) GlyphIcon(AppGlyphs.edit, size: 14, color: fg),
          if (selected) GlyphIcon(AppGlyphs.check, size: 16, color: fg),
        ],
      ),
    );
  }

  void selectScene(String id) {
    setState(() {
      draft.scene = id;
      showFallbacks = false;
      draft.expanded = id == 'Default' ? 'entry' : 'exit';
      selecting = false;
      details = false;
      sources = false;
      error = null;
    });
  }

  Widget sceneItem(String id) => item(
    'scene_$id',
    title(id),
    () => selectScene(id),
    selected: scene == id,
    dirty: draft.edits.containsKey(id),
    detail: widget.list ? summary(id) : null,
  );

  bool get readOnly =>
      widget.readOnly ||
      !prefs.editable(scene) ||
      !canProxy ||
      (widget.managed && !widget.advanced && activePart != 'exit');
  bool get canProxy => prefs.allowsAction(scene, 'custom');

  Future<void> showDns() async {
    final dns = routeFields(prefs.json['dns']);
    await showFormSheet<void>(
      context: context,
      builder: (context) => Scaffold(
        title: '订阅 DNS',
        body: ListView(
          shrinkWrap: true,
          padding: EdgeInsets.fromLTRB(16, context.contentTopPadding, 16, 24),
          children: [
            for (final (field, label) in [
              ('default', '默认线路'),
              ('direct', '国内直连'),
            ])
              DecorationListItem(
                title: Text(label),
                subtitle: Text((dns[field] as List).join('\n')),
              ),
            DecorationListItem(
              title: const Text('IPv6'),
              subtitle: Text(dns['ipv6'] == true ? '已开启' : '已关闭'),
            ),
          ],
        ),
      ),
    );
  }

  Widget scenes() {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (visible('Default')) sceneItem('Default'),
        if (prefs.json['dns'] != null)
          item('scene_DNS', 'DNS', showDns, selected: false),
        for (final id in prefs.resolved.keys)
          if (id != 'Default' && visible(id)) sceneItem(id),
      ],
    );
  }

  Iterable<(String, RouteFields)> options(String key) sync* {
    if (key == 'access') {
      final node = entry;
      if (node == null || node.fixedPlanId.isEmpty) {
        yield ('自动推荐', {'protocol': 'auto'});
      }
      for (final plan in node?.entryPlans ?? const <MyPlanEntryPlan>[]) {
        if (!prefs.permitsPlan(scene, node!.nodeId, 'plans', plan.id) ||
            node.fixedPlanId.isNotEmpty && node.fixedPlanId != plan.id) {
          continue;
        }
        yield (plan.label, {'protocol': 'auto', 'entry_plan_id': plan.id});
      }
      return;
    }
    final exit = key == 'exit';
    if (!exit) {
      yield ('自动', {'kind': 'auto'});
    } else {
      yield (
        widget.advanced || widget.managed ? '入口直出' : '线路直出',
        {'kind': 'direct', 'fallbacks': []},
      );
      if (entry?.supportsWarp == true) {
        yield ('WARP', {'kind': 'warp', 'fallbacks': []});
      }
    }
    for (final node in tree.nodeOptions) {
      if (!prefs.permits(scene, key, node.nodeId) ||
          !(exit
              ? node.canActAsEgress
              : node.canActAsEntry && node.role != 'egress')) {
        continue;
      }
      if (exit && entry?.nodeId == node.nodeId) continue;
      yield (
        node.name +
            (widget.advanced && node.routeClass == 'cn2_gia' ? ' / GIA' : ''),
        {'kind': 'managed', 'id': node.nodeId, if (exit) 'fallbacks': []},
      );
    }
    if (widget.advanced) {
      for (final node in tree.externalNodes) {
        if (exit &&
            (!node.canActAsEgress ||
                (choice['entry']?['kind'] == 'external' &&
                    choice['entry']?['id'] == node.id))) {
          continue;
        }
        yield (
          '${node.name} / 外部',
          {'kind': 'external', 'id': node.id, if (exit) 'fallbacks': []},
        );
      }
    }
  }

  bool matchesPart(String key, RouteFields active, RouteFields value) =>
      key == 'access'
      ? value['entry_plan_id'] == active['entry_plan_id'] &&
            value['protocol'] == active['protocol'] &&
            active['xhttp_transport'] == null &&
            active['xhttp_directions'] == null
      : value['kind'] == active['kind'] && value['id'] == active['id'];

  Widget basicEditor(bool wide) {
    final zh = myPlanRoutingStrings(context).isZh;
    final segment = draft.expanded == 'entry' ? 'entry' : 'exit';
    final active = routeFields(choice[segment]);
    final values = options(segment).toList();
    final editor = Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      spacing: 10,
      children: [
        Text(
          '${title(scene)}  /  ${summary(scene)}',
          style: AppTextStyle.headline.of(context),
        ),
        Wrap(
          spacing: 8,
          children: [
            if (canProxy)
              TextButton(
                onPressed: () => setState(() => sources = !sources),
                child: Text(zh ? '选择来源和去向' : 'Choose route'),
              ),
            if (canProxy && !terminal)
              TextButton.icon(
                key: const Key('route_details'),
                onPressed: () => setState(() => details = !details),
                icon: GlyphIcon(
                  details ? AppGlyphs.chevronUp : AppGlyphs.chevronDown,
                  size: 14,
                ),
                label: Text(zh ? '线路详情' : 'Route details'),
              ),
            if (intent.isNotEmpty)
              TextButton(
                key: const Key('route_reset'),
                onPressed: saving ? null : () => change({}),
                child: Text(zh ? '恢复此场景' : 'Reset scene'),
              ),
          ],
        ),
        if (sources || !canProxy) sourcePanel(),
        if (details && canProxy && !terminal) ...[
          if (options('entry').any((option) => option.$2['kind'] == 'managed'))
            Align(
              alignment: Alignment.centerLeft,
              child: SegmentedControl<String>(
                size: TonalButtonSize.compact,
                segments: [
                  ('entry', zh ? '入口' : 'Entry'),
                  ('exit', zh ? '出口' : 'Exit'),
                ],
                value: segment,
                onChanged: (part) => setState(() => draft.expanded = part),
              ),
            ),
          if (intent[segment] != null)
            item(
              'clear_$segment',
              zh ? '恢复跟随' : 'Follow route',
              () => field(segment, null),
            ),
          if (!values.any((v) => matchesPart(segment, active, v.$2)))
            Text(
              zh
                  ? '指定${parts[segment]}不可用，请重新选择'
                  : 'Selected node unavailable. Choose another node.',
            ),
          comparison(segment),
        ],
      ],
    );
    if (wide) {
      return Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        spacing: 28,
        children: [
          SizedBox(width: 218, child: scenes()),
          Expanded(child: editor),
        ],
      );
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      spacing: 10,
      children: [
        if (!widget.list)
          TextButton(
            onPressed: () => setState(() => selecting = !selecting),
            child: Text(selecting ? '收起场景' : '切换场景'),
          ),
        if (selecting || widget.list) scenes(),
        editor,
      ],
    );
  }

  Future<void> editTransport(
    MyPlanRoutingTreeNodeOption node,
    RouteFields active,
  ) async {
    final capabilities = node.xhttpCapabilities!;
    final filtered = capabilities.copyWith(
      availableRelayUplinks: capabilities.availableRelayUplinks
          .where((option) => prefs.permits(scene, 'upload', option.nodeId))
          .toList(),
    );
    final initial = active['xhttp_transport'];
    var transport = initial == null
        ? null
        : MyPlanXhttpTransport.fromJson(routeFields(initial));
    final selected = scene;
    final version = tree.devicePlanVersion;
    final result = await showFormSheet<MyPlanXhttpTransport>(
      context: context,
      builder: (context) => StatefulBuilder(
        builder: (context, update) => Scaffold(
          title: 'XHTTP 上下行',
          body: ListView(
            shrinkWrap: true,
            padding: EdgeInsets.fromLTRB(16, context.contentTopPadding, 16, 24),
            children: [
              OrthogonalXhttpTransportSection(
                capabilities: filtered,
                advanced: true,
                value: transport,
                onChanged: (value) => update(() => transport = value),
              ),
              const SizedBox(height: 16),
              TonalButton(
                label: '使用此接入',
                onPressed:
                    transport == null ||
                        filtered.validateXhttpTransport(transport, zh: true) !=
                            null
                    ? null
                    : () => Navigator.pop(context, transport),
              ),
            ],
          ),
        ),
      ),
    );
    if (!mounted ||
        result == null ||
        entry?.nodeId != node.nodeId ||
        scene != selected ||
        version != tree.devicePlanVersion ||
        readOnly) {
      return;
    }
    field('access', {'protocol': 'auto', 'xhttp_transport': result.toJson()});
  }

  Widget fallback(String label, RouteFields value, RouteFields active) {
    final fallbacks = [...?(active['fallbacks'] as List?)];
    final i = fallbacks.indexWhere(
      (e) => e['kind'] == value['kind'] && e['id'] == value['id'],
    );
    return item('fallback_${value['kind']}_${value['id']}', label, () {
      if (i < 0) {
        fallbacks.add({'id': value['id'], 'kind': value['kind']});
      } else {
        fallbacks.removeAt(i);
      }
      field('exit', {...active, 'fallbacks': fallbacks});
    }, selected: i >= 0);
  }

  void saveFavorite() {
    final route = choice;
    final exit = routeFields(route['exit']);
    final fallbacks = exit['fallbacks'] as List? ?? const [];
    widget.saveFavorite(
      MyPlanOutboundProfile.fromJson({
        'id': generateMyPlanOutboundProfileId(tree.outboundProfiles),
        'name': title(scene),
        'entry_kind': route['entry']['kind'],
        'entry_id': route['entry']['id'],
        ...routeFields(route['access']),
        'exit_mode': exit['id'] == null ? exit['kind'] : 'egress',
        if (exit['id'] != null) ...{
          'exit_kind': exit['kind'],
          'exit_id': exit['id'],
          'egress_fallback_enabled': fallbacks.isNotEmpty,
          'fallback_exits': fallbacks,
        },
      }),
    );
  }

  void fixRoute() {
    final snapshot = choice;
    change({
      'source': 'fixed',
      'action': snapshot['action'] ?? 'custom',
      if (!terminal)
        for (final part in ['entry', 'access', 'exit']) part: snapshot[part],
    });
  }

  bool get canCopy =>
      widget.advanced &&
      !terminal &&
      choice['entry']?['id'] != null &&
      prefs.deniedNode(scene, choice) == null;
  bool get hasParts =>
      const ['entry', 'access', 'exit'].any(intent.containsKey);

  List<(String, String, bool, VoidCallback)> get sourceOptions => [
    if (canProxy) ...[
      (
        'inherit',
        scene == 'Final'
            ? formatMyPlanSceneActionLabel(
                'inherit',
                isZh: myPlanRoutingStrings(context).isZh,
              )
            : '跟随推荐',
        (intent['source'] == null ||
                scene == 'Final' && intent['source'] == 'default') &&
            !terminal,
        () => source(null),
      ),
      if (scene != 'Default' && scene != 'Final')
        (
          'inherit_default',
          scene == 'CN-Direct' ? '代理 · 跟随我的默认' : '跟随我的默认',
          intent['source'] == 'default',
          () => source('default'),
        ),
      for (final rec in prefs.recommendations)
        if (rec['visible'] == true &&
            prefs.deniedNode(scene, routeFields(rec['choice'])) == null)
          (
            'recommendation_${rec['id']}',
            rec['name'] as String,
            intent['source'] == 'recommendation' &&
                intent['source_id'] == rec['id'],
            () => source('recommendation', rec['id'] as String),
          ),
      if (widget.advanced)
        for (final ob in prefs.favorites)
          if (tree.canSelectOutbound(ob) &&
              prefs.deniedNode(scene, favoriteChoice(ob)) == null)
            (
              'favorite_${ob.id}',
              ob.name,
              intent['source'] == 'favorite' && intent['source_id'] == ob.id,
              () => source('favorite', ob.id),
            ),
    ],
    ...terminalOptions,
  ];

  List<(String, String, bool, VoidCallback)> get terminalOptions => [
    if (prefs.allowsAction(scene, 'direct'))
      (
        'direct',
        '本机直连',
        choice['action'] == 'direct',
        () => change({'action': 'direct'}),
      ),
    if (prefs.allowsAction(scene, 'reject'))
      (
        'reject',
        '拦截',
        choice['action'] == 'reject',
        () => change({'action': 'reject'}),
      ),
  ];

  Widget sourcePanel() => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      if (hasParts) const Text('切换来源时保留单独指定的项目'),
      for (final (id, label, selected, action) in sourceOptions)
        item(id, label, action, selected: selected),
    ],
  );

  Widget scenePicker({BuildContext? sheet}) => _RouteScenes(
    sidebar: sheet == null,
    selected: scene,
    onDns: prefs.json['dns'] == null ? null : showDns,
    dirty: draft.edits.keys.toSet(),
    available: prefs.resolved.keys.where(visible).toSet(),
    title: title,
    onSelect: saving
        ? null
        : (id) {
            if (sheet != null) Navigator.of(sheet).pop();
            selectScene(id);
          },
  );

  Future<void> chooseScene() => showFormSheet<void>(
    context: context,
    builder: (context) => Scaffold(
      title: '切换场景',
      body: ListView(
        shrinkWrap: true,
        padding: EdgeInsets.fromLTRB(16, context.contentTopPadding, 16, 24),
        children: [scenePicker(sheet: context)],
      ),
    ),
  );

  bool showFallbacks = false;

  Widget advancedEditor(bool wide) {
    final cs = context.colorScheme;
    final routes = sourceOptions;
    final fixed = intent['source'] == 'fixed';
    final current = fixed && !terminal
        ? '已固定'
        : routes.where((r) => r.$3).firstOrNull?.$2 ?? '来源不可用';
    final exit = routeFields(choice['exit']);
    final alternatives = [
      if (!terminal && ['external', 'managed'].contains(exit['kind']))
        for (final option in options('exit'))
          if (option.$2['id'] != null && !matchesPart('exit', exit, option.$2))
            option,
    ];
    final backupNames = [
      for (final value in exit['fallbacks'] as List? ?? const [])
        routePartLabel(tree, routeFields(value)),
    ];
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      spacing: 28,
      children: [
        if (wide) SizedBox(width: 218, child: scenePicker()),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            spacing: 12,
            children: [
              Row(
                spacing: 6,
                children: [
                  if (!wide)
                    IconButton(
                      key: const Key('route_choose_scene'),
                      tooltip: '切换场景',
                      icon: const GlyphIcon(AppGlyphs.layers, size: 18),
                      onPressed: saving ? null : chooseScene,
                    ),
                  Expanded(
                    child: Row(
                      spacing: 6,
                      children: [
                        Flexible(
                          child: Text(
                            title(scene),
                            style: AppTextStyle.headline.of(context),
                          ),
                        ),
                        Flexible(
                          child: PopupAnchor(
                            key: const Key('route_source'),
                            targetBuilder: (open) => PressSurface(
                              fill: cs.surfaceContainerLow,
                              shape: const StadiumBorder(),
                              minimum: const BoxConstraints(minHeight: 44),
                              padding: const EdgeInsets.symmetric(
                                horizontal: 7,
                              ),
                              onPressed: saving ? null : open,
                              child: Row(
                                mainAxisSize: MainAxisSize.min,
                                spacing: 6,
                                children: [
                                  Flexible(
                                    child: Text(
                                      current,
                                      style: AppTextStyle.footnote.of(context),
                                    ),
                                  ),
                                  const GlyphIcon(
                                    AppGlyphs.chevronDown,
                                    size: 12,
                                  ),
                                ],
                              ),
                            ),
                            popupBuilder: (_) => PopupMenu(
                              items: [
                                for (final (id, label, selected, action)
                                    in routes)
                                  PopupMenuItem(
                                    label: label,
                                    checked: selected,
                                    onPressed: action,
                                    section: id == 'inherit' && hasParts
                                        ? const PopupMenuSection(
                                            title: '保留单独指定的项目',
                                          )
                                        : id == 'direct'
                                        ? const PopupMenuSection()
                                        : null,
                                  ),
                              ],
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                  if (canProxy)
                    PopupAnchor(
                      targetBuilder: (open) => IconButton(
                        tooltip: '更多操作',
                        key: const Key('route_more'),
                        icon: const GlyphIcon(AppGlyphs.more),
                        onPressed: saving ? null : open,
                      ),
                      popupBuilder: (_) => PopupMenu(
                        items: [
                          PopupMenuItem(
                            label: fixed ? '取消固定' : '固定当前组合',
                            glyph: fixed ? AppGlyphs.lockOpen : AppGlyphs.lock,
                            onPressed: fixed
                                ? () => change({...intent}..remove('source'))
                                : fixRoute,
                          ),
                          if (canCopy)
                            PopupMenuItem(
                              label: '另存为常用',
                              glyph: AppGlyphs.star,
                              onPressed: saveFavorite,
                            ),
                        ],
                      ),
                    ),
                ],
              ),
              if (scene == 'AI-Anthropic' && tree.anthropicGuard.autoBlocked)
                MyPlanAnthropicBlockedCallout(
                  guard: tree.anthropicGuard,
                  strings: myPlanRoutingStrings(context),
                ),
              if (canProxy)
                if (widget.list)
                  listParts()
                else
                  LayoutBuilder(
                    builder: (context, box) => pathDiagram(box.maxWidth),
                  ),
              if (canProxy &&
                  !terminal &&
                  (widget.list || draft.expanded == 'access'))
                ?widget.cfShortcut,
              Wrap(
                alignment: WrapAlignment.spaceBetween,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  if (alternatives.isNotEmpty ||
                      backupNames.isNotEmpty && !terminal)
                    TextButton.icon(
                      key: const Key('route_backups'),
                      icon: GlyphIcon(
                        showFallbacks
                            ? AppGlyphs.chevronUp
                            : AppGlyphs.chevronDown,
                        size: 14,
                      ),
                      label: Text(
                        '备用出口  ${backupNames.isEmpty ? "未设置" : backupNames.join(" → ")}',
                      ),
                      onPressed: saving
                          ? null
                          : () =>
                                setState(() => showFallbacks = !showFallbacks),
                    ),
                  if (intent.isNotEmpty)
                    TextButton.icon(
                      key: const Key('route_reset'),
                      onPressed: saving ? null : () => change({}),
                      icon: const GlyphIcon(AppGlyphs.reset, size: 16),
                      label: Text(
                        scene == 'Final'
                            ? (myPlanRoutingStrings(context).isZh
                                  ? '恢复默认线路'
                                  : 'Restore default route')
                            : '恢复推荐',
                      ),
                    ),
                ],
              ),
              if (showFallbacks)
                for (final (label, value) in alternatives)
                  fallback(label, value, exit),
            ],
          ),
        ),
      ],
    );
  }

  static const parts = {'entry': '入口', 'access': '接入方式', 'exit': '出口'};
  bool customTransport(String key) =>
      key == 'access' &&
      entry?.xhttpCapabilities != null &&
      entry!.fixedPlanId.isEmpty;

  String get activePart => parts.containsKey(draft.expanded)
      ? draft.expanded!
      : scene == 'Default'
      ? 'entry'
      : 'exit';

  Glyph partGlyph(String part) => switch (part) {
    'entry' => AppGlyphs.arrowUp,
    'exit' => AppGlyphs.arrowDown,
    _ => AppGlyphs.link,
  };

  Widget candidates(String key) {
    if (key != 'access') return comparison(key);
    final active = routeFields(choice[key]);
    final plans = options(key).toList();
    final custom = !readOnly && customTransport(key);
    return Card(
      radius: 22,
      padding: const EdgeInsets.all(10),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(6, 4, 6, 8),
            child: Text(
              myPlanRoutingStrings(context).isZh ? '接入方式' : 'Access method',
              style: AppTextStyle.callout.of(context, emphasized: true),
            ),
          ),
          for (final (label, value) in plans)
            item(
              'pick_access_auto_${value['entry_plan_id'] ?? ''}',
              label,
              readOnly ? null : () => field(key, value),
              selected: !terminal && matchesPart(key, active, value),
            ),
          if (custom)
            item(
              'route_xhttp',
              'XHTTP 上下行',
              () => editTransport(entry!, active),
              selected:
                  !terminal &&
                  (active['xhttp_transport'] != null ||
                      active['xhttp_directions'] != null) &&
                  !plans.any((v) => matchesPart(key, active, v.$2)),
            ),
          if (plans.isEmpty && !custom) const Text('暂无可用选项'),
        ],
      ),
    );
  }

  Widget listParts() {
    final key = activePart;
    final cs = context.colorScheme;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      spacing: 12,
      children: [
        Card(
          radius: 22,
          padding: const EdgeInsets.all(9),
          child: Column(
            children: [
              for (final part in parts.keys)
                PressSurface(
                  key: Key('part_$part'),
                  shape: _routeShape,
                  selected: part == key,
                  fill: part == key
                      ? cs.primary.withValues(alpha: .09)
                      : const Color(0x00000000),
                  minimum: const BoxConstraints(minHeight: 44),
                  padding: const EdgeInsets.symmetric(
                    horizontal: 12,
                    vertical: 6,
                  ),
                  onPressed: saving
                      ? null
                      : () => setState(() => draft.expanded = part),
                  child: Row(
                    spacing: 6,
                    children: [
                      GlyphIcon(
                        partGlyph(part),
                        size: 16,
                        color: part == key ? cs.primary : cs.onSurfaceVariant,
                      ),
                      SizedBox(
                        width: 76,
                        child: Text(
                          partTitle(part),
                          style: AppTextStyle.footnote
                              .of(context)
                              .copyWith(
                                color: part == key
                                    ? cs.primary
                                    : cs.onSurfaceVariant,
                              ),
                        ),
                      ),
                      Expanded(
                        child: Text(
                          terminal
                              ? '—'
                              : describe(part, routeFields(choice[part])),
                          style: AppTextStyle.subheadline
                              .of(context, emphasized: true)
                              .copyWith(
                                color: part == key ? cs.primary : cs.onSurface,
                              ),
                        ),
                      ),
                      const GlyphIcon(AppGlyphs.chevronDown, size: 14),
                    ],
                  ),
                ),
            ],
          ),
        ),
        candidates(key),
        if (!readOnly && intent.containsKey(key))
          TextButton(
            key: Key('clear_$key'),
            onPressed: saving ? null : () => field(key, null),
            child: const Text('恢复跟随'),
          ),
      ],
    );
  }

  Widget pathDiagram(double width, {_DestinationMap? branches}) {
    final cs = context.colorScheme;
    final small = width < 550;
    final large = width >= 800;
    final key = activePart;
    final spacing = width * (small ? .048 : .066);
    final inset = width * (small ? .025 : .03);
    final shape = RoundedRectangleBorder(
      borderRadius: BorderRadius.circular(
        small
            ? 12
            : large
            ? 18
            : 14,
      ),
    );

    Widget stop(String part) {
      final open = key == part;
      final fg = open ? cs.onPrimary : cs.onSurface;
      final muted = open ? fg : cs.onSurfaceVariant;
      return PressSurface(
        key: Key('part_$part'),
        shape: shape,
        fill: open ? cs.primary : SurfaceLevel.card.colorOf(cs),
        side: BorderSide(color: open ? cs.primary : cs.outlineVariant),
        selected: open,
        padding: EdgeInsets.symmetric(
          horizontal: small
              ? 7
              : large
              ? 17
              : 11,
          vertical: 9,
        ),
        minimum: BoxConstraints(
          minHeight: small
              ? 63
              : large
              ? 79
              : 72,
        ),
        onPressed: saving ? null : () => setState(() => draft.expanded = part),
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          crossAxisAlignment: CrossAxisAlignment.start,
          spacing: 6,
          children: [
            Row(
              spacing: small ? 3 : 6,
              children: [
                if (width >= 320)
                  GlyphIcon(
                    partGlyph(part),
                    size: small ? 12 : 15,
                    color: muted,
                  ),
                Flexible(
                  child: Text(
                    partTitle(part),
                    style:
                        (small ? AppTextStyle.caption1 : AppTextStyle.footnote)
                            .of(context)
                            .copyWith(color: muted),
                  ),
                ),
              ],
            ),
            Row(
              spacing: 3,
              children: [
                Expanded(
                  child: Text(
                    terminal ? '—' : describe(part, routeFields(choice[part])),
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style:
                        (small
                                ? AppTextStyle.footnote
                                : AppTextStyle.subheadline)
                            .of(context, emphasized: true)
                            .copyWith(color: fg),
                  ),
                ),
                if (!small)
                  GlyphIcon(AppGlyphs.chevronDown, size: 14, color: fg),
              ],
            ),
          ],
        ),
      );
    }

    final segment = (width - inset * 2 + spacing) / 3;
    final center =
        inset + segment * (parts.keys.toList().indexOf(key) + .5) - spacing / 2;
    final restored = !readOnly && intent.containsKey(key)
        ? draft.preview(prefs, scene, override: withoutPart(key))
        : null;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      spacing: small ? 12 : 15,
      children: [
        ClipRRect(
          borderRadius: BorderRadius.circular(small ? 19 : 25),
          child: ColoredBox(
            color: SurfaceLevel.card.colorOf(cs).withValues(alpha: .65),
            child: CustomPaint(
              painter: _RouteDots(cs.primary.withValues(alpha: .16)),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  ?branches,
                  if (branches != null)
                    Align(
                      alignment: Alignment(1 / branches.options.length - 1, 0),
                      child: Container(width: 2, height: 18, color: cs.primary),
                    ),
                  Padding(
                    padding: EdgeInsets.fromLTRB(
                      inset,
                      branches != null
                          ? 0
                          : small
                          ? 15
                          : large
                          ? 26
                          : 19,
                      inset,
                      0,
                    ),
                    child: IntrinsicHeight(
                      child: Row(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          for (final part in parts.keys) ...[
                            if (part != 'entry')
                              SizedBox(
                                width: spacing,
                                child: CustomPaint(
                                  painter: _RouteArrow(cs.primary),
                                ),
                              ),
                            Expanded(child: stop(part)),
                          ],
                        ],
                      ),
                    ),
                  ),
                  Padding(
                    padding: EdgeInsets.only(left: center - 1),
                    child: Align(
                      alignment: Alignment.centerLeft,
                      child: Container(
                        width: 2,
                        height: small
                            ? 22
                            : large
                            ? 33
                            : 25,
                        color: cs.primary,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
        candidates(key),
        if (restored != null)
          Center(
            child: TextButton.icon(
              key: Key('clear_$key'),
              onPressed: saving ? null : () => field(key, null),
              icon: const GlyphIcon(AppGlyphs.undo, size: 14),
              label: Text(
                '恢复${parts[key]} / ${switch (restored['action']) {
                  'reject' => '拦截',
                  'direct' => '本机直连',
                  _ => describe(key, routeFields(restored[key])),
                }}',
              ),
            ),
          ),
      ],
    );
  }

  Widget managedView(double width) {
    final wide = width >= 680;
    final actions = !widget.readOnly && prefs.editable(scene)
        ? terminalOptions
        : const <(String, String, bool, VoidCallback)>[];
    final zh = myPlanRoutingStrings(context).isZh;
    final branches = widget.list || actions.isEmpty
        ? null
        : _DestinationMap(
            scene: title(scene),
            saving: saving,
            options: [
              if (canProxy)
                (
                  'route_proxy',
                  terminal ? '跟随默认' : '代理线路',
                  !terminal,
                  () {
                    if (terminal) {
                      source('default');
                    } else {
                      setState(() => draft.expanded = 'exit');
                    }
                  },
                ),
              ...actions,
            ],
          );
    final nav = _ManagedScenes(
      wide: wide,
      selected: scene,
      available: {
        ...prefs.resolved.keys.where(visible),
        if (prefs.json['dns'] != null) 'DNS',
      },
      title: title,
      onSelect: (id) => id == 'DNS' ? showDns() : selectScene(id),
    );
    final stage = Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (!wide) nav,
        Row(
          children: [
            if (wide && branches == null)
              Expanded(
                child: Text(
                  title(scene),
                  style: AppTextStyle.headline.of(context),
                ),
              ),
            IconButton(
              key: const Key('route_choose_scene'),
              tooltip: zh ? '查找场景' : 'Search scenes',
              icon: const GlyphIcon(AppGlyphs.search, size: 17),
              onPressed: chooseScene,
            ),
            if (!wide || branches != null) const Spacer(),
            if (actions.isNotEmpty &&
                (intent['action'] == 'direct' || intent['action'] == 'reject'))
              TextButton(
                key: const Key('route_reset'),
                onPressed: saving ? null : () => change({}),
                child: const Text('恢复推荐'),
              ),
            TextButton.icon(
              key: const Key('routing_open_web'),
              icon: const GlyphIcon(AppGlyphs.openExternal, size: 15),
              label: Text(
                zh ? '去网页编辑' : 'Edit on web',
                style: AppTextStyle.footnote.of(context, emphasized: true),
              ),
              onPressed: widget.onOpenWeb,
            ),
          ],
        ),
        if (!widget.readOnly) ...draftActions(),
        const SizedBox(height: 16),
        if (branches != null && terminal)
          ClipRRect(
            borderRadius: BorderRadius.circular(19),
            child: ColoredBox(
              color: SurfaceLevel.card
                  .colorOf(context.colorScheme)
                  .withValues(alpha: .65),
              child: CustomPaint(
                painter: _RouteDots(
                  context.colorScheme.primary.withValues(alpha: .16),
                ),
                child: Padding(
                  padding: const EdgeInsets.only(bottom: 18),
                  child: Center(
                    child: ConstrainedBox(
                      constraints: const BoxConstraints(maxWidth: 540),
                      child: branches,
                    ),
                  ),
                ),
              ),
            ),
          )
        else ...[
          if (widget.list && actions.isNotEmpty)
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                for (final (id, label, selected, action) in actions)
                  SizedBox(
                    width: 130,
                    child: item(id, label, action, selected: selected),
                  ),
              ],
            )
          else if (terminal)
            Text(summary(scene)),
          if (!terminal || !readOnly)
            if (widget.list)
              listParts()
            else
              LayoutBuilder(
                builder: (_, box) =>
                    pathDiagram(box.maxWidth, branches: branches),
              ),
        ],
        if (!terminal && activePart == 'access') ?widget.cfShortcut,
      ],
    );
    if (!wide) return stage;
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      spacing: width < 900 ? 12 : 18,
      children: [
        SizedBox(width: (width * .196).clamp(150.0, 200.0), child: nav),
        Expanded(child: stage),
      ],
    );
  }

  Future<void> persist() async {
    setState(() {
      saving = true;
      error = null;
    });
    final submitted = Map<String, RouteFields>.of(draft.edits);
    final ok = await widget.save(
      tree.copyWith(preferencePatch: prefs.patch(submitted)),
    );
    if (ok) {
      draft.edits.removeWhere((key, value) => identical(value, submitted[key]));
      if (draft.edits.isEmpty) draft.clear();
    }
    if (!mounted) return;
    setState(() {
      saving = false;
      if (!ok) error = '线路未确认，请核对授权和各段选择';
    });
  }

  Widget undoButton() => TextButton(
    key: const Key('routing_undo'),
    onPressed: saving
        ? null
        : () => setState(() {
            draft.clear();
            error = null;
          }),
    child: const Text('撤销'),
  );

  List<Widget> draftActions() {
    final invalid = draft.edits.entries
        .where(
          (edit) =>
              !visible(edit.key) ||
              !prefs.editable(edit.key) ||
              widget.managed &&
                  edit.value.isNotEmpty &&
                  !prefs.allowsAction(
                    edit.key,
                    edit.value['action'] ?? 'custom',
                  ) ||
              prefs.deniedNode(edit.key, edit.value) != null,
        )
        .firstOrNull;
    final denied = prefs.deniedNode(scene, intent);
    return [
      if (error != null) ErrorBanner(message: error),
      if (denied != null)
        Text('请重新选择线路 · ${prefs.reason(scene, denied)}')
      else if (invalid != null)
        Text('${title(invalid.key)} 的选择已失效，请重新选择或撤销'),
      if (conflict) ...[
        const Text('线路已变更，已保留草稿。请核对后再保存。'),
        TextButton(
          onPressed: () => setState(() {
            draft.rebase(prefs);
            error = null;
          }),
          child: const Text('按新版本继续'),
        ),
      ],
      if (draft.edits.isNotEmpty)
        Wrap(
          spacing: 12,
          alignment: WrapAlignment.end,
          children: [
            undoButton(),
            FilledButton(
              key: const Key('routing_save'),
              onPressed: saving || invalid != null || conflict ? null : persist,
              child: Text('保存并应用 (${draft.edits.length})'),
            ),
          ],
        ),
    ];
  }

  @override
  Widget build(BuildContext context) {
    if (draft.base != null &&
        draft.devicePlanVersion != tree.devicePlanVersion) {
      return Column(children: [const Text('方案已更新，请撤销旧草稿后重新选择。'), undoButton()]);
    }
    final mapping = ref.watch(routePathsProvider);
    paths = mapping.isLoading ? {} : mapping.value ?? {};
    activeProxy = paths.isEmpty
        ? null
        : ref
              .watch(
                realSelectedProxyStateProvider(
                  scene == 'Default' ? 'PROXY' : scene,
                ),
              )
              .proxyName;
    return LayoutBuilder(
      builder: (context, constraints) {
        final wide =
            constraints.maxWidth >= 840 && (widget.advanced || !widget.list);
        if (widget.managed) return managedView(constraints.maxWidth);
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          spacing: 10,
          children: [
            if (!visible(scene))
              const Text('暂无可编辑线路，请刷新策略')
            else if (widget.advanced)
              advancedEditor(wide)
            else
              basicEditor(wide),
            ...draftActions(),
          ],
        );
      },
    );
  }
}
