import 'package:fl_clash/enum/enum.dart';
import 'package:fl_clash/models/models.dart';
import 'package:fl_clash/my_plan/dashboard_fallback.dart';
import 'package:fl_clash/my_plan/route_measurements.dart';
import 'package:flutter_test/flutter_test.dart';

Group group(
  String name,
  String now,
  List<String> members, {
  GroupType type = GroupType.Selector,
}) => Group(
  name: name,
  now: now,
  type: type,
  all: [for (final member in members) Proxy(name: member, type: 'Vless')],
);

void main() {
  const paths = <String, RoutePath>{
    'A': (entry: 'entryA', exit: null),
    'B': (entry: 'entryB', exit: null),
    'Chain': (entry: 'entryA', exit: 'exitB'),
  };
  DashboardBackup? choice(
    List<Group> groups, {
    String scene = 'Google',
    int? delay = 30,
    Set<String> healthy = const {'entryB'},
  }) => dashboardBackup(
    scene: scene,
    groups: groups,
    paths: paths,
    healthy: healthy,
    latency: (proxy) => proxy == 'A' || proxy == 'Chain' ? -1 : delay,
  );

  test('inherits the active path but can change only the scene selector', () {
    final groups = [
      group('Google', 'PROXY', ['PROXY', 'REJECT', 'B']),
      group('PROXY', 'A', ['A', 'B']),
    ];
    expect(dashboardLeaf(groups, 'Google'), 'A');
    expect(choice(groups), (group: 'Google', from: 'A', to: 'B'));
    expect(choice(groups, scene: 'Default'), isNull);
    expect(choice([groups.last], scene: 'Default'), (
      group: 'PROXY',
      from: 'A',
      to: 'B',
    ));
    expect(choice(groups, delay: null), isNull);
    expect(choice(groups, healthy: {}), isNull);
  });

  test(
    'follows automatic recovery and rejects cycles and stale selections',
    () {
      final groups = [
        group('Google', 'Auto', ['Auto', 'B']),
        group('Auto', 'B', ['A', 'B'], type: GroupType.Fallback),
      ];
      expect(dashboardLeaf(groups, 'Google'), 'B');
      expect(choice(groups), isNull);
      expect(
        dashboardLeaf([
          group('Google', 'Google', ['Google']),
        ], 'Google'),
        isNull,
      );
      expect(
        dashboardLeaf([
          group('Google', 'A', ['B']),
        ], 'Google'),
        isNull,
      );
    },
  );

  test(
    'never replaces a terminal action, a chain, or a missing group member',
    () {
      for (final current in ['DIRECT', 'REJECT', 'Chain', 'unknown']) {
        expect(
          choice([
            group('Google', current, [current, 'B']),
          ]),
          isNull,
        );
      }
      expect(
        choice([
          group('Google', 'A', ['A', 'Chain', 'DIRECT', 'REJECT']),
        ]),
        isNull,
      );
      expect(
        choice([
          group('Google', 'A', ['A', 'B'], type: GroupType.Fallback),
        ]),
        isNull,
      );
    },
  );
}
