import 'dart:async';
import 'dart:convert';

import 'package:fl_clash/common/common.dart';
import 'package:fl_clash/enum/enum.dart';
import 'package:fl_clash/models/models.dart';
import 'package:fl_clash/providers/providers.dart';
import 'package:fl_clash/ui/icons/icons.dart';
import 'package:fl_clash/ui/ui.dart';
import 'package:fl_clash/widgets/widgets.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'cf_screen.dart';
import 'cf_trial_budget.dart';
import 'cf_transport_status.dart';
import 'cf_download_history.dart';
import 'cf_snapshot.dart';
import 'cf_auto_quality.dart';
import 'cf_optimizer.dart';
import 'cf_selection.dart';
import 'cf_settings.dart';
import 'port_state.dart';
import 'ports.dart' show deviceProfileId;
import 'subscription_sync.dart';

void registerCfAutoSelection(ProviderContainer container) {
  container.listen(_cfAutoProvider, (_, _) {});
}

final cfAutoSweepProvider = Provider((ref) {
  final core = ref.watch(coreHandlerProvider);
  final downloads = ref.watch(cfCandidateHistoryProvider).downloads;
  return (
    CfScreen screen,
    CfSnapshot snapshot,
    CfProfile profile,
    List<String> cidrs,
    bool dualStack,
    int count,
    CfTrialBudget budget,
    CfObservationRound round,
  ) => screen.run(
    core,
    snapshot,
    profile,
    cidrs,
    dualStack,
    count,
    downloads,
    budget: budget,
    round: round,
  );
});

final cfRouteDelayReporterProvider = Provider<void Function(int)?>((ref) {
  final applied = ref.watch(myPlanAppliedSubscriptionProvider);
  final watcher = ref.watch(_cfAutoProvider);
  final name = watcher?.route.name;
  if (watcher == null || applied == null || name == null) return null;
  return (delay) {
    if (watcher._current(applied) && watcher._plans.containsKey(name)) {
      watcher._delay(name, delay);
    }
  };
});

final _optimizerProvider = Provider((ref) {
  final profile = ref.watch(
    currentProfileProvider.select(
      (p) => p == null ? null : deviceProfileId(p.id, p.url),
    ),
  );
  return ref.watch(
    myPlanPortSettingsProvider.select((s) => s.optimizerFor(profile)),
  );
});

final _cfAutoProvider = Provider<_CfWatcher?>((ref) {
  if (!ref.watch(appVisibleProvider) ||
      ref.watch(safeModeProvider) ||
      !ref.watch(isStartProvider) ||
      ref.watch(suspendProvider) ||
      ref.watch(localIpProvider.select((ip) => ip == ''))) {
    return null;
  }
  final profile = ref.watch(
    currentProfileProvider.select(
      (p) => p == null ? null : (id: p.id, url: p.url),
    ),
  );
  if (profile == null) return null;
  ref.watch(cfAccountProvider);
  ref.watch(patchClashConfigProvider.select((c) => c.ipv6));
  ref.watch(_optimizerProvider);
  ref.watch(realTestUrlProvider(null));
  final route = ref.watch(cfSelectionRouteProvider);
  if (route.mode == Mode.direct) return null;
  final watcher = _CfWatcher(ref, profile.id, route);
  ref.listen(myPlanAppliedSubscriptionProvider, (_, applied) {
    if (applied != null && applied.profileId == profile.id) {
      watcher.prepare(applied);
    }
  }, fireImmediately: true);
  ref.onDispose(watcher.dispose);
  return watcher;
});

