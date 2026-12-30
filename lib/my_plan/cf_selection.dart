import 'dart:async';
import 'dart:io';

import 'package:fl_clash/my_plan/managed_surface.dart';
import 'package:fl_clash/common/common.dart';
import 'package:fl_clash/enum/enum.dart';
import 'package:fl_clash/models/models.dart';
import 'package:fl_clash/providers/providers.dart';
import 'package:fl_clash/ui/ui.dart';
import 'package:fl_clash/widgets/widgets.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'cf_auto_probe.dart';
import 'cf_screen.dart';
import 'cf_snapshot.dart';
import 'cf_trial_budget.dart';
import 'cf_transport_status.dart';
import 'cf_optimizer.dart';
import 'cf_optimizer_sheet.dart';
import 'cf_settings_page.dart';
import 'port_state.dart';
import 'ports.dart';
import 'state.dart';
import 'subscription_sync.dart';

// A desktop route resync increments hostEpoch even when the physical network
// did not change. updateLocalIp also publishes null while reading interfaces.
class _CfNetworkEpoch extends Notifier<int> {
  String? address;
  bool offline = false;
  String? _wifiAtLoss;
  bool _waitingForWifi = false;
  Completer<void>? _pending;
  Timer? _deadline, _settle;
  Future<void>? get pending => _pending?.future;

  void _finish({required bool changed}) {
    _deadline?.cancel();
    _settle?.cancel();
    _settle = null;
    _wifiAtLoss = null;
    _waitingForWifi = false;
    _pending?.complete();
    _pending = null;
    if (changed && ref.mounted) state++;
  }

  // Keep automatic selection and an in-progress apply on strict invalidation.
  void _checkRecovery() {
    if (_pending == null) {
      _pending = Completer<void>();
      _deadline = Timer(
        const Duration(seconds: 2),
        () => _finish(changed: true),
      );
    }
    _settle?.cancel();
    _settle = null;
    if (offline || _waitingForWifi || ref.read(localIpProvider) != address) {
      return;
    }
    _settle = Timer(const Duration(milliseconds: 350), () async {
      final timer = _settle;
      // The app's address can still be cached when NWPathMonitor recovers.
      try {
        final actual = await getLocalIpAddress();
        if (timer == _settle) _finish(changed: actual != address);
      } on SocketException {
        if (timer == _settle) _finish(changed: true);
      }
    });
  }

  bool get _canPause {
    final session = ref.read(cfSelectionSessionProvider);
    return session.manual && !session.applying && address?.isNotEmpty == true;
  }

  @override
  int build() {
    if (!Platform.isMacOS) {
      ref.listen(
        routeTrackerProvider.select((r) => r.hostEpoch),
        (_, _) => state++,
      );
      return 0;
    }
    cfPathChannel.setMethodCallHandler((call) async {
      if (call.method != 'changed' || !ref.mounted) return;
      offline = call.arguments == 'offline';
      if (offline && _canPause) {
        _wifiAtLoss = ref.read(currentSSIDProvider);
      } else if (call.arguments == 'restoredWifi' &&
          _pending != null &&
          _wifiAtLoss?.isNotEmpty == true) {
        // The same adapter and DHCP address can belong to another Wi-Fi.
        // A cached SSID is insufficient until the app publishes it again.
        _waitingForWifi = true;
      } else if (call.arguments == 'restored' && _pending != null) {
        _wifiAtLoss = null;
        _waitingForWifi = false;
      } else {
        _finish(changed: true);
        return;
      }
      _checkRecovery();
    });
    ref.onDispose(() {
      _finish(changed: false);
      cfPathChannel.setMethodCallHandler(null);
    });
    address = ref.read(localIpProvider);
    ref.listen(localIpProvider, (_, next) {
      if (next == null || next.isEmpty) {
        if (_pending != null || (next == '' && _canPause)) _checkRecovery();
        return;
      }
      final old = address;
      address = next;
      if (old != null && old.isNotEmpty && old != next) {
        _finish(changed: true);
      } else if (_pending != null) {
        _checkRecovery();
      }
    });
    // Only use an SSID already supplied by the app. Never request access.
    var ssid = ref.read(currentSSIDProvider);
    ref.listen(currentSSIDProvider, (_, next) {
      if (next != null && next.isNotEmpty) {
        final old = ssid;
        ssid = next;
        if (old != null && old.isNotEmpty && old != next) {
          _finish(changed: true);
          return;
        }
      }
      if (!offline && _wifiAtLoss != null) {
        _waitingForWifi = next != _wifiAtLoss;
        _checkRecovery();
      }
    });
    return 0;
  }
}

