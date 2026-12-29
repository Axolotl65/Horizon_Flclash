import 'dart:async';

import 'package:fl_clash/my_plan/managed_surface.dart';
import 'package:fl_clash/enum/enum.dart';
import 'package:fl_clash/models/models.dart';
import 'package:fl_clash/providers/providers.dart';
import 'package:fl_clash/ui/ui.dart';
import 'package:fl_clash/ui/icons/icons.dart';
import 'package:fl_clash/widgets/widgets.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'cf_auto_selection.dart';
import 'models.dart';
import 'port_state.dart';
import 'profile_integrity.dart';
import 'routing_strings.dart';
import 'routing_tree_models.dart';
import 'state.dart';
import 'subscription_sync.dart';

class MyPlanSubscriptionStatus extends ConsumerWidget {
  const MyPlanSubscriptionStatus({
    super.key,
    required this.session,
    required this.profile,
    required this.report,
    required this.tree,
    required this.advanced,
    this.inline = false,
  });

  final MyPlanSession session;
  final Profile? profile;
  final MyPlanProfileIntegrityReport? report;
  final MyPlanRoutingTree? tree;
  final bool advanced;
  final bool inline;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final zh = myPlanRoutingStrings(context).isZh;
    final baseline = report?.baseline;
    final version =
        baseline != null &&
            baseline.accountKey == myPlanAccountKey(session) &&
            baseline.profileId == profile?.id &&
            baseline.url == profile?.url &&
            baseline.yamlSha256 == report?.currentYamlSha256 &&
            baseline.downloadedVersion.length == 64
        ? baseline.downloadedVersion
        : '';
    final selected =
        profile != null && ref.watch(currentProfileIdProvider) == profile!.id;
    final applied = ref.watch(myPlanAppliedSubscriptionProvider);
    final active =
        selected &&
        version.isNotEmpty &&
        applied?.version == version &&
        report?.isModified == false;
    final outcome = ref.watch(myPlanSubscriptionSyncProvider);
    final failed =
        outcome?.success == false &&
        outcome!.input.profileId == profile?.id &&
        outcome.input.downloadedVersion == version;
    final running =
        active && ref.watch(isStartProvider) && !ref.watch(suspendProvider);
    final group = !active
        ? null
        : switch (ref.watch(effectiveOutboundModeProvider)) {
            Mode.rule => ref.watch(ruleCatchAllGroupProvider),
            Mode.global => 'PROXY',
            Mode.direct => null,
          };
    final route = group == null
        ? null
        : ref.watch(realSelectedProxyStateProvider(group)).proxyName;
    final label = switch (profile) {
      null => zh ? '尚未导入订阅' : 'Subscription not imported',
      _ when report?.isModified == true =>
        zh ? '已保留本机修改' : 'Local edits preserved',
      _ when version.isEmpty => zh ? '订阅版本待确认' : 'Subscription version unknown',
      _ when !selected =>
        zh ? '已下载，请在配置页启用' : 'Downloaded. Select in Profiles.',
      _ when failed => zh ? '应用失败，请重新同步' : 'Apply failed. Sync again.',
      _ when !active => zh ? '已下载，应用待确认' : 'Downloaded. Apply unconfirmed.',
      _ when !running => zh ? '已应用，代理未运行' : 'Applied. Proxy stopped.',
      _ when group == null => zh ? '已应用，直连模式' : 'Applied. Direct mode.',
      _ => zh ? '已应用' : 'Applied',
    };
    final source = switch (tree?.routingSource) {
      'baseline' => zh ? '跟随通用方案' : 'Following default plan',
      'partial' => zh ? '个人方案（部分受管）' : 'Partly managed personal plan',
      'personal' => zh ? '个人方案' : 'Personal plan',
      _ => null,
    };
    final protocol = group == 'Final' ? null : tree?.effectiveDefaultProtocol;
    final metaParts = <String>[
      if (session.grant != null &&
          version.isNotEmpty &&
          baseline?.devicePlan != null)
        devicePlanLabel(baseline!.devicePlan!, zh),
      if (session.grant == null && advanced && source != null) source,
      if (session.grant == null &&
          advanced &&
          protocol != null &&
          protocol.isNotEmpty)
        formatMyPlanProtocolLabel(protocol),
      if (advanced && version.isNotEmpty) '#${version.substring(0, 8)}',
      if (advanced &&
          version.isNotEmpty &&
          !active &&
          baseline!.appliedVersion.length == 64)
        '${zh ? '上次' : 'Prev'} #${baseline.appliedVersion.substring(0, 8)}',
    ];
    final showRoute = advanced && running && route != null && route.isNotEmpty;
    final detail = [
      if (advanced && !running && route != null && route.isNotEmpty)
        zh ? '当前线路 $route' : 'Route $route',
      if (metaParts.isNotEmpty) metaParts.join(' / '),
    ];
    final check =
        running &&
            group != null &&
            route != null &&
            route.isNotEmpty &&
            !const {'DIRECT', 'REJECT', 'REJECT-DROP'}.contains(route)
        ? _RouteCheck(
            key: ValueKey((
              applied,
              group,
              route,
              ref.watch(routeTrackerProvider.select((s) => s.hostEpoch)),
              ref.watch(myPlanPortSettingsProvider),
            )),
            group: group,
            zh: zh,
          )
        : null;
    final title = Text(showRoute && !failed ? route : label);
    if (showRoute) detail.insert(0, failed ? route : label);
    final subtitle = detail.isEmpty
        ? null
        : Text(
            detail.join(showRoute ? ' / ' : '\n'),
            style: AppTextStyle.footnote.of(context).toLighter.toTabular,
          );
    const key = ValueKey('my_plan_subscription_status');
    if (inline) {
      return ListRow(
        key: key,
        padding: EdgeInsets.zero,
        title: title,
        subtitle: subtitle,
        trailing: check,
      );
    }
    return DecorationListItem(
      key: key,
      title: title,
      subtitle: subtitle,
      trailing: check,
    );
  }
}

