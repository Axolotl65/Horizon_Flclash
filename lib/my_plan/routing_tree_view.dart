import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:fl_clash/features/form/form.dart';
import 'package:fl_clash/ui/icons/icons.dart';
import 'package:fl_clash/ui/ui.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter/services.dart' show LogicalKeyboardKey;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:shared_preferences_platform_interface/method_channel_shared_preferences.dart';
import 'package:shared_preferences_platform_interface/shared_preferences_platform_interface.dart';

import 'managed_dashboard.dart';
import 'models.dart';
import 'outbound_transport.dart';
import 'outbound_transport_section.dart';
import 'plan_sections.dart';
import 'routing_mindmap_canvas.dart';
import 'routing_outbound_sheets.dart';
import 'routing_sheets.dart';
import 'routing_strings.dart';
import 'routing_tree_models.dart';

part 'routing_branch_map.dart';
part 'route_composer.dart';
part 'route_map.dart';

const myPlanRoutingExpandedGroupsPrefKey = 'my_plan_routing_expanded_groups_v1';

const kMyPlanRoutingFolderIds = <String>{
  'basic_cn',
  'ai_overseas',
  'google_services',
  'work_dev',
  'social_media',
  'custom_rules',
};

/// Validates a persisted `SharedPreferences` value for expanded routing folders.
/// Returns `null` when the payload is corrupt, not a JSON array of strings, or
/// contains any unknown/invalid folder ID so the caller can reset to `{}` and
/// self-heal storage.
Set<String>? parseValidMyPlanExpandedGroups(Object? raw) {
  if (raw is! String) {
    return null;
  }
  final trimmed = raw.trim();
  if (trimmed.isEmpty) {
    return null;
  }
  try {
    final decoded = jsonDecode(trimmed);
    if (decoded is! List) {
      return null;
    }
    final result = <String>{};
    for (final item in decoded) {
      if (item is! String || !kMyPlanRoutingFolderIds.contains(item)) {
        return null;
      }
      result.add(item);
    }
    return Set<String>.unmodifiable(result);
  } catch (_) {
    return null;
  }
}

final myPlanRoutingPreferencesLoaderProvider =
    Provider<Future<SharedPreferences?> Function()>((ref) {
      return () async {
        if (Platform.environment.containsKey('FLUTTER_TEST') &&
            SharedPreferencesStorePlatform.instance
                is MethodChannelSharedPreferencesStore) {
          return null;
        }
        return SharedPreferences.getInstance();
      };
    });

class MyPlanRoutingExpandedGroupsNotifier extends Notifier<Set<String>> {
  bool _hydrated = false;
  bool _hasLocalMutation = false;
  bool _disposed = false;

  @override
  Set<String> build() {
    _hydrated = false;
    _hasLocalMutation = false;
    _disposed = false;
    ref.onDispose(() {
      _disposed = true;
    });
    unawaited(_hydrateFromPrefs());
    return const <String>{};
  }

  Future<void> _hydrateFromPrefs() async {
    if (_hydrated || _hasLocalMutation) {
      return;
    }
    _hydrated = true;
    try {
      final prefs = await ref.read(myPlanRoutingPreferencesLoaderProvider)();
      if (_disposed || _hasLocalMutation || prefs == null) {
        return;
      }
      final raw = prefs.get(myPlanRoutingExpandedGroupsPrefKey);
      if (raw == null) {
        return;
      }
      final parsed = parseValidMyPlanExpandedGroups(raw);
      if (parsed == null) {
        state = const <String>{};
        try {
          await prefs.setString(myPlanRoutingExpandedGroupsPrefKey, '[]');
        } catch (_) {}
        return;
      }
      if (!(_disposed || _hasLocalMutation)) {
        state = parsed;
      }
    } catch (_) {
      if (!_disposed && !_hasLocalMutation) {
        state = const <String>{};
      }
    }
  }

  Future<void> _persistToPrefs(Set<String> next) async {
    try {
      final prefs = await ref.read(myPlanRoutingPreferencesLoaderProvider)();
      if (prefs == null) {
        return;
      }
      final sorted = next.toList()..sort();
      await prefs.setString(
        myPlanRoutingExpandedGroupsPrefKey,
        jsonEncode(sorted),
      );
    } catch (_) {}
  }