final cfNetworkEpochProvider = NotifierProvider<_CfNetworkEpoch, int>(
  _CfNetworkEpoch.new,
);

final cfAccountProvider = Provider((ref) {
  final session = ref.watch(myPlanSessionProvider);
  return session == null ? null : myPlanAccountKey(session);
});

final _cfEdgeScopeProvider = Provider((ref) {
  ref.watch(cfNetworkEpochProvider);
  ref.watch(cfAccountProvider);
  ref.watch(currentProfileProvider.select((p) => (p?.id, p?.url)));
  CfCandidateHistory? lastApplied;
  return () {
    final history = CfCandidateHistory();
    if (lastApplied case final previous?) history.inheritEdges(previous);
    lastApplied = history;
    return history;
  };
});

final cfCandidateHistoryProvider = Provider((ref) {
  final next = ref.watch(_cfEdgeScopeProvider);
  final applied = ref.watch(myPlanAppliedSubscriptionProvider);
  return applied == null ? CfCandidateHistory() : next();
});

typedef CfSelectionRoute = ({Mode mode, String? name, int epoch});

final cfSelectionRouteProvider = Provider<CfSelectionRoute>((ref) {
  final mode = ref.watch(effectiveOutboundModeProvider);
  final group = switch (mode) {
    Mode.direct => null,
    Mode.global when !ref.watch(myPlanManagedActiveProvider) =>
      GroupName.GLOBAL.name,
    Mode.rule => ref.watch(ruleCatchAllGroupProvider),
    Mode.global => 'PROXY',
  };
  return (
    mode: mode,
    name: group == null
        ? null
        : ref.watch(realSelectedProxyStateProvider(group)).proxyName,
    epoch: ref.watch(cfNetworkEpochProvider),
  );
});

typedef CfActivity = ({DateTime at, String message});

class CfActivityLog extends Notifier<CfActivity?> {
  @override
  CfActivity? build() {
    ref.watch(cfCandidateHistoryProvider);
    return null;
  }

  void record(String message, {DateTime? at}) {
    state = (at: at ?? DateTime.now(), message: message);
  }
}

final cfActivityProvider = NotifierProvider<CfActivityLog, CfActivity?>(
  CfActivityLog.new,
);

class CfSelectionSession {
  Completer<void>? _manual, _applying;
  bool get manual => _manual != null;
  bool get applying => _applying != null;
  Future<void>? get pending => (_manual ?? _applying)?.future;

  set manual(bool active) {
    if (!active) _manual?.complete();
    _manual = active ? Completer<void>() : null;
  }

  set applying(bool active) {
    if (!active) _applying?.complete();
    _applying = active ? Completer<void>() : null;
  }

  // Keep the DNS answers checked just before save available to the expiry watcher.
  ({int id, CfSnapshot snapshot})? applyingSnapshot;
  final independent = <(int, String, int)>{};
}

final cfSelectionSessionProvider = Provider((_) => CfSelectionSession());

// A page can outlive a network. Only a fresh full scan may start a new round.
CfManualRound cfManualRound(
  ProviderContainer container,
  String? Function() issue,
) {
  final epoch = container.read(cfNetworkEpochProvider);
  final history = container.read(cfCandidateHistoryProvider);
  return (
    epoch: epoch,
    history: history,
    pending: () => container.read(cfNetworkEpochProvider.notifier).pending,
    issue: () {
      if (issue() case final message?) return message;
      if (container.read(cfNetworkEpochProvider) != epoch) return '网络已变化，请重新测速';
      final network = container.read(cfNetworkEpochProvider.notifier);
      if (network.offline || network.pending != null) return '网络尚未恢复，请联网后重测';
      if (container.read(cfCandidateHistoryProvider) != history) {
        return '账号或订阅已切换，请重新打开优选';
      }
      return null;
    },
  );
}