class _RouteCheck extends ConsumerStatefulWidget {
  const _RouteCheck({super.key, required this.group, required this.zh});
  final String group;
  final bool zh;

  @override
  ConsumerState<_RouteCheck> createState() => _RouteCheckState();
}

class _RouteCheckState extends ConsumerState<_RouteCheck> {
  bool checking = false;
  int? delay;

  Future<void> _check() async {
    final report = ref.read(cfRouteDelayReporterProvider);
    final grant = ref.read(myPlanSessionProvider)?.grant;
    final applied = ref.read(myPlanAppliedSubscriptionProvider);
    setState(() => checking = true);
    int? result;
    try {
      result =
          (await ref
                  .read(coreHandlerProvider)
                  .testDelay(
                    TestDelayParams(
                      proxyName: widget.group,
                      testUrl: ref.read(realTestUrlProvider(null)),
                      timeout: ref.read(appSettingProvider).delayTestTimeout,
                    ),
                  ))
              .value;
    } catch (_) {
      // Core errors are not round-trip measurements.
      result = null;
    }
    if (!mounted) return;
    if (result != null) report?.call(result);
    if (grant != null &&
        applied != null &&
        (result ?? 0) > 0 &&
        ref.read(myPlanSessionProvider)?.grant == grant &&
        ref.read(myPlanAppliedSubscriptionProvider) == applied &&
        ref.read(isStartProvider) &&
        !ref.read(suspendProvider) &&
        ref.read(effectiveOutboundModeProvider) != Mode.direct) {
      unawaited(grant.report('verified', applied.version));
    }
    setState(() {
      delay = result ?? -1;
      checking = false;
    });
  }

  @override
  Widget build(BuildContext context) {
    if (MediaQuery.sizeOf(context).width < 480 && delay == null && !checking) {
      return IconButton(
        tooltip: widget.zh ? '检测线路' : 'Test route',
        icon: const GlyphIcon(AppGlyphs.speed),
        onPressed: _check,
      );
    }
    return TonalButton(
      size: TonalButtonSize.compact,
      onPressed: checking ? null : _check,
      label: switch (delay) {
        _ when checking => widget.zh ? '检测中' : 'Testing',
        null => widget.zh ? '检测线路' : 'Test route',
        <= 0 => widget.zh ? '失败，重试' : 'Retry test',
        _ => widget.zh ? '可达 $delay ms' : 'OK $delay ms',
      },
    );
  }
}
