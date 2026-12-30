import 'package:fl_clash/common/common.dart';
import 'package:fl_clash/enum/enum.dart';
import 'package:fl_clash/models/models.dart';
import 'package:fl_clash/providers/providers.dart';
import 'package:fl_clash/ui/ui.dart';
import 'package:fl_clash/widgets/widgets.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'managed_surface.dart';
import 'route_measurements.dart';
import 'routing_strings.dart';
import 'routing_tree_models.dart';
import 'state.dart';
import 'subscription_sync.dart';

const _scenes = ['Default', ...myPlanRoutingTreeSceneKeys, 'Final'];

String _group(String scene) => scene == 'Default' ? 'PROXY' : scene;

// Read the core's current choice, including automatic failover. A saved
// selection may predate the current profile or disagree with the core.
String? dashboardLeaf(List<Group> groups, String scene) {
  var name = _group(scene);
  final visited = <String>{};
  while (visited.add(name)) {
    final group = groups.getGroup(name);
    if (group == null) {
      return visited.length > 1 && name != 'DIRECT' && name != 'REJECT'
          ? name
          : null;
    }
    if (group.type == GroupType.LoadBalance ||
        group.type == GroupType.Relay ||
        !group.all.any((member) => member.name == group.now)) {
      return null;
    }
    name = group.realNow;
  }
  return null;
}

final _pathsProvider = Provider.autoDispose<Map<String, RoutePath>>((ref) {
  if (!ref.watch(myPlanManagedActiveProvider) ||
      ref.watch(effectiveOutboundModeProvider) != Mode.rule) {
    return {};
  }
  final paths = ref.watch(routePathsProvider);
  return paths.isLoading || paths.hasError ? {} : paths.value ?? {};
});

final dashboardActivePathsProvider =
    Provider.autoDispose<Map<String, RoutePath>>((ref) {
      final paths = ref.watch(_pathsProvider);
      if (paths.isEmpty) return {};
      final groups = ref.watch(groupsProvider);
      return {
        for (final scene in _scenes)
          if (groups.getGroup(_group(scene)) != null)
            scene: ?paths[dashboardLeaf(groups, scene)],
      };
    });

typedef DashboardBackup = ({String group, String from, String to});

DashboardBackup? dashboardBackup({
  required String scene,
  required List<Group> groups,
  required Map<String, RoutePath> paths,
  required Set<String> healthy,
  required int? Function(String) latency,
}) {
  if (!_scenes.contains(scene)) return null;
  final group = groups.getGroup(_group(scene));
  if (group == null ||
      group.type != GroupType.Selector ||
      group.hidden == true) {
    return null;
  }
  // Never edit a selector used as another rule's upstream. GLOBAL is the
  // core's synthetic inventory, not a rule in managed rule mode.
  if (groups.any(
    (g) => g.name != 'GLOBAL' && g.all.any((p) => p.name == group.name),
  )) {
    return null;
  }
  final from = dashboardLeaf(groups, scene);
  final current = paths[from];
  if (from == null ||
      current == null ||
      current.exit != null ||
      (latency(from) ?? 0) >= 0) {
    return null;
  }
  for (final member in group.all) {
    final name = member.name;
    final path = paths[name];
    if (name == 'DIRECT' ||
        name == 'REJECT' ||
        path == null ||
        path.exit != null ||
        path.entry == current.entry ||
        groups.getGroup(name) != null ||
        !healthy.contains(path.entry) ||
        (latency(name) ?? 0) <= 0) {
      continue;
    }
    return (group: group.name, from: from, to: name);
  }
  return null;
}

final _backupProvider = Provider.autoDispose.family<DashboardBackup?, String>((
  ref,
  scene,
) {
  final paths = ref.watch(_pathsProvider);
  final session = ref.watch(myPlanSessionProvider);
  if (paths.isEmpty || session == null) return null;
  final dashboard = ref.watch(myPlanDashboardProvider(session));
  if (dashboard.isLoading || dashboard.hasError || dashboard.value == null) {
    return null;
  }
  return dashboardBackup(
    scene: scene,
    groups: ref.watch(groupsProvider),
    paths: paths,
    healthy: {
      for (final n in dashboard.requireValue.entries)
        if (n.isHealthy && !n.isQuotaProtected) n.nodeId,
    },
    latency: (name) =>
        ref.watch(delayTestPhaseProvider(proxyName: name)) == null
        ? ref.watch(delayProvider(proxyName: name))
        : null,
  );
});