  void toggle(String groupId) {
    if (!kMyPlanRoutingFolderIds.contains(groupId)) {
      return;
    }
    _hasLocalMutation = true;
    final next = Set<String>.from(state);
    if (!next.add(groupId)) {
      next.remove(groupId);
    }
    final frozen = Set<String>.unmodifiable(next);
    state = frozen;
    unawaited(_persistToPrefs(frozen));
  }

  void expandAll() {
    _hasLocalMutation = true;
    final frozen = Set<String>.unmodifiable(kMyPlanRoutingFolderIds);
    state = frozen;
    unawaited(_persistToPrefs(frozen));
  }

  void collapseAll() {
    _hasLocalMutation = true;
    const frozen = <String>{};
    state = frozen;
    unawaited(_persistToPrefs(frozen));
  }
}

final myPlanRoutingExpandedGroupsProvider =
    NotifierProvider<MyPlanRoutingExpandedGroupsNotifier, Set<String>>(
      MyPlanRoutingExpandedGroupsNotifier.new,
    );

class MyPlanRoutingTreeSection extends ConsumerStatefulWidget {
  final MyPlanRoutingTree tree;
  final MyPlanRoutingDraft? draft;
  final List<MyPlanNodeSummary> nodes;
  final List<MyPlanExternalNode>? externalNodes;
  final bool isAdvancedMode;
  final Future<bool> Function(MyPlanRoutingTree nextTree) onSaveTree;
  final Future<MyPlanExternalNode> Function(MyPlanExternalNodeInput input)?
  onCreateExternalNode;
  final Future<MyPlanExternalNode> Function(
    String id,
    MyPlanExternalNodeInput input,
  )?
  onUpdateExternalNode;
  final Future<void> Function(String id)? onDeleteExternalNode;
  final VoidCallback? onExternalNodesMutated;

  const MyPlanRoutingTreeSection({
    super.key,
    required this.tree,
    this.draft,
    required this.nodes,
    this.externalNodes,
    required this.isAdvancedMode,
    required this.onSaveTree,
    this.onCreateExternalNode,
    this.onUpdateExternalNode,
    this.onDeleteExternalNode,
    this.onExternalNodesMutated,
  });

  @override
  ConsumerState<MyPlanRoutingTreeSection> createState() =>
      _MyPlanRoutingTreeSectionState();
}