class XhttpStatusShortcut extends ConsumerWidget {
  const XhttpStatusShortcut({super.key, required this.profile});
  final Profile profile;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final watcher = ref.watch(_cfAutoProvider);
    final applied = ref.watch(myPlanAppliedSubscriptionProvider);
    final plan = watcher?._plans[watcher.route.name];
    if (watcher == null ||
        applied == null ||
        watcher.id != profile.id ||
        plan == null ||
        !watcher._current(applied)) {
      return const SizedBox.shrink();
    }
    final core = ref.watch(coreHandlerProvider);
    return CfTransportStatus(
      collapsible: true,
      key: ValueKey((plan, applied, watcher.route)),
      plan: plan,
      read: () async {
        final result = await core.getCfTransportStatus(plan.name);
        return watcher._current(applied) ? result : {};
      },
    );
  }
}

class CfShortcut extends ConsumerWidget {
  const CfShortcut({
    super.key,
    required this.profile,
    required this.advanced,
    required this.cidrs,
  });
  final Profile profile;
  final bool advanced;
  final List<String> cidrs;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final active = ref.watch(currentProfileIdProvider) == profile.id;
    final watcher = active ? ref.watch(_cfAutoProvider) : null;
    final plan = watcher?._plans[watcher.route.name];
    final activity = active ? ref.watch(cfActivityProvider) : null;
    final status = !active
        ? '请先切换到此订阅'
        : ref.watch(safeModeProvider)
        ? '安全模式下暂停优选'
        : !ref.watch(isStartProvider) || ref.watch(suspendProvider)
        ? '启动代理后可自动复测'
        : ref.watch(localIpProvider) == ''
        ? '网络已断开'
        : ref.watch(cfSelectionRouteProvider).mode == Mode.direct
        ? '直连模式下暂停优选'
        : ref.watch(myPlanAppliedSubscriptionProvider)?.profileId != profile.id
        ? '等待订阅应用确认'
        : ref
              .watch(_cfStatusProvider)
              .when(
                data: (message) => message,
                loading: () => '正在核对当前接入地址',
                error: (_, _) => '无法确认当前接入地址',
              );
    final shortcut = ListItem(
      key: const Key('overview_cf'),
      leading: const GlyphIcon(AppGlyphs.bolt),
      title: const Text('接入方式 · CF 优选'),
      subtitle: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(status),
          if (activity != null)
            Text(
              '${activity.at.toLocal().toString().substring(5, 16)}  ${activity.message}',
              style: AppTextStyle.footnote.of(context).toTabular,
            ),
        ],
      ),
      trailing: active ? const GlyphIcon(AppGlyphs.chevronForward) : null,
      onTap: active
          ? () => openCfOptimizer(
              context,
              profile: profile,
              advanced: advanced,
              customCidrs: cidrs,
              quick: true,
            )
          : null,
    );
    if (!advanced || plan == null) return shortcut;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (watcher!._plans.values.any((p) => p.hasCf)) shortcut,
        XhttpStatusShortcut(profile: profile),
      ],
    );
  }
}

final _cfStatusProvider = FutureProvider.autoDispose<String>((ref) async {
  final watcher = ref.watch(_cfAutoProvider);
  if (watcher == null) return '等待前台网络连接';
  final plans = watcher._plans;
  if (plans.isEmpty) return watcher.waiting;
  final plan = plans[watcher.route.name];
  if (plan == null || !plan.hasCf) {
    return watcher.route.mode == Mode.global
        ? '当前全局线路不使用 CF 优选'
        : '分流命中 CF 线路后，连接持续异常时自动复测';
  }
  final settings = ref.watch(myPlanPortSettingsProvider);
  final selected = settings.choiceFor(watcher.id, plan);
  final local = resolveCfOverrideForNode(
    settings: ref.watch(_optimizerProvider),
    nodeId: cfNodeIdOfPlan(plan.plan),
    ipv6MasterEnabled: ref.watch(
      patchClashConfigProvider.select((c) => c.ipv6),
    ),
  );
  final expected = local.override
      ? cfChoice(watcher.id, plan, CfMode.fixed, local.ip)
      : selected ?? cfChoice(watcher.id, plan, CfMode.auto, null);
  ref.watch(cfActivityProvider);
  final running = await ref
      .watch(coreHandlerProvider)
      .getProxyDefinition(plan.name);
  if (!matchesCfChoice(running, plan, expected)) {
    return '${plan.name} · 接入地址与设置不一致，待确认';
  }
  final pinned = expected.mode != CfMode.auto;
  final domain = expected.upload == null && expected.download == null;
  final target = domain
      ? '使用域名'
      : pinned
      ? '已应用固定 IP'
      : '已应用优选 IP';
  final reason = pinned
      ? '自动优选已停用'
      : watcher._snapshot.active?.isEmpty == true
      ? '没有有效候选地址'
      : '前台连接持续异常时自动复测';
  return '${plan.name} · $target · $reason';
});

