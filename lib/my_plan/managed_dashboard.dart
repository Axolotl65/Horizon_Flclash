import 'package:fl_clash/common/common.dart';
import 'package:fl_clash/enum/enum.dart';
import 'package:fl_clash/models/models.dart';
import 'package:fl_clash/providers/providers.dart';
import 'package:fl_clash/ui/icons/icons.dart';
import 'package:fl_clash/ui/ui.dart';
import 'package:fl_clash/views/dashboard/widgets/profile_detail.dart';
import 'package:fl_clash/widgets/widgets.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'cf_selection.dart';
import 'connect_entry.dart';
import 'managed_surface.dart';
import 'profile_integrity.dart';
import 'routing_strings.dart';
import 'routing_tree_models.dart';
import 'state.dart';
import 'subscription_sync.dart';

class RouteShortcut extends Notifier<(int, String?)> {
  @override
  (int, String?) build() {
    ref.watch(myPlanSessionProvider);
    return (0, null);
  }

  void open(String? scene) {
    state = (state.$1 + 1, scene);
    ref.read(currentPageLabelProvider.notifier).toPage(PageLabel.myPlan);
  }
}

final routeShortcutProvider = NotifierProvider<RouteShortcut, (int, String?)>(
  RouteShortcut.new,
);

String routePartLabel(
  MyPlanRoutingTree tree,
  RouteFields part, {
  bool zh = true,
}) {
  final id = part['id'];
  return switch (part['kind']) {
    'auto' => zh ? '自动' : 'Auto',
    'direct' => zh ? '入口直出' : 'Direct from entry',
    'warp' => 'WARP',
    'managed' =>
      tree.nodeOptions.where((node) => node.nodeId == id).firstOrNull?.name ??
          (zh ? '不可用' : 'Unavailable'),
    'external' =>
      tree.externalNodes.where((node) => node.id == id).firstOrNull?.name ??
          (zh ? '不可用' : 'Unavailable'),
    _ => zh ? '待确认' : 'Unconfirmed',
  };
}

String routeSummary(MyPlanRoutingTree tree, String scene, {required bool zh}) {
  final choice = tree.preferences?.resolved[scene];
  if (choice == null) return zh ? '待确认' : 'Unconfirmed';
  final intent = tree.preferences?.overrides[scene];
  if (scene != 'Default' &&
      choice['action'] == 'custom' &&
      intent?['exit'] == null &&
      intent?['entry'] == null) {
    if (choice['source'] == 'default') return zh ? '跟随默认' : 'Default';
    if (choice['source'] == 'recommendation' && intent?['source'] == null) {
      return zh ? '跟随推荐' : 'Recommended';
    }
  }
  return switch (choice['action']) {
    'direct' => zh ? '直连' : 'Direct',
    'reject' => zh ? '拦截' : 'Block',
    _ => routePartLabel(
      tree,
      routeFields(choice[scene == 'Default' ? 'entry' : 'exit']),
      zh: zh,
    ),
  };
}