Future<void> openCfOptimizer(
  BuildContext context, {
  required Profile profile,
  required bool advanced,
  required List<String> customCidrs,
  bool quick = false,
}) async {
  final container = ProviderScope.containerOf(context, listen: false);
  final work = container.read(cfSelectionSessionProvider);
  if (work.manual || work.applying) {
    dialogs.showBanner('正在处理地址选择，请稍后再试');
    return;
  }
  final network = container.read(cfNetworkEpochProvider.notifier);
  work.manual = true;
  try {
    await _showCfOptimizer(
      context,
      profile: profile,
      advanced: advanced,
      customCidrs: customCidrs,
      quick: quick,
    );
  } finally {
    // Closing the sheet must not release automatic work into an uncertain path.
    if (network.pending case final wait?) await wait;
    work.manual = false;
  }
}

Future<void> _showCfOptimizer(
  BuildContext context, {
  required Profile profile,
  required bool advanced,
  required List<String> customCidrs,
  required bool quick,
}) async {
  final container = ProviderScope.containerOf(context, listen: false);
  final read = container.read;
  final id = profile.id;
  final device = deviceProfileId(id, profile.url);
  final account = read(cfAccountProvider);
  final route = read(cfSelectionRouteProvider);
  final applied = read(myPlanAppliedSubscriptionProvider);
  String? issue() {
    if (read(safeModeProvider)) return '请先退出安全模式';
    if (read(cfAccountProvider) != account) return '账号已切换，请重新打开优选';
    if (advanced && device != null && !read(horizonAdvancedProvider)) {
      return '模式已切换，请重新打开优选';
    }
    final latest = read(profilesProvider).getProfile(id);
    if (read(currentProfileIdProvider) != id || latest?.url != profile.url) {
      return '订阅已切换，请重新打开优选';
    }
    final now = read(cfSelectionRouteProvider);
    if (now.mode != route.mode || now.name != route.name) {
      return '代理模式或线路已切换，请重新打开优选';
    }
    final receipt = read(myPlanAppliedSubscriptionProvider);
    if (device != null &&
        (receipt == null || receipt.profileId != id || receipt != applied)) {
      return '请先应用当前设备的订阅';
    }
    if (applied != null &&
        receipt != applied &&
        (receipt != null || latest?.lastUpdateDate != profile.lastUpdateDate)) {
      return '订阅版本已变化，请重新打开优选';
    }
    if ((MyPlanCfHeaderCache.instance.getMemoryByProfileId(id)?.mode ??
            'off') ==
        'off') {
      return '当前订阅未启用优选，请重新同步';
    }
    return null;
  }

  String? probeIssue() {
    if (issue() case final message?) return message;
    if (!read(appVisibleProvider)) return '应用已进入后台，请回到前台后重测';
    if (read(localIpProvider) == '') return '网络已断开，请联网后重测';
    if (!read(isStartProvider) || read(suspendProvider)) {
      return '代理未运行，请启动后重测';
    }
    return null;
  }

  if (issue() case final message?) {
    dialogs.showBanner(message);
    return;
  }
  final core = read(coreHandlerProvider);
  final List<CfPlan> plans;
  final screens = <CfScreen>[];
  final CfSnapshot snapshot;
  try {
    final raw = await core.readConfig(id);
    snapshot = CfSnapshot.fromConfig(raw);
    final proxies = raw['proxies'];
    final byName = proxies is List ? cfPlans(proxies) : <String, CfPlan>{};
    plans = byName.values.toList();
    if (proxies is List) {
      for (final proxy in proxies.whereType<Map>()) {
        if (byName[proxy['name']] case final plan?) {
          screens.addAll(CfScreen.directions(plan, proxy, null));
        }
      }
    }
  } catch (_) {
    dialogs.showBanner('读取订阅失败，请重新同步');
    return;
  }
  if (!context.mounted) return;
  if (issue() case final message?) {
    dialogs.showBanner(message);
    return;
  }
  if (plans.isEmpty) {
    dialogs.showBanner('订阅没有可优选的方向，请同步后重试');
    return;
  }
  final work = read(cfSelectionSessionProvider);
  Future<void> applyPlanSelection(
    CfPlan targetPlan,
    CfPreference? prev,
    CfMode mode,
    String? ip,
    String? downloadIp, {
    String? Function()? roundIssue,
  }) async {
    final key = (id, targetPlan.plan, targetPlan.revision);
    final next = cfChoice(id, targetPlan, mode, ip, downloadIp: downloadIp);
    final check = roundIssue ?? issue;
    final result = await applyCfSelection(
      container,
      plan: targetPlan,
      previous: prev,
      next: next,
      current: () => check() == null,
      staleReason: () =>
          check() ??
          (read(myPlanPortSettingsProvider).choiceFor(id, targetPlan) != prev
              ? '地址偏好已变化，请重新打开优选'
              : null),
    );
    if (result != CfApplyResult.stale && result != CfApplyResult.rejected) {
      if (mode == CfMode.auto && downloadIp != null) {
        work.independent.add(key);
      } else {
        work.independent.remove(key);
      }
    }
  }

  Future<void> openPlanSheet(CfPlan targetPlan) async {
    var previous = read(myPlanPortSettingsProvider).choiceFor(id, targetPlan);
    var round = cfManualRound(container, probeIssue);
    CfCandidateHistory beginProbe() {
      final next = cfManualRound(container, probeIssue);
      if (next.epoch != round.epoch &&
          previous?.mode == CfMode.auto &&
          read(myPlanPortSettingsProvider).choiceFor(id, targetPlan) == null) {
        previous = null;
      }
      round = next;
      return round.history;
    }

    String? selectionIssue() =>
        round.issue() ??
        (read(myPlanPortSettingsProvider).choiceFor(id, targetPlan) != previous
            ? '地址偏好已变化，请重新打开优选'
            : null);
    if (selectionIssue() case final message?) {
      dialogs.showBanner(message);
      return;
    }
    final key = (id, targetPlan.plan, targetPlan.revision);
    final selection = await showSheet<MyPlanCfSelectionResult>(
      context: context,
      builder: (_) => MyPlanCfOptimizerSheet(
        plan: targetPlan,
        defaultRoute: route.name,
        previous: previous,
        advanced: advanced,
        independentAuto: work.independent.contains(key),
        beginProbe: beginProbe,
        pending: () => round.pending(),
        currentPreference: () => previous,
        customCidrs: customCidrs,
        issue: selectionIssue,
      ),
    );
    if (selection == null) return;
    await applyPlanSelection(
      targetPlan,
      previous,
      selection.mode,
      selection.ip,
      selection.downloadIp,
      roundIssue: round.issue,
    );
  }

  if (quick) {
    final target = plans.length == 1
        ? plans.single
        : plans.where((p) => p.name == route.name).firstOrNull;
    if (target != null) return openPlanSheet(target);
  }

  final ipv6MasterEnabled = read(
    patchClashConfigProvider.select((config) => config.ipv6),
  );

  bool saveSettings(CfOptimizerSettings next) {
    if (issue() case final reason?) {
      dialogs.showBanner(reason);
      return false;
    }
    read(myPlanPortSettingsProvider.notifier).update(
      (state) => state.withOptimizer(
        device,
        next.copyWith(transport: state.optimizerFor(device).transport),
      ),
    );
    return true;
  }

  final activePlan = plans.where((p) => p.name == route.name).firstOrNull;
  final automatic = screens.where((s) => s.automaticTransport);
  final checkPlan =
      automatic.where((s) => s.plan.name == route.name).firstOrNull?.plan ??
      automatic.firstOrNull?.plan;
  Future<CfApplyResult> changeTransport(
    CfTransport previous,
    CfTransport next,
  ) async {
    if (issue() != null || checkPlan == null) return CfApplyResult.stale;
    final setup = read(setupActionProvider.notifier);
    final selection = read(myPlanSubscriptionSyncProvider.notifier).selection;
    bool current(CfTransport value) =>
        !read(safeModeProvider) &&
        read(cfAccountProvider) == account &&
        read(currentProfileIdProvider) == id &&
        read(currentProfileProvider)?.url == profile.url &&
        read(myPlanSubscriptionSyncProvider.notifier).selection == selection &&
        read(myPlanSubscriptionSyncProvider)?.input.downloadedVersion ==
            applied?.version &&
        read(horizonAdvancedProvider) &&
        read(myPlanPortSettingsProvider).optimizerFor(device).transport ==
            value;
    return commitCfTransport(
      previous: previous,
      next: next,
      current: current,
      save: (transport) => read(myPlanPortSettingsProvider.notifier).update(
        (state) => state.withOptimizer(
          device,
          state.optimizerFor(device).copyWith(transport: transport),
        ),
      ),
      apply: (transport) async {
        try {
          if (!await setup.applyProfile(silence: true)) return false;
          if (!current(transport) || !await setup.inputsApplied()) return null;
          final running = await core.getProxyDefinition(checkPlan.name);
          return matchesCfTransport(running, checkPlan, transport);
        } catch (_) {
          // The core may have accepted the update before losing its reply.
          return null;
        }
      },
    );
  }

  await showSheet<void>(
    context: context,
    builder: (_) => MyPlanCfSettingsPage(
      advanced: advanced,
      profileId: id,
      plans: plans,
      screens: screens,
      snapshot: snapshot,
      defaultRoute: route.name,
      initialSettings: read(myPlanPortSettingsProvider).optimizerFor(device),
      ipv6MasterEnabled: ipv6MasterEnabled,
      choiceFor: (targetPlan) =>
          read(myPlanPortSettingsProvider).choiceFor(id, targetPlan),
      beginRound: () => cfManualRound(container, probeIssue),
      customCidrs: customCidrs,
      issue: probeIssue,
      onSettingsChanged: saveSettings,
      transportStatus: advanced && device != null && activePlan != null
          ? CfTransportStatus(
              plan: activePlan,
              read: () async {
                if (issue() != null) return {};
                final result = await core.getCfTransportStatus(activePlan.name);
                return issue() == null ? result : {};
              },
            )
          : null,
      onChangeTransport: advanced && device != null && checkPlan != null
          ? changeTransport
          : null,
      onApplyOptimizerSettings: (nextSettings, {bannerText}) async {
        if (!saveSettings(nextSettings)) return;
        final setup = read(setupActionProvider.notifier);
        if (bannerText != null && bannerText.isNotEmpty) {
          dialogs.showBanner(bannerText);
        }
        try {
          if (!await setup.applyProfile(silence: true)) {
            dialogs.showBanner('配置未应用，请检查当前连接');
          }
        } catch (_) {
          dialogs.showBanner('配置应用失败，请重试');
        }
      },
      onApplyPlanSelection: (targetPlan, mode, ip, downloadIp) =>
          applyPlanSelection(
            targetPlan,
            read(myPlanPortSettingsProvider).choiceFor(id, targetPlan),
            mode,
            ip,
            downloadIp,
          ),
      onOpenPlanSheet: openPlanSheet,
    ),
  );
}