class _CfWatcher {
  _CfWatcher(this.ref, this.id, this.route);

  final CfSelectionRoute route;

  final Ref ref;
  final int id;
  Timer? _settle;
  MyPlanAppliedSubscription? _applied;
  Map<String, CfPlan> _plans = {};
  final _quality = <String, CfAutoQuality>{};
  Timer? _readTimer, _healthTimer;
  Timer? _expiry;
  late CfSnapshot _snapshot;
  String waiting = '正在读取优选设置';
  bool get _cfEnabled =>
      (MyPlanCfHeaderCache.instance.getMemoryByProfileId(id)?.mode ?? 'off') !=
      'off';

  bool _reading = false;
  bool _running = false;
  bool _pendingPreparation = false;
  String? _active;
  final _pending = <String>{};
  final _delays = <String, int?>{};
  late SharedPreferences _prefs;

  void dispose() {
    _settle?.cancel();
    _readTimer?.cancel();
    _healthTimer?.cancel();
    _expiry?.cancel();
    _applied = null;
    _plans = {};
  }

  bool get _live =>
      ref.mounted &&
      _applied != null &&
      ref.read(cfSelectionRouteProvider) == route &&
      ref.read(appVisibleProvider);

  void prepare(MyPlanAppliedSubscription applied) {
    if (_applied == null) _listen();
    _plans = {};
    _track(null);
    _applied = applied;
    _expiry?.cancel();
    _settle?.cancel();
    _settle = Timer(const Duration(seconds: 1), () async {
      if (!_current(applied)) return;
      try {
        final raw = await ref.read(coreHandlerProvider).readConfig(id);
        final proxies = raw['proxies'];
        if (!_current(applied)) return;
        if (proxies is! List) throw const FormatException('Missing proxies');
        final plans = cfPlans(proxies, includeDirect: true);
        if (!_cfEnabled) plans.removeWhere((_, plan) => plan.hasCf);
        if (plans.isEmpty) {
          waiting = '订阅没有可优选的方向';
          ref.notifyListeners();
          return;
        }
        final prefs = await SharedPreferences.getInstance();
        if (!_current(applied)) return;
        _prefs = prefs;
        _snapshot = CfSnapshot.fromConfig(raw);
        _plans = plans;
        ref.notifyListeners();
        if (ref.read(cfActivityProvider) == null) {
          final plan = plans[route.name] ?? plans.values.first;
          final last = CfAutoBudget(prefs, id, plan).lastAttempt;
          if (last != null) {
            ref
                .read(cfActivityProvider.notifier)
                .record('${plan.name} · 上次自动复测，应用结果未知', at: last);
          }
        }
        _watchExpiry(applied);
        _quality.clear();
        _track(route.name);
        if (_running || _reading) {
          _pendingPreparation = true;
        } else {
          await _readQuality();
        }
      } catch (_) {
        if (_current(applied)) {
          waiting = '无法读取优选设置，请检查订阅';
          ref.notifyListeners();
          dialogs.showBanner(waiting);
        }
      }
    });
  }

  bool _current(MyPlanAppliedSubscription applied) =>
      _live &&
      _applied == applied &&
      ref.read(myPlanAppliedSubscriptionProvider) == applied;