class ManagedDashboard extends ConsumerWidget {
  const ManagedDashboard({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final profile = ref.watch(currentProfileProvider);
    if (profile == null) return const SizedBox.shrink();
    final owner = ref.watch(horizonOwnershipProvider(profile));
    final session = owner == HorizonOwnership.current
        ? ref.watch(myPlanSessionProvider)
        : null;
    final tree = session == null
        ? null
        : ref.watch(myPlanRoutingTreeProvider(session)).value;
    final strings = myPlanRoutingStrings(context);
    final zh = strings.isZh;
    final l = context.appLocalizations;
    final running = ref.watch(isStartProvider);
    final suspended = running && ref.watch(suspendProvider);
    final mode = ref.watch(effectiveOutboundModeProvider);
    final rule = mode == Mode.rule;
    final usage = session == null
        ? null
        : ref.watch(myPlanDashboardProvider(session)).value?.usage;
    final quota = usage?.periodQuotaBillableBytes;
    final used = usage?.periodUsedBillableBytes;
    final integrity = session == null
        ? null
        : ref.watch(
            myPlanProfileIntegrityProvider((
              profile: profile,
              remoteUpdatedAt: tree?.updatedAt,
              isZh: zh,
            )),
          );
    final report = integrity?.value;
    final outcome = ref.watch(myPlanSubscriptionSyncProvider);
    final applied = ref.watch(myPlanAppliedSubscriptionProvider);
    final baseline = report?.baseline;
    final label = switch (session) {
      null => zh ? '需登录所属账号' : 'Sign in with the linked account',
      _ when integrity?.hasError == true => zh ? '校验失败' : 'Verification failed',
      _ when report?.isModified == true => zh ? '保留本机修改' : 'Local changes kept',
      _ when report?.isOutdated == true => zh ? '待同步' : 'Sync pending',
      _ when report == null || ref.watch(loadingProvider(LoadingTag.proxies)) =>
        zh ? '正在核对' : 'Checking',
      _
          when baseline == null ||
              baseline.accountKey != myPlanAccountKey(session) ||
              baseline.url != profile.url ||
              baseline.downloadedVersion.isEmpty ||
              baseline.yamlSha256 != report.currentYamlSha256 =>
        zh ? '版本待确认' : 'Version unconfirmed',
      _
          when outcome?.success == false &&
              outcome?.input.accountKey == baseline.accountKey &&
              outcome?.input.profileId == profile.id &&
              outcome?.input.downloadedVersion == baseline.downloadedVersion =>
        zh ? '应用失败' : 'Apply failed',
      _ when applied?.version != baseline.downloadedVersion =>
        zh ? '待应用' : 'Apply pending',
      _ => zh ? '已应用' : 'Applied',
    };
    final devicePlan =
        session?.grant != null &&
            baseline?.accountKey == myPlanAccountKey(session!) &&
            baseline?.url == profile.url &&
            baseline?.yamlSha256 == report?.currentYamlSha256
        ? baseline?.devicePlan
        : null;
    final caption = AppTextStyle.footnote.of(context).toLighter.toTabular;
    final data = AppTextStyle.title3.of(context, emphasized: true).toTabular;
    const arrow = GlyphIcon(AppGlyphs.chevronForward);
    final shortcuts = ref.read(routeShortcutProvider.notifier);
    final activity = session == null ? null : ref.watch(cfActivityProvider);
    final meta = session == null
        ? null
        : ref
              .watch(
                myPlanCfHeaderMetaProvider((
                  profileId: profile.id,
                  url: profile.url,
                )),
              )
              .value;
    final summary = Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const SizedBox(height: 10),
        GlyphIcon(
          running && !suspended ? AppGlyphs.vpn : AppGlyphs.wifiOff,
          size: 40,
          color: context.colorScheme.primary,
        ),
        const SizedBox(height: 10),
        Text(
          suspended
              ? l.suspended
              : running
              ? l.running
              : l.notRunning,
          style: AppTextStyle.title2.of(context, emphasized: true),
          textAlign: TextAlign.center,
        ),
        const SizedBox(height: 16),
        if (running)
          TonalButton(
            size: TonalButtonSize.bar,
            label: l.stop,
            onPressed: () =>
                ref.read(commonActionProvider.notifier).toggleRunning(),
          )
        else
          FilledButton(
            onPressed: () =>
                ref.read(commonActionProvider.notifier).toggleRunning(),
            child: Text(l.start),
          ),
        const SizedBox(height: 20),
        Consumer(
          builder: (_, ref, _) {
            final traffic = running && !suspended
                ? ref.watch(trafficsProvider).list.lastOrNull
                : null;
            return Row(
              children: [
                for (final (name, bytes) in [
                  (l.download, traffic?.down),
                  (l.upload, traffic?.up),
                ])
                  Expanded(
                    child: Column(
                      children: [
                        Text(name, style: caption),
                        const SizedBox(height: 4),
                        FittedBox(
                          fit: BoxFit.scaleDown,
                          child: Text(
                            bytes == null ? '—' : '${bytes.traffic.show}/s',
                            style: data,
                          ),
                        ),
                      ],
                    ),
                  ),
              ],
            );
          },
        ),
        generateSection(
          items: [
            ListItem(
              title: Text(
                profile.realLabel,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
              subtitle: Text(
                devicePlan == null
                    ? label
                    : '$label · ${devicePlanLabel(devicePlan, zh)}',
                style: caption,
              ),
              trailing: arrow,
              onTap: () => showProfilesSheet(context),
            ),
            if (session == null)
              ListItem(
                title: Text(zh ? '重新连接订阅服务' : 'Reconnect subscription service'),
                trailing: arrow,
                onTap: () => openSubscriptionService(context, ref),
              )
            else
              ListItem(
                title: Text(zh ? '我的订阅' : 'My subscription'),
                subtitle: used == null
                    ? null
                    : Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          if (quota != null && quota > 0) ...[
                            const SizedBox(height: 8),
                            Text(
                              '${zh ? "剩余" : "Remaining"} ${(quota - used).clamp(0, quota).traffic.show}',
                              style: data,
                            ),
                            const SizedBox(height: 10),
                            LinearProgressIndicator(
                              value: (used / quota).clamp(0.0, 1.0),
                            ),
                            const SizedBox(height: 6),
                            Text(
                              '${l.usedTraffic} ${used.traffic.show} / ${quota.traffic.show}',
                              style: caption,
                            ),
                          ] else
                            Text(
                              '${l.usedTraffic} ${used.traffic.show}',
                              style: caption,
                            ),
                        ],
                      ),
                trailing: arrow,
                onTap: () => ref
                    .read(currentPageLabelProvider.notifier)
                    .toPage(PageLabel.myPlan),
              ),
          ],
        ),
      ],
    );
    final routes = generateSection(
      title: strings.routingTreeTitle,
      items: [
        if (!rule)
          ListItem(
            title: Text(
              mode == Mode.global
                  ? (zh
                        ? '全局（保留订阅保护规则）'
                        : 'Global with subscription safeguards')
                  : l.direct,
            ),
            subtitle: Text(zh ? '恢复分流' : 'Restore routing'),
            trailing: arrow,
            onTap: () =>
                ref.read(setupActionProvider.notifier).changeMode(Mode.rule),
          )
        else
          for (final id in ['Default', 'YouTube', 'Media', 'CDN', 'AdBlock'])
            if (id == 'Default' || (tree?.preferences?.editable(id) ?? false))
              ListItem(
                key: Key('dashboard_scene_$id'),
                title: Text(
                  id == 'Default'
                      ? (zh ? '默认线路' : 'Default route')
                      : formatMyPlanSceneLabel(id, isZh: zh),
                ),
                subtitle: tree == null
                    ? null
                    : Text(routeSummary(tree, id, zh: zh), style: caption),
                trailing: session?.grant == null ? arrow : null,
                onTap: session?.grant == null ? () => shortcuts.open(id) : null,
              ),
        if (session?.grant == null)
          ListItem(
            title: Text(zh ? '查看全部' : 'All routes'),
            trailing: arrow,
            onTap: () => shortcuts.open(null),
          ),
      ],
    );
    final recent = generateSection(
      items: [
        ListItem(
          leading: const GlyphIcon(AppGlyphs.speed),
          title: Text(zh ? '最近优选' : 'Latest selection'),
          subtitle: Text(
            activity == null
                ? (zh ? '暂无记录' : 'No history')
                : '${activity.at.toLocal().toString().substring(5, 16)}  ${activity.message}',
            style: caption,
          ),
          trailing: meta != null && meta.mode != 'off' ? arrow : null,
          onTap: meta == null || meta.mode == 'off'
              ? null
              : () => openCfOptimizer(
                  context,
                  profile: profile,
                  advanced: ref.read(horizonAdvancedProvider),
                  customCidrs: meta.customCidrs,
                  quick: true,
                ),
        ),
      ],
    );
    return Scaffold(
      title: l.dashboard,
      body: LayoutBuilder(
        builder: (context, constraints) {
          final wide =
              session != null &&
              constraints.maxWidth >=
                  760 * MediaQuery.textScalerOf(context).scale(1);
          return ListView(
            padding: EdgeInsets.fromLTRB(
              16,
              context.contentTopPadding,
              16,
              24 + context.bottomInset,
            ),
            children: [
              Center(
                child: ConstrainedBox(
                  constraints: BoxConstraints(maxWidth: wide ? 1024 : 500),
                  child: wide
                      ? Row(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Expanded(child: summary),
                            const SizedBox(width: 32),
                            Expanded(child: Column(children: [routes, recent])),
                          ],
                        )
                      : Column(
                          children: [
                            summary,
                            if (session != null) ...[recent, routes],
                          ],
                        ),
                ),
              ),
            ],
          );
        },
      ),
    );
  }
}