Future<int?> cfProxyDelay(
  ProviderContainer container,
  CfPlan plan, {
  bool verifyHttps = false,
}) async {
  final read = container.read;
  final delay = await read(coreHandlerProvider).testDelay(
    TestDelayParams(
      proxyName: plan.name,
      testUrl: read(realTestUrlProvider(null)),
      timeout: read(appSettingProvider).delayTestTimeout,
    ),
    verifyHttps: verifyHttps,
  );
  return delay.value;
}

// Only the exact probe URL enables the core's bounded confirmation download.
const cfTrialDownloadUrl = 'https://speed.cloudflare.com/__down?bytes=4096';

// Three screening waves and a final comparison share the core's 30 s limit.
int cfTrialTimeout(int delayTimeout) => (4 * delayTimeout).clamp(2000, 30000);

Future<CfApplyResult> applyCfSelection(
  ProviderContainer container, {
  required CfPlan plan,
  required CfPreference? previous,
  required CfPreference next,
  required bool Function() current,
  String? Function()? staleReason,
  bool? precheckedHealthy,
}) async {
  final read = container.read;
  final core = read(coreHandlerProvider);
  final id = next.profileId;
  final setup = read(setupActionProvider.notifier);
  final work = read(cfSelectionSessionProvider);
  work.applying = true;
  try {
    Future<bool> running(CfPreference choice) async {
      if (!await setup.inputsApplied()) return false;
      final definition = await core.getProxyDefinition(plan.name);
      return matchesCfChoice(definition, plan, choice);
    }

    String? confirmationError;

    final result = await commitCfChoice(
      confirmPlan: () async {
        if (Platform.isMacOS &&
            read(localIpProvider) == null &&
            read(cfNetworkEpochProvider.notifier).address != null) {
          final ready = Completer<void>();
          final listener = container.listen(localIpProvider, (_, next) {
            if (next != null && !ready.isCompleted) ready.complete();
          });
          try {
            await ready.future.timeout(const Duration(seconds: 2));
          } on TimeoutException {
            confirmationError = '无法确认当前网络，请稍后重测';
            return false;
          } finally {
            listener.close();
          }
        }
        try {
          final raw = await core.readConfig(id);
          final proxies = raw['proxies'];
          if (proxies is List) {
            final parsed = cfPlans(proxies);
            if (parsed[plan.name] == plan) {
              if (next.mode == CfMode.auto) {
                final snapshot = CfSnapshot.fromConfig(raw);
                if (!snapshot.allows(next.upload, next.download)) {
                  confirmationError = '候选地址已过期，请重新检测';
                  return false;
                }
                if (snapshot.hasDomains) {
                  work.applyingSnapshot = (id: id, snapshot: snapshot);
                }
              }
              return true;
            }
          }
          confirmationError = '传输方案已变化，请重新打开优选';
        } catch (_) {
          confirmationError = '无法复核传输方案，请重新同步';
        }
        return false;
      },
      checkCandidate:
          next.mode == CfMode.auto &&
              (next.upload != null || next.download != null)
          ? () async {
              try {
                if (precheckedHealthy != null) {
                  return (accepted: true, previousHealthy: precheckedHealthy);
                }
                final history = read(cfCandidateHistoryProvider);
                final result = await core.checkCfCandidate(
                  profileId: id,
                  customCidrs:
                      MyPlanCfHeaderCache.instance
                          .getMemoryByProfileId(id)
                          ?.customCidrs ??
                      const [],
                  name: plan.name,
                  plan: plan.plan,
                  revision: plan.revision,
                  upload: next.upload,
                  download: next.download,
                  url: cfTrialDownloadUrl,
                  timeout: cfTrialTimeout(
                    read(appSettingProvider).delayTestTimeout,
                  ),
                );
                if (current() &&
                    history == read(cfCandidateHistoryProvider) &&
                    result['samples'] is List) {
                  history.downloads.record(
                    plan,
                    const {},
                    result['samples'],
                    DateTime.now(),
                  );
                }
                return (
                  accepted:
                      result['accepted'] == true &&
                      result['downloadVerified'] == true &&
                      result['upload'] == next.upload &&
                      result['download'] == next.download,
                  previousHealthy: result['previousHealthy'] == true,
                );
              } catch (_) {
                return (accepted: false, previousHealthy: false);
              }
            }
          : null,
      running: running,
      previous: previous,
      next: next,
      current: (expected) =>
          current() &&
          read(myPlanPortSettingsProvider).choiceFor(id, plan) == expected,
      save: (choice) => read(
        myPlanPortSettingsProvider.notifier,
      ).update((state) => state.withCfChoice(choice)),
      apply: (choice) async {
        dialogs.showBanner(choice == next ? '正在应用，连接可能短暂中断' : '正在恢复配置');
        try {
          if (!await setup.applyProfile(silence: true)) return false;
        } catch (_) {
          // The write may have completed. Reconcile before considering a retry.
          if (!current()) return null;
        }
        return await running(choice) ? true : null;
      },
      verify: () async {
        final delay = await cfProxyDelay(container, plan, verifyHttps: true);
        return delay == null ? null : delay > 0;
      },
    );
    if (result == CfApplyResult.stale && !work.manual) return result;
    final message = switch (result) {
      CfApplyResult.stale =>
        confirmationError ?? staleReason?.call() ?? '传输方案已变化，请重新打开优选',
      CfApplyResult.rejected => '代理下载未确认改善，保留当前地址',
      CfApplyResult.unchanged => '保留当前地址',
      CfApplyResult.applied => '配置已应用，连通性待验证',
      CfApplyResult.verified => '已应用，代理连通性检查通过',
      CfApplyResult.failed => '应用失败，已保留偏好，可切回跟随域名',
      CfApplyResult.unknown => '配置状态待确认，请检查当前连接',
      CfApplyResult.restored => '优选失败，已恢复原配置',
      CfApplyResult.restoreFailed => '恢复失败，请检查当前配置',
    };
    if (result != CfApplyResult.stale && current()) {
      final origin = work.manual ? '手动' : '自动';
      final target = next.upload == null && next.download == null
          ? '域名'
          : '优选 IP';
      read(
        cfActivityProvider.notifier,
      ).record('${plan.name} · $origin$target · $message');
    }
    final offRoute = read(cfSelectionRouteProvider).name != plan.name;
    dialogs.showBanner(
      offRoute &&
              (result == CfApplyResult.verified ||
                  result == CfApplyResult.applied)
          ? '已更新 ${plan.name} 的地址，默认线路未切换'
          : message,
    );
    return result;
  } catch (_) {
    dialogs.showBanner('无法确认应用结果，请检查当前配置');
    return CfApplyResult.unknown;
  } finally {
    work.applyingSnapshot = null;
    work.applying = false;
  }
}