  void _watchExpiry(MyPlanAppliedSubscription applied) {
    _expiry?.cancel();
    final ports = ref.read(myPlanPortSettingsProvider);
    final expiries = <DateTime>[];
    for (final plan in _plans.values) {
      if (!plan.hasCf) continue;
      final choice = ports.choiceFor(id, plan);
      if (choice == null || choice.mode != CfMode.auto) continue;
      if (!_snapshot.allows(choice.upload, choice.download)) {
        expiries.add(DateTime.now());
        break;
      }
      final date = _snapshot.firstExpiry(choice.upload, choice.download);
      if (date != null) expiries.add(date);
    }
    if (expiries.isEmpty) return;
    expiries.sort();
    _expiry = Timer(expiries.first.difference(DateTime.now()), () {
      if (!_current(applied) || !_cfEnabled) return;
      final settings = ref.read(myPlanPortSettingsProvider);
      final keep = settings.cfPreferences
          .where(
            (c) =>
                c.profileId != id ||
                c.mode != CfMode.auto ||
                _snapshot.allows(c.upload, c.download),
          )
          .toList();
      if (keep.length != settings.cfPreferences.length) {
        ref
            .read(myPlanPortSettingsProvider.notifier)
            .update((s) => s.copyWith(cfPreferences: keep));
        ref
            .read(setupActionProvider.notifier)
            .applyProfileDebounce(silence: true);
      } else {
        _watchExpiry(applied);
      }
    });
  }

  void _listen() {
    // A long video can stall without opening any new TCP connections.
    // Only read local counters while this foreground watcher is alive.
    _healthTimer = Timer.periodic(const Duration(seconds: 20), (_) {
      if (_active != null) unawaited(_readQuality());
    });
    ref.listen(localIpProvider, (before, after) {
      if (before == null && after != null && after.isNotEmpty) {
        unawaited(_readQuality());
      }
    });
    ref.listen(myPlanPortSettingsProvider, (before, after) {
      if (_plans.isNotEmpty && _applied != null) {
        final applying = ref.read(cfSelectionSessionProvider).applyingSnapshot;
        if (applying != null && applying.id == id) {
          _snapshot = applying.snapshot;
        }
        _watchExpiry(_applied!);
      }
      for (final plan in _plans.values) {
        if (before?.choiceFor(id, plan) != after.choiceFor(id, plan)) {
          _quality.remove(plan.name);
        }
      }
    });
    ref.listen(requestsProvider, (before, log) {
      if (before == null || before.lineage != log.lineage) return;
      for (final change
          in log.changesSince(before.revision) ?? const <ConnectionChange>[]) {
        if (change.kind != ConnectionChangeKind.opened) continue;
        final request = log[change.id];
        final name = request?.chains.firstOrNull;
        final plan = _plans[name];
        if (request == null || plan == null) continue;
        if (route.mode == Mode.global && name != route.name) continue;
        _track(name);
        _readTimer ??= Timer(const Duration(seconds: 2), () {
          _readTimer = null;
          unawaited(_readQuality());
        });
        break;
      }
    });
    // Both source maps are live views, so a previous map no longer contains
    // the old phase or value. Keep just the active proxy's samples.
    ref.listen(pendingDelayTestsProvider, (_, phases) {
      final name = _active;
      if (name == null || !_plans.containsKey(name)) return;
      final delays = ref.read(delayDataSourceProvider);
      for (final key in _pending.where((key) => !phases.containsKey(key))) {
        for (final url in delays.keys) {
          if (url == ref.read(realTestUrlProvider(null)) &&
              key == delayTestKey(url, name)) {
            _delay(name, delays[url]?[name]);
            break;
          }
        }
      }
      _pending
        ..clear()
        ..addAll(
          phases.keys.where((key) => key.endsWith(delayTestKey('', name))),
        );
    });
    ref.listen(delayDataSourceProvider, (_, delays) {
      final name = _active;
      if (name == null || !_plans.containsKey(name)) return;
      for (final entry in delays.entries) {
        if (entry.key != ref.read(realTestUrlProvider(null))) continue;
        final key = delayTestKey(entry.key, name);
        final value = entry.value[name];
        if (_delays[key] == value) continue;
        _delays[key] = value;
        if (!_pending.contains(key)) _delay(name, value);
      }
    });
  }