class _MyPlanRoutingTreeSectionState
    extends ConsumerState<MyPlanRoutingTreeSection> {
  late MyPlanRoutingTree _saved;
  final _localDraft = MyPlanRoutingDraft();
  MyPlanRoutingDraft get _draft => widget.draft ?? _localDraft;
  late MyPlanRoutingTree _tree;
  bool _list = false;

  late List<MyPlanExternalNode> _externalNodes;
  bool _saving = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    _syncFromWidget(widget);
  }

  @override
  void didUpdateWidget(covariant MyPlanRoutingTreeSection oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.tree != widget.tree ||
        oldWidget.externalNodes != widget.externalNodes) {
      _syncFromWidget(widget);
    }
  }

  void _syncFromWidget(MyPlanRoutingTreeSection source) {
    final mergedExt = source.externalNodes ?? source.tree.externalNodes;
    _externalNodes = List<MyPlanExternalNode>.from(mergedExt);
    _saved = source.tree.copyWith(externalNodes: _externalNodes);
    _reconcileDraft();
  }

  void _reconcileDraft() {
    _draft.changes.removeWhere(
      (key, route) =>
          _draft.valid(_saved, widget.isAdvancedMode, key) &&
          _destination(_saved, key) == route,
    );
  }

  List<MyPlanNodeSummary> get _effectiveNodes =>
      resolveEffectiveMyPlanNodes(widget.nodes, _tree);

  bool get _hasExternalCrudCallbacks =>
      widget.onCreateExternalNode != null &&
      widget.onUpdateExternalNode != null &&
      widget.onDeleteExternalNode != null;

  void _choose(String key, MyPlanSceneRoute route) {
    if (_saving) return;
    final base = _destination(_saved, key);
    setState(() {
      if (route == base) {
        _draft.changes.remove(key);
      } else {
        _draft.changes[key] = route;
      }
      _error = null;
    });
  }

  void _setDefault(String id) =>
      _choose(_rootKey, MyPlanSceneRoute(action: 'custom', outboundId: id));

  Future<void> _persistTree(MyPlanRoutingTree nextTree) async {
    if (_saving) {
      return;
    }
    final original = widget.tree;
    final withLocalExt = nextTree.copyWith(externalNodes: _externalNodes);
    setState(() {
      _saving = true;
      _error = null;
    });
    final ok = await widget.onSaveTree(withLocalExt);
    if (!mounted) {
      return;
    }
    if (!ok) {
      final strings = myPlanRoutingStrings(context);
      setState(() {
        _saving = false;
        _error = strings.saveRoutingTreeError;
      });
      return;
    }
    setState(() {
      if (identical(widget.tree, original)) {
        _saved = withLocalExt;
        _reconcileDraft();
      }
      _saving = false;
    });
  }

  Future<List<MyPlanExternalNode>?> _openExternalNodesSheet() async {
    if (!_hasExternalCrudCallbacks) {
      return null;
    }
    await showFormSheet<void>(
      context: context,
      builder: (_) => MyPlanExternalNodesSheet(
        initialNodes: _externalNodes,
        onCreate: widget.onCreateExternalNode!,
        onUpdate: widget.onUpdateExternalNode!,
        onDelete: widget.onDeleteExternalNode!,
        onNodesChanged: (nextNodes) {
          if (!mounted) {
            return;
          }
          setState(() {
            _externalNodes = nextNodes;
            _saved = _saved.copyWith(externalNodes: nextNodes);
          });
          widget.onExternalNodesMutated?.call();
        },
      ),
    );
    return _externalNodes;
  }

  Future<void> _openOutboundSheet({
    MyPlanOutboundProfile? existing,
    bool asCopy = false,
  }) async {
    if (_saving) {
      return;
    }
    final result = await showFormSheet<MyPlanOutboundProfileEditResult>(
      context: context,
      builder: (_) => MyPlanOutboundProfileSheet(
        advanced: widget.isAdvancedMode,
        tree: _saved,
        nodes: _effectiveNodes,
        externalNodes: _externalNodes,
        initialProfile: existing,
        asCopy: asCopy,
        onManageExternalNodes: _hasExternalCrudCallbacks
            ? _openExternalNodesSheet
            : null,
      ),
    );
    if (!mounted || result == null) {
      return;
    }
    final nextTree = result.deleted
        ? _saved.withoutOutboundProfile(result.profile.id)
        : _saved.withOutboundProfile(
            result.profile,
            setAsDefault: result.setAsDefault,
          );
    final prefs = _saved.preferences;
    if (prefs == null) {
      await _persistTree(nextTree);
      return;
    }
    final routes = [
      for (final route in prefs.favorites)
        if (route.id != result.profile.id) route,
      if (!result.deleted) result.profile,
    ];
    final patch = prefs.patch({
      if (!result.deleted && result.setAsDefault)
        'Default': {'source': 'favorite', 'source_id': result.profile.id},
    }, routes: routes);
    await _persistTree(nextTree.copyWith(preferencePatch: patch));
  }

  Future<void> _openSceneSheet(String sceneKey) async {
    if (_saving) {
      return;
    }
    final route = _tree.sceneOf(sceneKey);
    final result = await showFormSheet<MyPlanSceneRoute>(
      context: context,
      builder: (_) => MyPlanSceneRouteSheet(
        scopeKey: sceneKey,
        scopeTitle: formatMyPlanSceneLabel(
          sceneKey,
          isZh: myPlanRoutingStrings(context).isZh,
        ),
        initialAction: route.action,
        initialOutboundId: route.outboundId,
        defaultOutboundId: _tree.effectiveDefaultOutboundId,
        outboundProfiles: _tree.selectableOutbounds.toList(),
        nodes: _effectiveNodes,
        externalNodes: _externalNodes,
        anthropicGuard: sceneKey == 'AI-Anthropic'
            ? _tree.anthropicGuard
            : null,
      ),
    );
    if (!mounted || result == null) {
      return;
    }
    _choose(sceneKey, result);
  }

  Future<void> _openCustomRuleGroupSheet(MyPlanCustomRuleGroup group) async {
    if (_saving) {
      return;
    }
    final result = await showFormSheet<MyPlanSceneRoute>(
      context: context,
      builder: (_) => MyPlanSceneRouteSheet(
        scopeKey: 'custom_${group.id}',
        scopeTitle: group.name,
        initialAction: group.action,
        initialOutboundId: group.outboundId,
        defaultOutboundId: _tree.effectiveDefaultOutboundId,
        outboundProfiles: _tree.selectableOutbounds.toList(),
        nodes: _effectiveNodes,
        externalNodes: _externalNodes,
      ),
    );
    if (!mounted || result == null) {
      return;
    }
    _choose('custom_${group.id}', result);
  }

  void _toggleGroup(String groupId) {
    ref.read(myPlanRoutingExpandedGroupsProvider.notifier).toggle(groupId);
  }

  Widget? _buildOutboundTelemetryWidget(
    BuildContext context,
    MyPlanOutboundProfile profile,
    MyPlanRoutingStrings strings,
  ) {
    final cs = context.colorScheme;
    if (profile.isManagedEntry) {
      final entry = _effectiveNodes
          .where((n) => n.nodeId == profile.entryId)
          .firstOrNull;
      final opt = _tree.nodeOptions
          .where((n) => n.nodeId == profile.entryId)
          .firstOrNull;
      final qualityLine = formatMyPlanNodeQualityLine(opt, isZh: strings.isZh);
      final style = AppTextStyle.caption1
          .of(context)
          .toTabular
          .copyWith(color: cs.onSurfaceVariant);
      final hasTelemetry = entry != null && entry.hasTelemetry;
      if (hasTelemetry && qualityLine != null) {
        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            MyPlanNodeTelemetryText(
              node: entry,
              isZh: strings.isZh,
              style: style,
            ),
            Text(qualityLine, style: style),
          ],
        );
      }
      if (hasTelemetry) {
        return MyPlanNodeTelemetryText(
          node: entry,
          isZh: strings.isZh,
          style: style,
        );
      }
      if (qualityLine != null) {
        return Text(qualityLine, style: style);
      }
      return null;
    }
    final ext = _externalNodes
        .where((e) => e.id == profile.entryId)
        .firstOrNull;
    if (ext != null) {
      return Text(
        '${formatMyPlanExternalProtocolLabel(ext.protocol)} / ${ext.endpointSummary}',
        style: AppTextStyle.caption1.of(context).toTabular,
      );
    }
    return null;
  }

  Widget _buildToolbar(
    BuildContext context,
    MyPlanRoutingStrings strings, {
    required bool isDesktop,
  }) {
    final title = Text(
      strings.routingTreeTitle,
      style: AppTextStyle.title2.of(context, emphasized: true),
    );
    final actions = Wrap(
      spacing: 14,
      runSpacing: 8,
      alignment: isDesktop ? WrapAlignment.end : WrapAlignment.spaceBetween,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: [
        SegmentedControl<bool>(
          key: const Key('routing_view_switch'),
          size: TonalButtonSize.compact,
          segments: [
            (false, strings.isZh ? '导图' : 'Map'),
            (true, strings.isZh ? '列表' : 'List'),
          ],
          value: _list,
          onChanged: (list) => setState(() => _list = list),
        ),
        if (widget.isAdvancedMode || _saved.preferences == null)
          TextButton.icon(
            key: const Key('routing_manage_routes_button'),
            icon: const GlyphIcon(AppGlyphs.sliders, size: 16),
            label: Text(strings.manageRoutes),
            onPressed: _saving ? null : _manageRoutes,
          ),
        if (widget.isAdvancedMode && _saved.preferences == null) ...[
          TextButton(
            key: const Key('routing_expand_all'),
            onPressed: () => ref
                .read(myPlanRoutingExpandedGroupsProvider.notifier)
                .expandAll(),
            child: Text(strings.isZh ? '展开全部' : 'Expand all'),
          ),
          TextButton(
            key: const Key('routing_collapse_all'),
            onPressed: () => ref
                .read(myPlanRoutingExpandedGroupsProvider.notifier)
                .collapseAll(),
            child: Text(strings.isZh ? '收起全部' : 'Collapse all'),
          ),
        ],
      ],
    );
    if (isDesktop) {
      return Row(
        spacing: 12,
        children: [
          title,
          Expanded(child: actions),
        ],
      );
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      spacing: 12,
      children: [title, actions],
    );
  }

  Future<void> _manageRoutes() async {
    final strings = myPlanRoutingStrings(context);
    final defaultId = _saved.effectiveDefaultOutboundId;
    final routes = _saved.preferences?.favorites ?? _tree.outboundProfiles;
    final action = await showFormSheet<VoidCallback>(
      context: context,
      builder: (context) {
        final colorScheme = context.colorScheme;
        final navigator = Navigator.of(context);
        return Scaffold(
          title: strings.manageRoutes,
          body: ListView(
            shrinkWrap: true,
            padding: EdgeInsets.fromLTRB(16, context.contentTopPadding, 16, 20),
            children: [
              generateSection(
                items: [
                  if (routes.isEmpty)
                    DecorationListItem(
                      key: const Key('narrow_no_outbounds'),
                      title: Text(
                        strings.noOutboundProfilesHint,
                        style: AppTextStyle.footnote
                            .of(context)
                            .copyWith(color: colorScheme.onSurfaceVariant),
                      ),
                    )
                  else
                    for (final ob in routes)
                      ListItem(
                        key: Key('narrow_outbound_${ob.id}'),
                        title: Row(
                          spacing: 8,
                          children: [
                            Flexible(
                              child: Text(
                                ob.name,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                              ),
                            ),
                            if (ob.id == defaultId)
                              Text(
                                strings.isZh ? '默认' : 'Default',
                                style: AppTextStyle.caption2
                                    .of(context, emphasized: true)
                                    .copyWith(color: colorScheme.primary),
                              ),
                          ],
                        ),
                        subtitle: () {
                          final chain = describeMyPlanOutboundChainSummary(
                            ob,
                            nodes: _effectiveNodes,
                            externalNodes: _externalNodes,
                            strings: strings,
                            nodeOptions: _tree.nodeOptions,
                          );
                          final telemetryWidget = _buildOutboundTelemetryWidget(
                            context,
                            ob,
                            strings,
                          );
                          if (telemetryWidget == null) {
                            return Text(
                              chain,
                              style: AppTextStyle.caption1
                                  .of(context)
                                  .toTabular,
                            );
                          }
                          return Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            spacing: 2,
                            children: [
                              Text(
                                chain,
                                style: AppTextStyle.caption1
                                    .of(context)
                                    .toTabular,
                              ),
                              telemetryWidget,
                            ],
                          );
                        }(),

                        trailing: const GlyphIcon(
                          AppGlyphs.chevronForward,
                          size: 18,
                        ),
                        onTap: () => navigator.pop<VoidCallback>(
                          () => _openOutboundSheet(existing: ob),
                        ),
                      ),
                ],
              ),
              const SizedBox(height: 12),
              TonalButton(
                key: const Key('routing_add_outbound_button'),
                glyph: AppGlyphs.addCircle,
                label: strings.addOutboundProfileButton,
                onPressed: () =>
                    navigator.pop<VoidCallback>(() => _openOutboundSheet()),
              ),
              if (_hasExternalCrudCallbacks)
                TextButton(
                  key: const Key('routing_manage_external_button'),
                  onPressed: () =>
                      navigator.pop<VoidCallback>(_openExternalNodesSheet),
                  child: Text(strings.manageExternalNodesButton),
                ),
            ],
          ),
        );
      },
    );
    if (mounted) action?.call();
  }

  Future<void> _chooseDefault() async {
    final choice = await _pickDefaultRoute(context, _tree);
    if (mounted && choice != null) _choose(_rootKey, choice);
  }

  Widget _buildList(
    BuildContext context,
    MyPlanRoutingStrings strings,
    Set<String> expandedGroups,
  ) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      spacing: 12,
      children: [
        generateSection(
          atTop: true,
          items: [
            for (final key in [
              _rootKey,
              if (!widget.isAdvancedMode) ..._basicScenes,
            ])
              DecorationListItem(
                key: Key('narrow_basic_scene_$key'),
                leading: GlyphIcon(_routeIcon(key), size: 18),
                title: Row(
                  spacing: 10,
                  children: [
                    Expanded(
                      child: Text(
                        key == _rootKey
                            ? strings.defaultOutboundTitle
                            : formatMyPlanSceneLabel(key, isZh: strings.isZh),
                      ),
                    ),
                    Flexible(
                      child: Text(
                        _routeLabel(_tree, key, strings),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: AppTextStyle.subheadline
                            .of(context)
                            .copyWith(
                              color: _draft.changes.containsKey(key)
                                  ? context.colorScheme.primary
                                  : context.colorScheme.onSurfaceVariant,
                            ),
                      ),
                    ),
                  ],
                ),
                trailing: const GlyphIcon(AppGlyphs.chevronForward, size: 16),
                onPressed: _saving
                    ? null
                    : key == _rootKey
                    ? _chooseDefault
                    : () => _openSceneSheet(key),
              ),
          ],
        ),
        if (widget.isAdvancedMode)
          _buildNarrowAdvancedRules(context, strings, expandedGroups)
        else
          _ManagedSettings(tree: _tree),
      ],
    );
  }

  Widget _buildNarrowAdvancedRules(
    BuildContext context,
    MyPlanRoutingStrings strings,
    Set<String> expandedGroups,
  ) {
    final colorScheme = context.colorScheme;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      spacing: 12,
      children: [
        for (final group in _routingGroups(strings))
          generateSection(
            items: [
              ListItem(
                key: Key('narrow_folder_${group.id}'),
                leading: GlyphIcon(
                  expandedGroups.contains(group.id)
                      ? AppGlyphs.chevronDown
                      : AppGlyphs.chevronForward,
                  size: 18,
                ),
                title: Text(group.title),
                subtitle: group.id == 'google_services'
                    ? Text(
                        strings.isZh
                            ? 'Gemini 归入 AI 策略'
                            : 'Gemini in AI Policies',
                      )
                    : null,
                trailing: Text(
                  '${group.scenes.length}',
                  style: AppTextStyle.caption1.of(context).toTabular,
                ),
                onTap: () => _toggleGroup(group.id),
              ),
              if (expandedGroups.contains(group.id))
                for (final sceneKey in group.scenes)
                  _buildNarrowSceneRow(
                    context,
                    sceneKey: sceneKey,
                    strings: strings,
                    colorScheme: colorScheme,
                  ),
            ],
          ),
        if (_tree.customRuleGroups.isNotEmpty)
          generateSection(
            items: [
              ListItem(
                key: const Key('narrow_folder_custom_rules'),
                leading: GlyphIcon(
                  expandedGroups.contains('custom_rules')
                      ? AppGlyphs.chevronDown
                      : AppGlyphs.chevronForward,
                  size: 18,
                ),
                title: Text(strings.advancedGroupCustomRules),
                trailing: Text(
                  '${_tree.customRuleGroups.length}',
                  style: AppTextStyle.caption1.of(context).toTabular,
                ),
                onTap: () => _toggleGroup('custom_rules'),
              ),
              if (expandedGroups.contains('custom_rules'))
                for (final ruleGroup in _tree.customRuleGroups)
                  ListItem(
                    key: Key('narrow_custom_rule_${ruleGroup.id}'),
                    title: Text(ruleGroup.name),
                    subtitle: Text(
                      '${formatMyPlanCustomRuleFormatLabel(ruleGroup.format)} / ${_routeLabel(_tree, 'custom_${ruleGroup.id}', strings)}',
                    ),
                    trailing: const GlyphIcon(
                      AppGlyphs.chevronForward,
                      size: 18,
                    ),
                    onTap: _saving
                        ? null
                        : () => _openCustomRuleGroupSheet(ruleGroup),
                  ),
            ],
          ),
      ],
    );
  }

  Widget _buildNarrowSceneRow(
    BuildContext context, {
    required String sceneKey,
    required MyPlanRoutingStrings strings,
    required ColorScheme colorScheme,
  }) {
    final route = _tree.sceneOf(sceneKey);
    final guard = _tree.anthropicGuard;
    final isAnthropicBlocked = sceneKey == 'AI-Anthropic' && guard.autoBlocked;
    final isAnthropicSafeFailClosed =
        sceneKey == 'AI-Anthropic' &&
        !guard.autoBlocked &&
        route.action == 'custom' &&
        !(_tree.outboundById(route.outboundId)?.egressFallbackEnabled ?? false);

    final subtitleText = isAnthropicBlocked && guard.reason.isNotEmpty
        ? guard.reason
        : _routeLabel(_tree, sceneKey, strings);

    return DecorationListItem(
      key: Key('narrow_scene_$sceneKey'),
      invalid: isAnthropicBlocked,
      title: Row(
        spacing: 8,
        children: [
          Flexible(
            child: Text(
              formatMyPlanSceneLabel(sceneKey, isZh: strings.isZh),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: isAnthropicBlocked
                  ? TextStyle(color: colorScheme.onErrorContainer)
                  : null,
            ),
          ),
          if (isAnthropicBlocked)
            MyPlanFailClosedBadge(
              key: const Key('narrow_anthropic_auto_blocked_badge'),
              label: strings.anthropicAutoBlockedBadge,
            )
          else if (isAnthropicSafeFailClosed)
            MyPlanFailClosedBadge(
              key: const Key('narrow_anthropic_fail_closed_badge'),
              label: strings.failClosedBadge,
            ),
        ],
      ),
      subtitle: Text(
        subtitleText,
        style: isAnthropicBlocked
            ? TextStyle(color: colorScheme.onErrorContainer)
            : null,
      ),
      trailing: GlyphIcon(
        AppGlyphs.chevronForward,
        size: 18,
        color: isAnthropicBlocked ? colorScheme.onErrorContainer : null,
      ),
      onPressed: _saving ? null : () => _openSceneSheet(sceneKey),
    );
  }

  @override
  Widget build(BuildContext context) {
    final strings = myPlanRoutingStrings(context);
    _tree = _draft.apply(_saved, widget.isAdvancedMode);
    final expandedGroups = ref.watch(myPlanRoutingExpandedGroupsProvider);
    final invalid = _draft.changes.keys.any(
      (key) => !_draft.valid(_saved, widget.isAdvancedMode, key),
    );

    return LayoutBuilder(
      builder: (context, constraints) {
        final isDesktop = constraints.maxWidth >= 840;
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          spacing: 14,
          children: [
            _buildToolbar(context, strings, isDesktop: isDesktop),
            if (_error != null) ErrorBanner(message: _error),
            if (_tree.anthropicGuard.autoBlocked && !widget.isAdvancedMode)
              MyPlanAnthropicBlockedCallout(
                key: const Key('routing_basic_anthropic_blocked_callout'),
                guard: _tree.anthropicGuard,
                strings: strings,
              ),
            if (_tree.preferences != null)
              _RouteComposer(
                tree: _tree,
                draft: _draft.routes,
                advanced: widget.isAdvancedMode,
                list: _list,
                save: widget.onSaveTree,
                saveFavorite: (route) =>
                    _openOutboundSheet(existing: route, asCopy: true),
              )
            else if (!_list && !(isDesktop && widget.isAdvancedMode))
              _RoutingBranchMap(
                tree: _tree,
                advanced: widget.isAdvancedMode,
                nodes: _effectiveNodes,
                desktop: isDesktop,
                expanded: expandedGroups,
                toggle: _toggleGroup,
                changes: _draft.changes.keys.toSet(),
                choose: _saving ? null : _choose,
              ),
            if (_tree.preferences == null &&
                !_list &&
                isDesktop &&
                widget.isAdvancedMode)
              MyPlanRoutingMindmapCanvas(
                key: const Key('routing_mindmap_canvas'),
                tree: _tree,
                nodes: _effectiveNodes,
                isAdvancedMode: widget.isAdvancedMode,
                expandedGroups: expandedGroups,
                onToggleGroup: _toggleGroup,
                onTapScene: _openSceneSheet,
                onTapCustomRuleGroup: _openCustomRuleGroupSheet,
                onTapEditOutbound: (ob) => _openOutboundSheet(existing: ob),
                onSetDefaultOutbound: _setDefault,
                onTapAddOutbound: () => _openOutboundSheet(),
              )
            else if (_tree.preferences == null && _list)
              _buildList(context, strings, expandedGroups),
            if (invalid)
              Text(
                strings.isZh
                    ? '部分草稿需要进阶模式或引用了已移除的线路，请重新选择或撤销。'
                    : 'Some edits need advanced mode or reference removed routes. Review or undo them.',
              ),
            if (_draft.changes.isNotEmpty)
              Wrap(
                alignment: WrapAlignment.spaceBetween,
                spacing: 8,
                children: [
                  TextButton.icon(
                    key: const Key('routing_undo'),
                    onPressed: _saving
                        ? null
                        : () => setState(() {
                            _draft.changes.clear();
                            _error = null;
                          }),
                    icon: const GlyphIcon(AppGlyphs.undo, size: 16),
                    label: Text(strings.isZh ? '撤销' : 'Undo'),
                  ),
                  FilledButton(
                    key: const Key('routing_save'),
                    onPressed: _saving || invalid
                        ? null
                        : () => _persistTree(_tree),
                    child: Text(
                      "${strings.isZh ? '保存并应用' : 'Save & apply'} (${_draft.changes.length})",
                    ),
                  ),
                ],
              ),
          ],
        );
      },
    );
  }
}
