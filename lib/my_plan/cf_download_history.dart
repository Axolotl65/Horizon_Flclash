import 'cf_directions.dart';
import 'cf_settings.dart';

/// In-memory trial ordering only. An untested IP can never be introduced here.
class CfDownloadHistory {
  final _samples =
      <
        ({
          CfPlan plan,
          bool download,
          String protocol,
          String ip,
          bool manual,
          DateTime time,
          bool complete,
          int? gap,
        })
      >[];

  void clear() => _samples.clear();

  void _add(
    CfPlan plan,
    bool download,
    String protocol,
    String ip,
    bool manual,
    bool complete,
    int? gap,
    DateTime time,
  ) {
    if (_samples.length == 128) _samples.removeAt(0);
    _samples.add((
      plan: plan,
      download: download,
      protocol: protocol,
      ip: ip,
      manual: manual,
      time: time,
      complete: complete,
      gap: gap,
    ));
  }

  // The optional manual transfer reaches the edge directly. Keep it separate
  // from end-to-end trials and only compare the standard download target.
  void manual(CfPlan plan, CfOptimizerSettings settings, Map item) {
    if (settings.downloadTestHost != defaultCfDownloadTestHost ||
        settings.downloadTestPath != defaultCfDownloadTestPath ||
        item['downloadProtocol'] != 'h2' ||
        item['downloadComplete'] is! bool ||
        item['downloadMaxGapMs'] is! int ||
        item['ip'] is! String) {
      return;
    }
    _add(
      plan,
      plan.split,
      'h2',
      item['ip'],
      true,
      item['downloadComplete'],
      item['downloadMaxGapMs'],
      DateTime.now(),
    );
  }

  void record(
    CfPlan plan,
    Map<bool, String> protocols,
    List samples,
    DateTime now,
  ) {
    for (final sample in samples.cast<Map>()) {
      if (sample['original'] == true || sample['previous'] == true) continue;
      final up = sample['upload'] as String;
      final down = sample['download'] as String;
      // A mixed pair cannot tell us which of the two legs failed.
      if (plan.split && up.isNotEmpty && down.isNotEmpty) continue;
      final download = plan.split && down.isNotEmpty;
      final ip = download ? down : up;
      final protocol = protocols[download];
      if (protocol == null || ip.isEmpty) continue;
      final outcome = sample['outcome'];
      if (!const {
        'complete',
        'truncated',
        'stalled',
        'http_error',
        'error',
        'timeout',
      }.contains(outcome)) {
        continue;
      }
      _add(
        plan,
        download,
        protocol,
        ip,
        false,
        outcome == 'complete' && sample['bytes'] == 4096,
        sample['maxGapMs'] as int?,
        now,
      );
    }
  }

  List<String> shortlist(
    CfPlan plan,
    bool download,
    String protocol,
    Map<String, String> eligible,
    DateTime now,
  ) {
    _samples.removeWhere(
      (s) =>
          now.isBefore(s.time) ||
          now.difference(s.time) >= const Duration(hours: 6),
    );
    final good = <String>[], unknown = <String>[], poor = <String>[];
    for (final ip in eligible.keys) {
      final relevant = _samples.reversed.where(
        (s) =>
            s.plan == plan &&
            s.download == download &&
            s.protocol == protocol &&
            s.ip == ip,
      );
      final trials = relevant.where((s) => !s.manual).take(4).toList();
      final edge = relevant.where((s) => s.manual).firstOrNull;
      if (trials.length >= 2) {
        final completed = trials
            .where((s) => s.complete && s.gap != null && s.gap! < 2000)
            .length;
        if (completed * 4 >= trials.length * 3) {
          good.add(ip);
          continue;
        }
        if (completed * 2 <= trials.length) {
          poor.add(ip);
          continue;
        }
      }
      if (edge == null) {
        unknown.add(ip);
      } else if (edge.complete && edge.gap! < 2000) {
        good.add(ip);
      } else {
        poor.add(ip);
      }
    }
    // Keep one exploration slot even after repeated successful rounds.
    final slots = <String, int>{};
    for (final region in eligible.values.take(5)) {
      slots[region] = (slots[region] ?? 0) + 1;
    }
    final selected = <String>[];
    for (final ip in [
      ...good.take(4),
      ...unknown.take(1),
      ...good.skip(4),
      ...unknown.skip(1),
      ...poor,
    ]) {
      final region = eligible[ip]!;
      final remaining = slots[region] ?? 0;
      if (remaining == 0) continue;
      selected.add(ip);
      slots[region] = remaining - 1;
    }
    return selected;
  }
}