  void _delay(String name, int? value) {
    if (_running || value == null) return;
    if ((_quality[name] ??= CfAutoQuality()).delay(value)) {
      unawaited(_readQuality(delayAlarm: name));
    }
  }

  void _track(String? name) {
    if (_active == name) return;
    _active = name;
    _pending.clear();
    _delays.clear();
    if (name == null) return;
    for (final entry in ref.read(delayDataSourceProvider).entries) {
      _delays[delayTestKey(entry.key, name)] = entry.value[name];
    }
  }

  String _scope(MyPlanAppliedSubscription applied) {
    final settings = ref.read(myPlanPortSettingsProvider);
    return jsonEncode([
      id,
      applied.version,
      route.epoch,
      route.mode.name,
      route.name,
      for (final plan in _plans.values)
        [
          plan.name,
          plan.plan,
          plan.revision,
          if (settings.choiceFor(id, plan) case final choice?)
            [choice.mode.name, choice.upload, choice.download],
        ],
    ]);
  }

  Future<void> _readQuality({String? delayAlarm}) async {
    final applied = _applied;
    if (_reading ||
        _running ||
        applied == null ||
        !_current(applied) ||
        _plans.isEmpty) {
      return;
    }
    _pendingPreparation = false;
    _reading = true;
    try {
      final work = ref.read(cfSelectionSessionProvider);
      if (work.pending case final pending?) {
        await pending;
        if (!_current(applied)) return;
      }
      final scope = _scope(applied);
      final degraded = await ref
          .read(coreHandlerProvider)
          .cfQuality(scope, _plans.keys.toList());
      if (!_current(applied) ||
          _scope(applied) != scope ||
          degraded['DIRECT'] == true) {
        return;
      }
      final selected = _plans[route.name];
      if (selected != null &&
          degraded['qos:${selected.name}'] != true &&
          ref.read(localIpProvider) != null &&
          CfAutoBudget(_prefs, id, selected).lastAttempt == null) {
        _consider(selected, initial: true);
        if (_running) return;
      }
      for (final plan in _plans.values) {
        if (route.mode == Mode.global && plan.name != route.name) continue;
        final stalled = degraded['qos:${plan.name}'] == true;
        if (stalled || degraded[plan.name] == true || plan.name == delayAlarm) {
          _consider(
            plan,
            isDelayAlarm: plan.name == delayAlarm,
            stalled: stalled,
          );
        }
        if (_running) break;
      }
    } catch (e) {
      commonPrint.log(
        'Cannot read TCP quality: ${e.runtimeType}',
        logLevel: LogLevel.warning,
      );
    } finally {
      _reading = false;
      if (_pendingPreparation && !_running) unawaited(_readQuality());
    }
  }

