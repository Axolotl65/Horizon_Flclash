part of 'routing_tree_models.dart';

typedef RouteFields = Map<String, dynamic>;

RouteFields routeFields(Object? value) => value == null
    ? <String, dynamic>{}
    : Map<String, dynamic>.from(value as Map);

class RoutePreferences {
  final RouteFields json;
  final int revision, templateRevision;
  final Map<String, RouteFields> overrides, resolved, baseline;
  final List<RouteFields> recommendations;
  final List<MyPlanOutboundProfile> favorites;

  static Map<String, RouteFields> _scenes(Object? input) => {
    for (final entry in routeFields(input).entries)
      entry.key: routeFields(entry.value),
  };

  RoutePreferences(this.json)
    : revision = json['revision'] as int,
      templateRevision = json['template_revision'] as int,
      overrides = _scenes(json['overrides']),
      resolved = _scenes(json['resolved']),
      baseline = _scenes(json['baseline']),
      recommendations = [
        for (final row in json['recommendations'] as List? ?? const [])
          routeFields(row),
      ],
      favorites = [
        for (final row in json['favorites'] as List? ?? const [])
          MyPlanOutboundProfile.fromJson(routeFields(row)),
      ];

  int? get policyRevision => json['policy_revision'] as int?;
  late final candidates = _scenes(json['candidates']);

  bool editable(String scene) =>
      policyRevision != null && candidates[scene]?['editable'] == true;

  bool allowsAction(String scene, String action) {
    final actions = candidates[scene]?['actions'] as List?;
    if (actions != null) return actions.contains(action);
    return switch (scene) {
      'Default' => action == 'custom',
      'AdBlock' => action == 'reject' || action == 'direct',
      'CN-Direct' => action == 'direct' || action == 'custom',
      _ => !scene.startsWith('AI-') || action != 'direct',
    };
  }

  bool permits(String scene, String segment, String nodeId) =>
      editable(scene) &&
      (candidates[scene]?[segment] as List?)?.contains(nodeId) == true;

  bool permitsPlan(String scene, String entry, String field, String plan) {
    final plans = candidates[scene]?[field] as Map?;
    return editable(scene) && (plans?[entry] as List?)?.contains(plan) == true;
  }

  String? deniedNode(String scene, RouteFields choice) {
    final exit = choice['exit'];
    for (final (segment, node) in [
      ('entry', choice['entry']),
      ('exit', exit),
      for (final backup in exit?['fallbacks'] as List? ?? const [])
        ('exit', backup),
    ]) {
      if (node?['kind'] == 'managed' && !permits(scene, segment, node['id'])) {
        return node['id'] as String;
      }
    }
    final access = choice['access'];
    final entry = choice['entry'] ?? resolved[scene]?['entry'];
    if (entry?['kind'] == 'managed' && access != null) {
      final nodeId = entry['id'] as String;
      final directions = access['xhttp_directions'];
      for (final (field, plan) in [
        ('plans', access['entry_plan_id']),
        ('upload_plans', directions?['upload']?['plan_id']),
        ('download_plans', directions?['download']?['plan_id']),
      ]) {
        if (plan is String &&
            plan.isNotEmpty &&
            !isEntryPlanIntent(plan) &&
            !permitsPlan(scene, nodeId, field, plan)) {
          return nodeId;
        }
      }
    }
    final transport = access?['xhttp_transport'];
    for (final (segment, key) in [
      ('upload', 'uplink'),
      ('download', 'downlink'),
    ]) {
      final id = transport?[key]?['relay_node_id'] as String?;
      if (id == null) continue;
      if (!permits(scene, segment, id)) return id;
      if (segment == 'upload' &&
          (transport['split'] != true || transport['downlink'] == null) &&
          !permits(scene, 'download', id)) {
        return id;
      }
    }
    return null;
  }

  String reason(String scene, String id) =>
      switch (candidates[scene]?['reasons']?[id]) {
        'node_unavailable' => '节点不可用',
        'scene_managed' => '此场景由订阅管理',
        'download_only' => '仅可用于下行',
        'default_denied' => '不可设为默认线路',
        'usage_excluded' => '此用途不可用',
        'manual_denied' => '不允许手动选择',
        'upload_only' => '仅可用于上行',
        'missing_relay_evidence' => '中转尚未确认',
        'account_revoked' => '授权已撤回',
        _ => '当前策略不可选',
      };

  RouteFields patch(
    Map<String, RouteFields> edits, {
    List<MyPlanOutboundProfile>? routes,
    List<MyPlanCustomRuleGroup>? rules,
  }) => {
    'base_revision': revision,
    'template_revision': templateRevision,
    if (policyRevision != null) 'policy_revision': policyRevision,
    'changes': [
      for (final edit in edits.entries) _change(edit.key, edit.value),
    ],
    if (routes != null) 'favorites': [for (final item in routes) item.toJson()],
    if (rules != null)
      'custom_rule_groups': [for (final item in rules) item.toJson()],
  };

