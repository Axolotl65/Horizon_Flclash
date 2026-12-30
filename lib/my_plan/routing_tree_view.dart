import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:fl_clash/common/common.dart';
import 'package:fl_clash/models/models.dart' show TrafficShowExt;
import 'package:fl_clash/providers/providers.dart';
import 'package:fl_clash/features/form/form.dart';
import 'package:fl_clash/ui/icons/icons.dart';
import 'package:fl_clash/ui/ui.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:shared_preferences_platform_interface/method_channel_shared_preferences.dart';
import 'package:shared_preferences_platform_interface/shared_preferences_platform_interface.dart';

import 'managed_dashboard.dart';
import 'route_measurements.dart';
import 'models.dart';
import 'outbound_transport.dart';
import 'outbound_transport_section.dart';
import 'plan_sections.dart';

import 'routing_outbound_sheets.dart';
import 'routing_sheets.dart';
import 'routing_strings.dart';
import 'routing_tree_models.dart';

part 'route_composer.dart';
part 'route_map.dart';
part 'route_diagram.dart';
part 'route_comparison.dart';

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
}

final myPlanRoutingExpandedGroupsProvider =
    NotifierProvider<MyPlanRoutingExpandedGroupsNotifier, Set<String>>(
      MyPlanRoutingExpandedGroupsNotifier.new,
    );

Widget _routeSwitch(BuildContext context, SegmentedControl<bool> control) {
  final cs = context.colorScheme;
  return SurfaceScope(
    level: SurfaceLevel.card,
    child: Theme(
      data: Theme.of(context).copyWith(
        colorScheme: cs.copyWith(
          primary: cs.brightness == Brightness.dark
              ? cs.surfaceBright
              : cs.surface,
          onPrimary: cs.onSurface,
        ),
      ),
      child: control,
    ),
  );
}

class MyPlanRoutingTreeSection extends ConsumerStatefulWidget {
  final MyPlanRoutingTree tree;
  final RouteDraft? draft;
  final Widget? navigation, cfShortcut;
  final VoidCallback? onOpenWeb;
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
    this.navigation,
    this.onOpenWeb,
    this.cfShortcut,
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
  final _localDraft = RouteDraft();
  RouteDraft get _draft => widget.draft ?? _localDraft;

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
    _saved = source.tree.copyWith(
      externalNodes: _externalNodes,
      outboundProfiles: source.tree.preferences!.favorites,
    );
  }

  List<MyPlanNodeSummary> get _effectiveNodes =>
      resolveEffectiveMyPlanNodes(widget.nodes, _saved);

  bool get _hasExternalCrudCallbacks =>
      widget.onCreateExternalNode != null &&
      widget.onUpdateExternalNode != null &&
      widget.onDeleteExternalNode != null;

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
    final prefs = _saved.preferences!;
    final routes = [
      for (final route in prefs.favorites)
        if (route.id != result.profile.id) route,
      if (!result.deleted) result.profile,
    ];
    final patch = prefs.patch({
      if (!result.deleted && result.setAsDefault)
        'Default': {'source': 'favorite', 'source_id': result.profile.id},
    }, routes: routes);
    await _persistTree(
      _saved.copyWith(outboundProfiles: routes, preferencePatch: patch),
    );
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
      final opt = _saved.nodeOptions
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
    final title =
        widget.navigation ??
        Text(
          strings.routingTreeTitle,
          style: AppTextStyle.title2.of(context, emphasized: true),
        );
    if (!widget.isAdvancedMode) return title;
    final actions = Wrap(
      spacing: 14,
      runSpacing: 8,
      alignment: isDesktop ? WrapAlignment.end : WrapAlignment.spaceBetween,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: [
        _routeSwitch(
          context,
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
        ),
        if (widget.onOpenWeb == null)
          TextButton.icon(
            key: const Key('routing_manage_routes_button'),
            icon: const GlyphIcon(AppGlyphs.sliders, size: 16),
            label: Text(strings.manageRoutes),
            onPressed: _saving ? null : _manageRoutes,
          ),
      ],
    );
    if (isDesktop || widget.onOpenWeb != null) {
      return Row(
        spacing: 12,
        children: [
          Expanded(child: title),
          if (widget.onOpenWeb != null) actions else Expanded(child: actions),
        ],
      );
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      spacing: 6,
      children: [title, actions],
    );
  }

  Future<void> _manageRoutes() async {
    final strings = myPlanRoutingStrings(context);
    final defaultId = _saved.preferences!.overrides['Default']?['source_id'];
    final routes = _saved.preferences!.favorites;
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
                            nodeOptions: _saved.nodeOptions,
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

  @override
  Widget build(BuildContext context) {
    final strings = myPlanRoutingStrings(context);
    return LayoutBuilder(
      builder: (context, constraints) {
        final isDesktop = constraints.maxWidth >= 840;
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          spacing: widget.onOpenWeb == null ? 14 : 8,
          children: [
            _buildToolbar(context, strings, isDesktop: isDesktop),
            if (_error != null) ErrorBanner(message: _error),
            if (_saved.anthropicGuard.autoBlocked && !widget.isAdvancedMode)
              MyPlanAnthropicBlockedCallout(
                key: const Key('routing_basic_anthropic_blocked_callout'),
                guard: _saved.anthropicGuard,
                strings: strings,
              ),
            if (!widget.isAdvancedMode)
              generateSection(
                items: [
                  DecorationListItem(
                    key: const Key('routing_inherited'),
                    title: Text(
                      strings.isZh
                          ? '线路与分流由管理员设置'
                          : 'Routes are managed by your administrator',
                    ),
                  ),
                ],
              )
            else
              _RouteComposer(
                cfShortcut: widget.cfShortcut,
                nodes: {for (final node in widget.nodes) node.nodeId: node},
                tree: _saved,
                draft: _draft,
                list: _list,
                onOpenWeb: widget.onOpenWeb,
                save: widget.onSaveTree,
                saveFavorite: (route) =>
                    _openOutboundSheet(existing: route, asCopy: true),
              ),
          ],
        );
      },
    );
  }
}