  void _consider(
    CfPlan plan, {
    bool isDelayAlarm = false,
    bool stalled = false,
    bool initial = false,
  }) {
    final applied = _applied!;
    final work = ref.read(cfSelectionSessionProvider);
    if (work.manual || work.applying) return;
    final settings = ref.read(myPlanPortSettingsProvider);
    final previous = settings.choiceFor(id, plan);
    if (plan.hasCf && !_cfEnabled) return;
    final optimizerSettings = ref.read(_optimizerProvider);
    final nodeId = cfNodeIdOfPlan(plan.plan);
    final override = optimizerSettings.nodeOverrides[nodeId];
    final profile = override?.mode == CfNodeOverrideMode.profile
        ? optimizerSettings.profileById(override?.profileId) ??
              optimizerSettings.activeProfile
        : optimizerSettings.activeProfile;
    final selectAddress =
        plan.hasCf &&
        (previous == null || previous.mode == CfMode.auto) &&
        override?.mode != CfNodeOverrideMode.domain &&
        override?.mode != CfNodeOverrideMode.fixed &&
        !profile.hasPinnedIp &&
        (_snapshot.hasDomains || _snapshot.active?.isEmpty != true);
    if (!selectAddress && (!stalled || !plan.automatic.download)) return;
    final budget = CfAutoBudget(
      _prefs,
      id,
      plan,
      cooldown: optimizerSettings.autoCooldown,
    );
    final cooldownDue = budget.due(DateTime.now(), degraded: true);
    final canFallback =
        selectAddress &&
        isDelayAlarm &&
        optimizerSettings.autoFallbackEnabled &&
        previous != null &&
        previous.mode == CfMode.auto &&
        (previous.upload != null || previous.download != null);
    if (!cooldownDue && !canFallback) return;
    _running = true;
    unawaited(
      _run(
        plan,
        previous,
        applied,
        budget,
        work,
        optimizerSettings,
        profile,
        selectAddress: selectAddress,
        cooldownDue: cooldownDue,
        stalled: stalled && cooldownDue,
        initial: initial,
      ).whenComplete(() {
        _running = false;
        if (_pendingPreparation) unawaited(_readQuality());
      }),
    );
  }

