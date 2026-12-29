import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'models.dart';
import 'privacy_probe.dart';
import 'state.dart';
import 'subscription_sync.dart';

typedef _ProbeSettings = ({
  MyPlanSession session,
  MyPlanAppliedSubscription? applied,
  int hours,
  String policy,
  bool ipv6,
});

typedef PrivacyProbeState = ({
  LocalPrivacyProbeReport? report,
  bool running,
  bool manualFailed,
});

final _schedule = NotifierProvider.autoDispose
    .family<PrivacySchedule, PrivacyProbeState, _ProbeSettings>(
      PrivacySchedule.new,
    );

// The workspace keeps this alive across tab switches. Only the privacy tab
// needs to rebuild when the report or the running state changes.
NotifierProvider<PrivacySchedule, PrivacyProbeState> privacyScheduleFor(
  MyPlanSession session,
  MyPlanSmartRouting routing, {
  MyPlanAppliedSubscription? applied,
}) => _schedule((
  applied: applied,
  session: session,
  hours: routing.privacyCheckIntervalHours,
  policy: routing.stunPolicy,
  ipv6: routing.clientIpv6Enabled,
));

class PrivacySchedule extends Notifier<PrivacyProbeState> {
  PrivacySchedule(this._settings);

  final _ProbeSettings _settings;
  final _cache = MyPlanPrivacyProbeCache.instance;
  Timer? _timer;
  bool _started = false;
  String get _scope => _settings.applied != null
      ? '${myPlanAccountKey(_settings.session)}_${_settings.applied!.profileId}_${_settings.applied!.version}'
      : '${_settings.session.server.host}_${_settings.session.username}';

  @override
  PrivacyProbeState build() {
    ref.onDispose(() => _timer?.cancel());
    unawaited(_load());
    return (
      report: _cache.getMemory(_scope),
      running: false,
      manualFailed: false,
    );
  }

  Future<void> _load() async {
    final report = await _cache.load(_scope);
    if (!ref.mounted || _started) return;
    state = (report: report, running: false, manualFailed: false);
    _scheduleNext(report?.checkedAt);
  }

  void _scheduleNext(DateTime? lastCheck) {
    if (!ref.read(myPlanPrivacyProbeAutoStartProvider)) return;
    final delay = PrivacyProbeScheduler.nextDelay(
      intervalHours: _settings.hours,
      lastCheckedAt: lastCheck,
    );
    if (delay == null) return;
    _timer = Timer(delay, () => unawaited(run()));
  }

  Future<void> run({bool manual = false}) async {
    if (!ref.mounted || state.running) return;
    _started = true;
    _timer?.cancel();
    state = (report: state.report, running: true, manualFailed: false);
    final session = _settings.session;
    final repo = ref.read(myPlanRepositoryProvider);
    try {
      final result = await ref
          .read(myPlanPrivacyProbeRunnerProvider)
          .runProbe(
            stunPolicy: _settings.policy,
            clientIpv6Enabled: _settings.ipv6,
            runServerAudit: () async {
              if (!ref.mounted) return null;
              try {
                return await repo.runPrivacyAudit(session);
              } catch (_) {
                // Local checks remain useful when the cloud audit is unavailable.
                return null;
              }
            },
          );
      if (!ref.mounted) return;
      await _cache.save(_scope, result);
      if (!ref.mounted) return;
      state = (report: result, running: false, manualFailed: false);
      if (session.grant == null) {
        ref.invalidate(myPlanPrivacyAuditProvider(session));
      }
    } catch (_) {
      if (!ref.mounted) return;
      state = (report: state.report, running: false, manualFailed: manual);
    }
    // Reset the interval after either trigger, including a failed attempt.
    _scheduleNext(DateTime.now());
  }
}
