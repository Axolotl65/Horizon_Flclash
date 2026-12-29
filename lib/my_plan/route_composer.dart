part of 'routing_tree_view.dart';

const _routeShape = RoundedRectangleBorder(
  borderRadius: BorderRadius.all(Radius.circular(10)),
);

class _RouteComposer extends StatefulWidget {
  const _RouteComposer({
    this.cfShortcut,
    required this.tree,
    required this.draft,
    required this.advanced,
    required this.list,
    required this.save,
    required this.saveFavorite,
  });
  final Widget? cfShortcut;
  final MyPlanRoutingTree tree;
  final RouteDraft draft;
  final bool advanced, list;
  final Future<bool> Function(MyPlanRoutingTree) save;
  final ValueChanged<MyPlanOutboundProfile> saveFavorite;
  @override
  State<_RouteComposer> createState() => _RouteComposerState();
}

class _RouteComposerState extends State<_RouteComposer> {
  RouteDraft get draft => widget.draft;
  MyPlanRoutingTree get tree => widget.tree;
  RoutePreferences get prefs => tree.preferences!;
  String get scene => prefs.editable(draft.scene)
      ? draft.scene
      : prefs.editable('Default')
      ? 'Default'
      : prefs.resolved.keys.where(prefs.editable).firstOrNull ?? 'Default';
  RouteFields get choice => draft.preview(prefs, scene);
  RouteFields get intent => draft.intent(prefs, scene);
  bool saving = false;
  String? error;
  bool sources = false;
  bool selecting = false;
  final panel = GlobalKey();
  final anchors = List.generate(3, (_) => GlobalKey());
  String title(String id) =>
      id == 'Default' ? '默认线路' : formatMyPlanSceneLabel(id, isZh: true);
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
      draft.replace(prefs, scene, value);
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
    if (value['xhttp_transport'] != null || value['xhttp_directions'] != null) {
      return 'XHTTP ↕';
    }
    return value['protocol'] == 'auto'
        ? '自动推荐'
        : formatMyPlanProtocolLabel(value['protocol'] as String? ?? '');
  }

  String summary(String id) {
    final state = draft.preview(prefs, id);
    return switch (state['action']) {
      'direct' => '直连',
      'reject' => '拦截',
      _ => [
        routePartLabel(tree, routeFields(state['entry'])),
        routePartLabel(tree, routeFields(state['exit'])),
      ].join(' → '),
    };
  }

  Widget item(
    String id,
    String label,
    VoidCallback onTap, {
    bool selected = false,
    String? detail,
    GlobalKey? anchor,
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
        key: anchor,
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
    anchor: scene == id ? anchors.first : null,
    detail: widget.list ? summary(id) : null,
  );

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
        if (prefs.editable('Default')) sceneItem('Default'),
        if (prefs.json['dns'] != null)
          item('scene_DNS', 'DNS', showDns, selected: false),
        for (final id in prefs.resolved.keys)
          if (id != 'Default' && prefs.editable(id)) sceneItem(id),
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
      yield ('入口直出', {'kind': 'direct', 'fallbacks': []});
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
        node.name + (node.routeClass == 'cn2_gia' ? ' / GIA' : ''),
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

  Widget segment(String key, int index, bool wide) {
    final name = key == 'entry' ? '入口节点' : '出口';
    final active = routeFields(choice[key]);
    final open =
        wide ||
        (draft.expanded ?? (scene == 'Default' ? 'entry' : 'exit')) == key;
    bool matches(RouteFields value) => matchesPart(key, active, value);
    final explicit = intent[key] != null;
    final values = options(key).toList();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (wide)
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
            child: Text(name, style: AppTextStyle.footnote.of(context)),
          )
        else
          item(
            'part_$key',
            name,
            () => setState(() => draft.expanded = open ? '' : key),
            detail: terminal ? '选择后切换为代理' : describe(key, active),
            selected: open,
          ),
        if (open) ...[
          if (explicit) item('clear_$key', '恢复跟随', () => field(key, null)),
          if (!terminal && !values.any((v) => matches(v.$2)))
            item(
              'unavailable_$key',
              describe(key, active),
              () => field(key, null),
              selected: true,
              anchor: anchors[index],
            ),
          for (final (label, value) in values)
            item(
              'pick_${key}_${value['kind'] ?? value['protocol']}_${value['id'] ?? value['entry_plan_id'] ?? ''}',
              label,
              () => field(key, value),
              selected: !terminal && matches(value),
              detail: !terminal && matches(value) && !explicit ? '跟随' : null,
              anchor: !terminal && matches(value) ? anchors[index] : null,
            ),
        ],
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
        scene != selected) {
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
        '跟随推荐',
        intent['source'] == null && !terminal,
        () => source(null),
      ),
      if (scene != 'Default')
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
    available: prefs.resolved.keys.where(prefs.editable).toSet(),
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
                  for (final key in parts.keys) listPart(key)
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
                      label: const Text('恢复推荐'),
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

  Widget listPart(String key) {
    final active = routeFields(choice[key]);
    final cs = context.colorScheme;
    final items = [
      if (intent.containsKey(key))
        PopupMenuItem(
          label: '恢复跟随',
          glyph: AppGlyphs.undo,
          onPressed: () => field(key, null),
        ),
      for (final (label, value) in options(key))
        PopupMenuItem(
          label: label,
          checked: !terminal && matchesPart(key, active, value),
          onPressed: () => field(key, value),
        ),
      if (customTransport(key))
        PopupMenuItem(
          label: 'XHTTP 上下行',
          onPressed: () => editTransport(entry!, active),
        ),
    ];
    return Row(
      spacing: 12,
      children: [
        SizedBox(
          width: 90,
          child: Text(
            parts[key]!,
            style: AppTextStyle.subheadline
                .of(context)
                .copyWith(color: cs.onSurfaceVariant),
          ),
        ),
        Expanded(
          child: PopupAnchor(
            key: Key('part_$key'),
            targetBuilder: (open) => PressSurface(
              shape: _routeShape,
              fill: cs.surface,
              side: BorderSide(color: cs.outlineVariant),
              minimum: const BoxConstraints(minHeight: 48),
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
              onPressed: saving || items.isEmpty ? null : open,
              child: Row(
                spacing: 8,
                children: [
                  Expanded(
                    child: Text(
                      terminal ? '—' : describe(key, active),
                      style: AppTextStyle.subheadline.of(
                        context,
                        emphasized: true,
                      ),
                    ),
                  ),
                  const GlyphIcon(AppGlyphs.chevronDown, size: 14),
                ],
              ),
            ),
            popupBuilder: (_) => PopupMenu(items: items),
          ),
        ),
      ],
    );
  }

  Widget pathDiagram(double width) {
    final cs = context.colorScheme;
    final small = width < 550;
    final key = parts.containsKey(draft.expanded)
        ? draft.expanded!
        : scene == 'Default'
        ? 'entry'
        : 'exit';
    final active = routeFields(choice[key]);
    final values = options(key).toList();
    final custom = customTransport(key);
    final chosen = terminal
        ? -1
        : values.indexWhere((v) => matchesPart(key, active, v.$2));
    final selected =
        !terminal &&
            chosen < 0 &&
            custom &&
            (active['xhttp_transport'] != null ||
                active['xhttp_directions'] != null)
        ? values.length
        : chosen;
    final count = values.length + (custom ? 1 : 0);
    final cols = count.clamp(
      1,
      small
          ? 2
          : width < 670
          ? 3
          : 4,
    );
    final gap = small ? 10.0 : 14.0;
    final spacing = small ? 14.0 : width * .065;
    final inset = small ? 0.0 : width * .035;
    final shape = RoundedRectangleBorder(
      borderRadius: BorderRadius.circular(small ? 12 : 19),
    );
    final restored = draft.preview(prefs, scene, override: withoutPart(key));
    final original = switch (restored['action']) {
      'reject' => '拦截',
      'direct' => '本机直连',
      _ => describe(key, routeFields(restored[key])),
    };

    Widget stop(String part) {
      final open = key == part;
      final fg = open ? cs.onPrimary : cs.onSurface;
      final label = Text(
        parts[part]!,
        style: AppTextStyle.footnote
            .of(context)
            .copyWith(color: open ? fg : cs.onSurfaceVariant),
      );
      return PressSurface(
        key: Key('part_$part'),
        shape: shape,
        fill: open ? cs.primary : cs.surface,
        side: BorderSide(color: open ? cs.primary : cs.outlineVariant),
        selected: open,
        padding: EdgeInsets.symmetric(horizontal: small ? 3 : 13, vertical: 12),
        minimum: BoxConstraints(minHeight: small ? 72 : 84),
        onPressed: saving ? null : () => setState(() => draft.expanded = part),
        child: Row(
          spacing: 4,
          children: [
            Expanded(
              child: Column(
                mainAxisAlignment: MainAxisAlignment.center,
                crossAxisAlignment: small
                    ? CrossAxisAlignment.center
                    : CrossAxisAlignment.start,
                spacing: 6,
                children: [
                  if (small)
                    label
                  else
                    Row(
                      spacing: 6,
                      children: [
                        GlyphIcon(
                          switch (part) {
                            'entry' => AppGlyphs.arrowUp,
                            'exit' => AppGlyphs.arrowDown,
                            _ => AppGlyphs.link,
                          },
                          size: 15,
                          color: open ? fg : cs.onSurfaceVariant,
                        ),
                        Flexible(child: label),
                      ],
                    ),
                  Text(
                    terminal ? '—' : describe(part, routeFields(choice[part])),
                    textAlign: small ? TextAlign.center : TextAlign.start,
                    style: AppTextStyle.subheadline
                        .of(context, emphasized: true)
                        .copyWith(color: fg),
                  ),
                ],
              ),
            ),
            if (!small)
              GlyphIcon(
                open ? AppGlyphs.chevronUp : AppGlyphs.chevronDown,
                size: 14,
                color: fg,
              ),
          ],
        ),
      );
    }

    Widget leaf(int i) {
      final transport = i == values.length;
      final (label, value) = transport
          ? ('XHTTP 上下行', <String, dynamic>{})
          : values[i];
      final on = selected == i;
      final detail = switch (value['kind']) {
        'managed' => key == 'entry' ? '托管入口' : '托管出口',
        'direct' => '从入口上网',
        'warp' => 'Cloudflare',
        'external' => key == 'entry' ? '外部入口' : '外部出口',
        'auto' => '自动选择',
        _ =>
          transport
              ? '自定义'
              : value['entry_plan_id'] == null
              ? '跟随入口'
              : '接入方案',
      };
      return PressSurface(
        key: Key(
          transport
              ? 'route_xhttp'
              : 'pick_${key}_${value['kind'] ?? value['protocol']}_${value['id'] ?? value['entry_plan_id'] ?? ''}',
        ),
        fill: on
            ? Color.alphaBlend(cs.primary.withValues(alpha: .07), cs.surface)
            : cs.surface,
        shape: shape,
        selected: on,
        side: BorderSide(
          color: on ? cs.primary : cs.outlineVariant,
          width: on ? 1.6 : 1,
        ),
        minimum: const BoxConstraints(minHeight: 70),
        padding: EdgeInsets.symmetric(
          horizontal: small ? 10 : 12,
          vertical: 10,
        ),
        onPressed: saving
            ? null
            : transport
            ? () => editTransport(entry!, active)
            : () => field(key, value),
        child: Row(
          spacing: 6,
          children: [
            if (width >= 810)
              GlyphIcon(
                switch (value['kind']) {
                  'direct' => AppGlyphs.openExternal,
                  'managed' => AppGlyphs.nodeGroup,
                  _ => AppGlyphs.proxies,
                },
                size: 18,
                color: on ? cs.primary : cs.onSurface,
              ),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisAlignment: MainAxisAlignment.center,
                spacing: 3,
                children: [
                  Text(
                    label,
                    style: AppTextStyle.subheadline
                        .of(context, emphasized: true)
                        .copyWith(color: on ? cs.primary : cs.onSurface),
                  ),
                  Text(
                    detail,
                    style: AppTextStyle.footnote
                        .of(context)
                        .copyWith(color: cs.onSurfaceVariant),
                  ),
                ],
              ),
            ),
            if (on) GlyphIcon(AppGlyphs.check, size: 16, color: cs.primary),
          ],
        ),
      );
    }

    return ClipRRect(
      borderRadius: BorderRadius.circular(16),
      child: ColoredBox(
        color: cs.surfaceContainerLow,
        child: CustomPaint(
          painter: _RouteDots(cs.primary.withValues(alpha: .16)),
          child: Padding(
            padding: EdgeInsets.fromLTRB(
              small ? 9 : 22,
              small ? 24 : 58,
              small ? 9 : 22,
              small ? 12 : 24,
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Padding(
                  padding: EdgeInsets.symmetric(horizontal: inset),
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
                if (count > 0) ...[
                  SizedBox(
                    height: small ? 42 : 84,
                    child: CustomPaint(
                      painter: _RouteFork(
                        cs,
                        parts.keys.toList().indexOf(key),
                        inset,
                        spacing,
                        cols,
                        gap,
                        selected,
                      ),
                    ),
                  ),
                  for (var row = 0; row < count; row += cols) ...[
                    if (row > 0) SizedBox(height: gap),
                    IntrinsicHeight(
                      child: Row(
                        spacing: gap,
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          for (var i = row; i < row + cols; i++)
                            Expanded(
                              child: i < count
                                  ? leaf(i)
                                  : const SizedBox.shrink(),
                            ),
                        ],
                      ),
                    ),
                  ],
                ] else
                  const Padding(
                    padding: EdgeInsets.all(16),
                    child: Center(child: Text('暂无可用选项')),
                  ),
                SizedBox(height: small ? 10 : 22),
                Center(
                  child: intent.containsKey(key)
                      ? TextButton.icon(
                          key: Key('clear_$key'),
                          onPressed: saving ? null : () => field(key, null),
                          icon: const GlyphIcon(AppGlyphs.undo, size: 14),
                          label: Text('恢复${parts[key]} / $original'),
                        )
                      : Padding(
                          padding: const EdgeInsets.symmetric(vertical: 12),
                          child: Text(
                            terminal ? '选择后切换为代理' : '已跟随来源',
                            style: AppTextStyle.footnote
                                .of(context)
                                .copyWith(color: cs.onSurfaceVariant),
                          ),
                        ),
                ),
              ],
            ),
          ),
        ),
      ),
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

  @override
  Widget build(BuildContext context) {
    final invalid = draft.edits.entries
        .where(
          (edit) =>
              !prefs.editable(edit.key) ||
              prefs.deniedNode(edit.key, edit.value) != null,
        )
        .firstOrNull;
    final denied = prefs.deniedNode(scene, intent);
    return LayoutBuilder(
      builder: (context, constraints) {
        final wide =
            constraints.maxWidth >= 840 && (widget.advanced || !widget.list);
        final columns = widget.advanced
            ? const <Widget>[]
            : <Widget>[
                if (wide) scenes(),
                if (canProxy) segment('entry', 1, wide),
                if (canProxy) segment('exit', 2, wide),
              ];
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          spacing: 10,
          children: [
            if (!prefs.editable(scene))
              const Text('暂无可编辑线路，请刷新策略')
            else if (widget.advanced)
              advancedEditor(wide)
            else ...[
              if (!wide && !widget.list)
                TextButton(
                  onPressed: () => setState(() => selecting = !selecting),
                  child: Text(selecting ? '收起场景' : '切换场景'),
                ),
              if (!wide && (selecting || widget.list)) scenes(),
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
                      child: const Text('选择来源和去向'),
                    ),
                  if (intent.isNotEmpty)
                    TextButton(
                      key: const Key('route_reset'),
                      onPressed: saving ? null : () => change({}),
                      child: const Text('恢复此场景'),
                    ),
                ],
              ),
              if (sources || !canProxy) sourcePanel(),
              if (canProxy && !terminal) ?widget.cfShortcut,
              if (wide && !canProxy)
                scenes()
              else if (wide)
                CustomPaint(
                  key: panel,
                  painter: _RouteLines(
                    panel,
                    anchors,
                    context.colorScheme.primary,
                  ),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    spacing: 34,
                    children: [
                      for (final column in columns) Expanded(child: column),
                    ],
                  ),
                )
              else
                ...columns,
            ],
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
                  TextButton(
                    key: const Key('routing_undo'),
                    onPressed: saving
                        ? null
                        : () => setState(() {
                            draft.clear();
                            error = null;
                          }),
                    child: const Text('撤销'),
                  ),
                  FilledButton(
                    key: const Key('routing_save'),
                    onPressed: saving || invalid != null || conflict
                        ? null
                        : persist,
                    child: Text('保存并应用 (${draft.edits.length})'),
                  ),
                ],
              ),
          ],
        );
      },
    );
  }
}

class _RouteLines extends CustomPainter {
  const _RouteLines(this.panel, this.anchors, this.color);
  final GlobalKey panel;
  final List<GlobalKey> anchors;
  final Color color;
  @override
  void paint(Canvas canvas, Size size) {
    final parent = panel.currentContext!.findRenderObject();
    Rect? previous;
    for (final key in anchors) {
      final box = key.currentContext?.findRenderObject() as RenderBox?;
      if (box == null) {
        previous = null;
        continue;
      }
      final rect = box.localToGlobal(Offset.zero, ancestor: parent) & box.size;
      if (previous != null) {
        final start = previous.centerRight + const Offset(10, 0);
        final end = rect.centerLeft - const Offset(10, 0);
        final mid = (start.dx + end.dx) / 2;
        canvas.drawPath(
          Path()
            ..moveTo(start.dx, start.dy)
            ..cubicTo(mid, start.dy, mid, end.dy, end.dx, end.dy),
          Paint()
            ..color = color
            ..style = PaintingStyle.stroke
            ..strokeWidth = 1.5,
        );
      }
      previous = rect;
    }
  }

  @override
  bool shouldRepaint(_RouteLines oldDelegate) => true;
}