final dashboardFallbackProvider = Provider.autoDispose
    .family<void Function(BuildContext)?, String>((ref, scene) {
      final backup = ref.watch(_backupProvider(scene));
      if (backup == null) return null;
      final input = ref.watch(myPlanSubscriptionSyncProvider)?.input;
      if (input == null) return null;
      return (context) async {
        final zh = myPlanRoutingStrings(context).isZh;
        final container = ProviderScope.containerOf(context, listen: false);
        bool current() =>
            context.mounted &&
            container.read(myPlanSubscriptionSyncProvider)?.input == input &&
            container.read(_backupProvider(scene)) == backup;
        final confirmed = await dialogs.showCommonDialog<bool>(
          context: context,
          child: Builder(
            builder: (dialog) => AlertDialog(
              title: zh ? '切换本机备用线路' : 'Switch backup on this device',
              actions: [
                TextButton(
                  onPressed: () => Navigator.of(dialog).pop(false),
                  child: Text(zh ? '取消' : 'Cancel'),
                ),
                TextButton(
                  onPressed: () => Navigator.of(dialog).pop(true),
                  child: Text(zh ? '确认切换' : 'Switch'),
                ),
              ],
              child: Text(
                '$scene · ${backup.from} → ${backup.to}\n${zh ? '仅影响本机新连接，重新加载配置后可能恢复。' : 'New connections only. Reloading the profile may reset this choice.'}',
              ),
            ),
          ),
        );
        if (confirmed != true) return;
        void stale() => dialogs.showBanner(
          zh ? '线路状态已变化，请重新检测' : 'Routes changed. Test again.',
          level: BannerLevel.warning,
        );
        if (!current()) return stale();
        final core = container.read(coreHandlerProvider);
        final url = container.read(realTestUrlProvider());
        final timeout = container.read(appSettingProvider).delayTestTimeout;
        Future<Delay> probe(String name) => core.testDelay(
          TestDelayParams(proxyName: name, testUrl: url, timeout: timeout),
        );
        Future<void> refresh() async {
          final groups = await core.getProxiesGroups(
            sortType: container.read(proxiesStyleSettingProvider).sortType,
            delayMap: container.read(delayDataSourceProvider),
            selectedMap: container.read(selectedMapProvider),
            defaultTestUrl: url,
          );
          if (container.read(myPlanSubscriptionSyncProvider)?.input == input) {
            container.read(groupsProvider.notifier).value = groups;
          }
        }

        try {
          final (old, next) = await (probe(backup.from), probe(backup.to)).wait;
          if (!current()) return stale();
          container.read(delayDataSourceProvider.notifier).setDelays([
            old,
            next,
          ]);
          await refresh();
          if ((old.value ?? 0) >= 0 || (next.value ?? 0) <= 0 || !current()) {
            return stale();
          }
          final result = await core.changeProxy(
            ChangeProxyParams(groupName: backup.group, proxyName: backup.to),
          );
          await refresh();
          if (result.message.isEmpty &&
              container.read(myPlanSubscriptionSyncProvider)?.input == input &&
              container.read(groupsProvider).getGroup(backup.group)?.now ==
                  backup.to) {
            dialogs.showBanner(
              zh ? '已切换本机备用线路' : 'Switched on this device',
              level: BannerLevel.success,
            );
            return;
          }
        } catch (_) {
          container.read(proxiesActionProvider.notifier).updateGroupsDebounce();
        }
        dialogs.showBanner(
          zh
              ? '无法确认切换结果，请查看当前线路'
              : 'Switch unconfirmed. Check the current route.',
          level: BannerLevel.warning,
        );
      };
    });