  RouteFields _change(String scene, RouteFields after) {
    final before = overrides[scene] ?? const {};
    if (after.isEmpty) return {'scene': scene, 'reset': true};
    final set = <String, dynamic>{
      for (final field in after.keys)
        if (!const DeepCollectionEquality().equals(
              before[field],
              after[field],
            ) ||
            field == 'source' && before['source_id'] != after['source_id'] ||
            field == 'source_id' && before['source'] != after['source'])
          field: after[field],
    };
    final clear = [
      for (final key in before.keys)
        if (key != 'source_id' && !after.containsKey(key)) key,
    ];
    return {
      'scene': scene,
      if (set.isNotEmpty) 'set': set,
      if (clear.isNotEmpty) 'clear': clear,
    };
  }

  bool confirms(RouteFields request) {
    if (policyRevision != request['policy_revision'] ||
        revision <= request['base_revision']) {
      return false;
    }
    const eq = DeepCollectionEquality();
    for (final change in request['changes'] as List) {
      final actual = overrides[change['scene']] ?? const {};
      if (change['reset'] == true && actual.isNotEmpty) return false;
      for (final key in change['clear'] as List? ?? const []) {
        if (actual.containsKey(key)) return false;
      }
      for (final item in routeFields(change['set']).entries) {
        if (!eq.equals(actual[item.key], item.value)) return false;
      }
    }
    return !request.containsKey('favorites') ||
        eq.equals(request['favorites'], [
          for (final route in favorites) route.toJson(),
        ]);
  }
}

RouteFields favoriteChoice(MyPlanOutboundProfile route) {
  final json = route.toJson();
  return {
    'action': 'custom',
    'entry': {'kind': route.entryKind, 'id': route.entryId},
    'access': {
      'protocol': route.protocol.isEmpty ? 'auto' : route.protocol,
      for (final key in [
        'entry_plan_id',
        'xhttp_mode',
        'xhttp_directions',
        'xhttp_transport',
      ])
        if (json.containsKey(key)) key: json[key],
    },
    'exit': {
      'kind': route.exitMode == 'egress' ? route.exitKind : route.exitMode,
      if (route.exitMode == 'egress') 'id': route.exitId,
      'fallbacks': [
        if (route.egressFallbackEnabled)
          for (final item in route.fallbackExits) item.toJson(),
      ],
    },
  };
}

class RouteDraft {
  final edits = <String, RouteFields>{};
  RoutePreferences? base;
  int? devicePlanVersion;
  String scene = 'Default';
  String? expanded;

  RouteFields intent(RoutePreferences prefs, String id) =>
      edits[id] ?? prefs.overrides[id] ?? const {};

  RouteFields preview(
    RoutePreferences prefs,
    String id, {
    RouteFields? override,
  }) {
    if (override == null &&
        !edits.containsKey(id) &&
        !edits.containsKey('Default')) {
      final saved = prefs.resolved[id];
      if (saved != null) return saved;
    }
    final choice = override ?? intent(prefs, id);
    final saved = prefs.resolved[id];
    if (saved?['source'] == 'scene' &&
        !edits.containsKey(id) &&
        override == null) {
      return saved!;
    }
    final defaults = id == 'Default'
        ? <String, dynamic>{}
        : preview(prefs, 'Default');
    final source = switch (choice['source']) {
      'default' => defaults,
      'recommendation' => routeFields(
        prefs.recommendations
            .where((r) => r['id'] == choice['source_id'])
            .firstOrNull?['choice'],
      ),
      'favorite' => switch (prefs.favorites
          .where((r) => r.id == choice['source_id'])
          .firstOrNull) {
        final route? => favoriteChoice(route),
        null => <String, dynamic>{},
      },
      _ => prefs.baseline[id] ?? <String, dynamic>{},
    };
    final result = {
      ...(id == 'Default'
          ? prefs.baseline[id] ?? const <String, dynamic>{}
          : defaults),
      ...source,
      ...choice,
    };
    if (choice['action'] == null &&
        choice.keys.any(const ['entry', 'access', 'exit'].contains)) {
      result['action'] = 'custom';
    }
    return result;
  }

  void replace(
    RoutePreferences prefs,
    String id,
    RouteFields choice, {
    int? devicePlanVersion,
  }) {
    if (const DeepCollectionEquality().equals(
      prefs.overrides[id] ?? const {},
      choice,
    )) {
      edits.remove(id);
    } else {
      if (base == null) {
        base = prefs;
        this.devicePlanVersion = devicePlanVersion;
      }
      edits[id] = choice;
    }
    if (edits.isEmpty) clear();
  }

  // Replay only fields edited against the original revision.
  void rebase(RoutePreferences prefs) {
    final changes = base!.patch(edits)['changes'] as List;
    final version = devicePlanVersion;
    clear();
    for (final change in changes) {
      final id = change['scene'] as String;
      final value = {...?prefs.overrides[id]};
      if (change['reset'] == true) {
        value.clear();
      } else {
        for (final key in change['clear'] as List? ?? const []) {
          value.remove(key);
          if (key == 'source') value.remove('source_id');
        }
        final set = routeFields(change['set']);
        if (set.containsKey('source')) value.remove('source_id');
        value.addAll(set);
      }
      replace(prefs, id, value, devicePlanVersion: version);
    }
  }

  void clear() {
    edits.clear();
    base = null;
    devicePlanVersion = null;
  }
}