  Future<void> _run(
    CfPlan plan,
    CfPreference? previous,
    MyPlanAppliedSubscription applied,
    CfAutoBudget budget,
    CfSelectionSession work,
    CfOptimizerSettings optimizerSettings,
    CfProfile profile, {
    required bool selectAddress,
    required bool cooldownDue,
    required bool stalled,
    required bool initial,
  }) async {
    bool current() =>
        _current(applied) &&
        (!plan.hasCf || _cfEnabled) &&
        !work.manual &&
        !work.applying &&
        ref.read(myPlanPortSettingsProvider).choiceFor(id, plan) == previous;
    final activity = ref.read(cfActivityProvider.notifier);
    var reason = '线路或设置变化，已停止测速';
    final started = DateTime.now();
    final action = !selectAddress
        ? '协议复核'
        : initial
        ? '首次自动优选'
        : '自动复测';
    activity.record('${plan.name} · 已开始$action', at: started);
    try {
      // Mode can be changed by a hot update without a full profile push.
      // Compare the running definition with the receipt and local choice.
      final core = ref.read(coreHandlerProvider);
      final local = plan.hasCf
          ? resolveCfOverrideForNode(
              settings: optimizerSettings,
              nodeId: cfNodeIdOfPlan(plan.plan),
              ipv6MasterEnabled: ref.read(patchClashConfigProvider).ipv6,
            )
          : null;
      final expected = local?.override == true
          ? cfChoice(id, plan, CfMode.fixed, local!.ip)
          : previous ?? cfChoice(id, plan, CfMode.auto, null);
      late Map definition;
      Future<bool> matchesRunning() async {
        final running = await core.getProxyDefinition(plan.name);
        if (running == null) return false;
        definition = running;
        return current() && matchesCfChoice(definition, plan, expected);
      }

      Future<void> fallbackToDomain(String banner) async {
        if (!optimizerSettings.autoFallbackEnabled ||
            previous == null ||
            previous.mode != CfMode.auto ||
            (previous.upload == null && previous.download == null)) {
          dialogs.showBanner(banner);
          return;
        }
        if (!await matchesRunning()) return;
        await applyCfSelection(
          ref.container,
          plan: plan,
          previous: previous,
          next: cfChoice(id, plan, CfMode.auto, null),
          current: () =>
              _live &&
              !work.manual &&
              _applied == applied &&
              (ref.read(myPlanAppliedSubscriptionProvider) ?? applied) ==
                  applied,
        );
      }

      if (!await matchesRunning()) return;
      final firstAttempt = budget.lastAttempt == null;
      var completelyDead = false;
      if (!initial) {
        if (cooldownDue) {
          await budget.start(DateTime.now());
          if (!current()) return;
        }
        if (!stalled) {
          final delay = await cfProxyDelay(
            ref.container,
            plan,
            verifyHttps: true,
          );
          if (!current()) return;
          if (delay == null || delay == 0) {
            reason = '未取得延迟，未切换';
            return;
          }
          completelyDead = delay < 0;
          if (!completelyDead) {
            final history = _quality[plan.name]?.baseline;
            if (history == null ||
                delay < history * 2 ||
                delay < history + 150) {
              reason = '未确认持续变慢，保留当前地址';
              return;
            }
            if (!cooldownDue) {
              reason = '自动复测冷却中，保留当前地址';
              return;
            }
          }
        }
        // A URL failure alone cannot establish a route failure.
        reason = '未确认线路持续异常，保留当前地址';
        final latest = await core.cfQuality(
          _scope(applied),
          _plans.keys.toList(),
        );
        if (!current() ||
            latest['DIRECT'] == true ||
            latest[stalled ? 'qos:${plan.name}' : plan.name] != true) {
          return;
        }
        if (!cooldownDue) {
          await fallbackToDomain('当前优选 IP 不可达，请稍后重试');
          return;
        }
      }
      var snapshot = _snapshot;
      if (selectAddress && snapshot.hasDomains) {
        final raw = await core.readConfig(id);
        if (!current()) return;
        final proxies = raw['proxies'];
        if (proxies is! List || cfPlans(proxies)[plan.name] != plan) return;
        snapshot = CfSnapshot.fromConfig(raw);
        if (snapshot.active?.isEmpty != false && !stalled) return;
      }
      final requests = !selectAddress || snapshot.active?.isEmpty == true
          ? const <CfScreen>[]
          : CfScreen.directions(plan, definition, previous, automatic: true);
      final network = await cfNetworkCost();
      if (!current()) return;
      if (initial) {
        // Only charge a first attempt once the running route and candidates
        // are ready. A background or pending setup can resume on the next event.
        if (budget.lastAttempt != null ||
            ref.read(localIpProvider) == null ||
            snapshot.active?.isEmpty == true ||
            requests.any((screen) => screen.protocols.isEmpty)) {
          return;
        }
        await budget.start(DateTime.now());
        if (!current()) return;
      }
      final body = CfTrialBudget(
        first: initial && firstAttempt,
        network: network,
        stalled: stalled,
      );
      Future<void> reviewTransport() async {
        if (!stalled ||
            body.remaining < 180 * 1024 ||
            !await matchesRunning()) {
          return;
        }
        final result = await core.reviewCfTransport(
          name: plan.name,
          plan: plan.plan,
          revision: plan.revision,
          bodyBudget: body.remaining,
        );
        body.charge(result['bytes'] as int, body.remaining);
        final token = result['id'];
        if (token is! int ||
            !current() ||
            await cfNetworkCost() != network ||
            !current() ||
            !await matchesRunning()) {
          return;
        }
        final decision = await core.reviewCfTransport(
          name: plan.name,
          plan: plan.plan,
          revision: plan.revision,
          confirm: token,
        );
        reason = switch (decision['action']) {
          'temporary_h2' => '连接持续变慢，新连接暂用 H2',
          'rebuild_h3' => '下一次连接重新建立 H3',
          _ => reason,
        };
      }

      if (requests.isEmpty) {
        reason = '保留当前协议';
        await reviewTransport();
        return;
      }

      final evidence = CfObservationRound(
        plan,
        DateTime.now(),
        networkEpoch: route.epoch,
        profileRevision: applied.version,
        candidateRevision: snapshot.revision,
        fixedProtocols: {
          for (final screen in requests)
            if (!screen.automaticTransport && screen.protocols.length == 1)
              screen.download: screen.protocols.single,
        },
      );
      final history = ref.read(cfCandidateHistoryProvider).downloads;
      final sweep = ref.read(cfAutoSweepProvider);
      final dualStack = ref.read(patchClashConfigProvider).ipv6;
      final cidrs =
          MyPlanCfHeaderCache.instance.getMemoryByProfileId(id)?.customCidrs ??
          const <String>[];
      List<String>? uploads, downloads;
      for (final screen in requests) {
        final ips = await sweep(
          screen,
          snapshot,
          profile,
          cidrs,
          dualStack,
          requests.length,
          body,
          evidence,
        );
        if (!current() || await cfNetworkCost() != network || !current()) {
          return;
        }
        reason = '未找到通过检测的地址，未切换';
        if (ips == null || ips.isEmpty) {
          history.save(evidence);
          if (ips == null) return;
          if (completelyDead) await fallbackToDomain('没有通过检测的地址');
          if (stalled) await reviewTransport();
          return;
        }
        if (screen.download) {
          downloads = ips;
        } else {
          uploads = ips;
          if (plan.sameAddress) downloads = ips;
        }
      }
      if (!await matchesRunning()) return;
      reason = '候选地址未通过下载对照，未切换';
      final trial = await core.checkCfCandidate(
        profileId: id,
        name: plan.name,
        plan: plan.plan,
        revision: plan.revision,
        upload: null,
        download: null,
        uploadCandidates: uploads,
        bodyBudget: body.remaining,
        largeFirstTrial: body.large,
        downloadCandidates: downloads,
        customCidrs: cidrs,
        url: cfTrialDownloadUrl,
        timeout: cfTrialTimeout(ref.read(appSettingProvider).delayTestTimeout),
      );
      if (!current() || await cfNetworkCost() != network || !current()) return;
      body.charge(trial['bytes'] as int, body.remaining);
      if (trial['samples'] case final List samples) {
        evidence.chain.addAll(samples.whereType<Map>());
      }
      history.save(evidence);
      if (trial['budgetExhausted'] == true) return;
      if (trial['accepted'] != true || trial['downloadVerified'] != true) {
        reason = trial['downloadVerified'] == true
            ? '代理下载改善不足，保留当前地址'
            : '代理下载对照不完整，保留当前地址';
        if (trial['originalHealthy'] == true &&
            trial['previousFailed'] == true) {
          await fallbackToDomain('原域名可用，当前地址异常');
        } else if (stalled) {
          await reviewTransport();
        }
        return;
      }
      final up = trial['upload'] as String?,
          down = trial['download'] as String?;
      if ((plan.upload != null && uploads?.contains(up) != true) ||
          (plan.split &&
              plan.download != null &&
              downloads?.contains(down) != true) ||
          (!plan.separateAddresses && up != down) ||
          !snapshot.allows(up, down) ||
          !await matchesRunning()) {
        return;
      }
      await applyCfSelection(
        ref.container,
        plan: plan,
        previous: previous,
        precheckedHealthy: trial['previousHealthy'] == true,
        next: cfChoice(id, plan, CfMode.auto, up, downloadIp: down),
        // A failed setup clears its receipt. A recovery is still allowed for
        // the same inputs, but never after a different version was applied.
        current: () =>
            _live &&
            !work.manual &&
            _applied == applied &&
            (ref.read(myPlanAppliedSubscriptionProvider) ?? applied) == applied,
      );
    } catch (error) {
      commonPrint.log(
        'CF auto trial failed: ${error.runtimeType}',
        logLevel: LogLevel.warning,
      );
      reason = '自动测速失败，请检查网络或手动测速';
      if (current()) dialogs.showBanner(reason);
    } finally {
      if (ref.mounted && ref.read(cfActivityProvider)?.at == started) {
        activity.record('${plan.name} · $action · $reason');
      }
    }
  }
}
