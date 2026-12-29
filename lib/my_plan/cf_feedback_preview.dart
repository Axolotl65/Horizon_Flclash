/// In-memory replay only. A participant is a local fixture, never a device
/// identifier. No URLs, path IDs, addresses or network names enter the batch.
enum CfAccessIsp { ct, cu, cm }

enum CfFeedbackProtocol { h2, h3 }

enum CfFeedbackSpeed { below5, from5To25, atLeast25 }

enum CfFeedbackRate { below80, from80To90, atLeast90 }

enum CfFeedbackOutcome { complete, timeout, failed }

typedef CfFeedbackGroup = ({
  CfAccessIsp isp,
  bool download,
  bool ipv6,
  CfFeedbackProtocol protocol,
});
typedef CfFeedbackAttempt = ({
  CfFeedbackGroup group,
  CfFeedbackOutcome outcome,
  CfFeedbackSpeed? speed,
});

class CfFeedbackParticipant {
  bool _consent = false;
  int? _lastDay;
  final _days = <int, Map<CfFeedbackGroup, List<CfFeedbackAttempt>>>{};

  void consent(bool allowed) {
    _consent = allowed;
    if (!allowed) _days.clear();
  }

  void _expire(int day) {
    _days.removeWhere((d, _) => day - d >= 14 || d > day);
  }

  // A single daily batch across all access networks. Unknown ISP, unknown
  // protocol, canceled and untested samples have no input representation.
  bool include(DateTime date, Iterable<CfFeedbackAttempt> attempts) {
    final day =
        date.toUtc().millisecondsSinceEpoch ~/ Duration.millisecondsPerDay;
    _expire(day);
    if (!_consent || _lastDay != null && _lastDay! >= day) return false;
    final groups = <CfFeedbackGroup, List<CfFeedbackAttempt>>{};
    for (final a in attempts) {
      final values = groups.putIfAbsent(a.group, () => []);
      if (values.length < 4) values.add(a);
    }
    if (groups.isEmpty) return false;
    _lastDay = day;
    _days[day] = groups;
    return true;
  }
}

({CfFeedbackRate rate, CfFeedbackSpeed? speed})? cfFeedbackPreview(
  Iterable<CfFeedbackParticipant> participants,
  CfFeedbackGroup group,
  DateTime now,
) {
  final day = now.toUtc().millisecondsSinceEpoch ~/ Duration.millisecondsPerDay;
  var contributors = 0, speedContributors = 0, weight = 0, successes = 0;
  final speeds = [0, 0, 0];
  for (final p in participants.toSet()) {
    p._expire(day);
    var measured = false, contributed = false;
    for (final entry in p._days.entries) {
      final age = day - entry.key;
      final units = age < 3
          ? 4
          : age < 7
          ? 2
          : 1;
      for (final sample in entry.value[group] ?? const <CfFeedbackAttempt>[]) {
        contributed = true;
        weight += units;
        if (sample.outcome != CfFeedbackOutcome.complete) continue;
        successes += units;
        if (sample.speed case final speed?) {
          measured = true;
          speeds[speed.index] += units;
        }
      }
    }
    if (contributed) contributors++;
    if (measured) speedContributors++;
  }
  if (contributors < 2) return null;
  CfFeedbackSpeed? speed;
  if (speedContributors >= 2) {
    var midpoint = (speeds.reduce((a, b) => a + b) + 1) ~/ 2;
    for (final band in CfFeedbackSpeed.values) {
      midpoint -= speeds[band.index];
      if (midpoint <= 0) {
        speed = band;
        break;
      }
    }
  }
  return (
    rate: successes * 10 >= 9 * weight
        ? CfFeedbackRate.atLeast90
        : successes * 10 >= 8 * weight
        ? CfFeedbackRate.from80To90
        : CfFeedbackRate.below80,
    speed: speed,
  );
}
