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

  bool get pending => json['legacy_pending'] == true;
  bool get giaAllowed => json['gia_allowed'] == true;

  RouteFields patch(
    Map<String, RouteFields> edits, {
    List<MyPlanOutboundProfile>? routes,
    List<MyPlanCustomRuleGroup>? rules,
  }) => {
    'base_revision': revision,
    'template_revision': templateRevision,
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
    if (revision <= request['base_revision']) return false;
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

  void replace(RoutePreferences prefs, String id, RouteFields choice) {
    if (const DeepCollectionEquality().equals(
      prefs.overrides[id] ?? const {},
      choice,
    )) {
      edits.remove(id);
    } else {
      base ??= prefs;
      edits[id] = choice;
    }
    if (edits.isEmpty) base = null;
  }

  // Replay only fields edited against the original revision.
  void rebase(RoutePreferences prefs) {
    final changes = base!.patch(edits)['changes'] as List;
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
      replace(prefs, id, value);
    }
  }

  void clear() {
    edits.clear();
    base = null;
  }
}
