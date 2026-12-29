import 'cf_directions.dart';
import 'cf_settings.dart';

typedef _Transfer = ({
  String up,
  String down,
  bool manual,
  int target,
  int bytes,
  bool complete,
  int? elapsed,
  int? first,
  int? gap,
});

bool _healthy(_Transfer s) =>
    s.complete &&
    s.gap != null &&
    s.gap! < 2000 &&
    (s.manual || (s.target >= 4096 && s.bytes == s.target));

/// One in-memory round. Keep the control attempts, including repeated
/// comparisons, separate from edge traces and from the ranking projection.
class CfObservationRound {
  CfObservationRound(
    this.plan,
    this.time, {
    this.networkEpoch,
    this.profileRevision,
    this.candidateRevision,
    this.fixedProtocols = const {},
  });
  final CfPlan plan;
  final DateTime time;
  final int? networkEpoch;
  final String? profileRevision;
  final String? candidateRevision;
  final Map<bool, String> fixedProtocols;
  final edge = <({bool download, Map sample})>[];
  final chain = <Map>[];
  final manual = <Map>[];
  int get length => edge.length + chain.length + manual.length;
}

/// Scoped by the account, network and applied profile provider. History can
/// only reorder addresses that remain eligible in the current snapshot.
class CfDownloadHistory {
  final _history = <CfObservationRound>[];
  final _rounds = <(Object, bool), int>{};

  // New subscription, same account/profile/network. Never carry proxy trials
  // across the boundary: no receipt here proves the actual exit is unchanged.
  void inheritEdges(CfDownloadHistory previous, DateTime now) {
    for (final old in previous.recent(now)) {
      if (old.plan.endpoints == null ||
          old.edge.isEmpty && old.manual.isEmpty) {
        continue;
      }
      final round = CfObservationRound(
        old.plan,
        old.time,
        networkEpoch: old.networkEpoch,
        profileRevision: old.profileRevision,
        candidateRevision: old.candidateRevision,
      );
      round.edge.addAll(old.edge);
      round.manual.addAll(old.manual);
      save(round);
    }
  }

  void clear() {
    _history.clear();
    _rounds.clear();
  }

  void save(CfObservationRound round) {
    if (round.length == 0 || round.length > 128) return;
    _history.removeWhere(
      (r) => round.time.difference(r.time) >= const Duration(hours: 6),
    );
    var total = _history.fold<int>(round.length, (n, r) => n + r.length);
    while (total > 128) {
      total -= _history.removeAt(0).length;
    }
    _history.add(round);
  }

  List<CfObservationRound> recent(DateTime now) {
    _expire(now);
    return List.unmodifiable(_history);
  }

  void _expire(DateTime now) {
    _history.removeWhere(
      (s) =>
          now.isBefore(s.time) ||
          now.difference(s.time) >= const Duration(hours: 6),
    );
  }

  // Direct edge downloads are hints only. No proxy throughput is inferred.
  void manual(
    CfPlan plan,
    CfOptimizerSettings settings,
    Map item, {
    bool? download,
  }) {
    if (settings.downloadTestHost != defaultCfDownloadTestHost ||
        settings.downloadTestPath != defaultCfDownloadTestPath ||
        item['downloadProtocol'] != 'h2' ||
        item['downloadComplete'] is! bool ||
        item['downloadMaxGapMs'] is! int ||
        item['ip'] is! String) {
      return;
    }
    final down = download ?? plan.split;
    final round = CfObservationRound(plan, DateTime.now());
    round.manual.add({
      'upload': down ? '' : item['ip'],
      'download': down ? item['ip'] : '',
      if (!down) 'uploadProtocol': 'h2',
      if (down) 'downloadProtocol': 'h2',
      'bytes': item['downloadBytes'],
      'outcome': item['downloadComplete'] == true ? 'complete' : 'error',
      'maxGapMs': item['downloadMaxGapMs'],
    });
    save(round);
  }

  void record(
    CfPlan plan,
    Map<bool, String> fixedProtocols,
    List samples,
    DateTime now,
  ) {
    final round = CfObservationRound(plan, now, fixedProtocols: fixedProtocols);
    round.chain.addAll(samples.whereType<Map>());
    save(round);
  }

  Iterable<_Transfer> _matching(
    CfPlan plan,
    bool download,
    String protocol,
  ) sync* {
    for (final round in _history.reversed) {
      final manual = round.manual.isNotEmpty;
      if (manual
          ? cfEdgeKey(round.plan, download) != cfEdgeKey(plan, download)
          : round.plan != plan) {
        continue;
      }
      // Each path has one vote per round. A failed confirmation supersedes
      // the small successful probe without discarding its original evidence.
      final seen = <(String, String)>{};
      for (final sample in (manual ? round.manual : round.chain).reversed) {
        final up = sample['upload'] as String?,
            down = sample['download'] as String?;
        if (up == null ||
            down == null ||
            up.isNotEmpty && down.isNotEmpty && up != down ||
            !seen.add((up, down)) ||
            (download ? down : up).isEmpty) {
          continue;
        }
        final outcome = sample['outcome'];
        if (!const {
          'complete',
          'truncated',
          'stalled',
          'error',
          'timeout',
        }.contains(outcome)) {
          continue;
        }
        String? observed(bool leg) {
          final value = sample[leg ? 'downloadProtocol' : 'uploadProtocol'];
          return switch (value) {
            'h2' => 'h2',
            'h3' => 'h3',
            null => round.fixedProtocols[leg],
            _ => null,
          };
        }

        if (observed(download) != protocol ||
            !plan.split &&
                observed(true) != null &&
                observed(true) != protocol) {
          continue;
        }
        final bytes = sample['bytes'] as int? ?? 0;
        yield (
          up: up,
          down: down,
          manual: manual,
          target: sample['targetBytes'] as int? ?? bytes,
          bytes: bytes,
          complete: outcome == 'complete',
          elapsed: sample['elapsedMs'] as int?,
          first: sample['firstByteMs'] as int?,
          gap: sample['maxGapMs'] as int?,
        );
      }
    }
  }

  // The core interleaves families and truncates after this step. Retest at
  // most two known addresses first, leaving room for fresh candidates.
  List<String> screenOrder(
    CfPlan plan,
    bool download,
    List<String> protocols,
    List<String> active,
    DateTime now,
  ) {
    _expire(now);
    if (active.isEmpty) return active;
    final key = (cfEdgeKey(plan, download), download);
    final round = _rounds[key] ?? 0;
    _rounds[key] = round + 1;
    final recent = <String>{};
    for (final proto in protocols) {
      for (final sample in _matching(plan, download, proto)) {
        final ip = download ? sample.down : sample.up;
        if (!sample.manual && _healthy(sample) && active.contains(ip)) {
          recent.add(ip);
        }
      }
    }
    // A trace may order a fresh probe, never stand in for one. Keep the
    // newest result per address and actual protocol, including failures.
    final seen = <(String, String)>{};
    for (final prior in _history.reversed) {
      if (cfEdgeKey(prior.plan, download) != key.$1) continue;
      for (final edge in prior.edge) {
        if (edge.download != download) continue;
        final sample = edge.sample;
        final ip = sample['ip'], protocol = sample['protocol'];
        if (ip is String &&
            protocol is String &&
            protocols.contains(protocol) &&
            active.contains(ip) &&
            seen.add((ip, protocol)) &&
            sample['actualProtocol'] == protocol &&
            sample['successCount'] == 2 &&
            sample['failure'] == null) {
          recent.add(ip);
        }
      }
    }
    final offset = round % active.length;
    return {
      ...recent.take(2),
      ...active.skip(offset),
      ...active.take(offset),
    }.toList();
  }

  List<String> shortlist(
    CfPlan plan,
    bool download,
    String protocol,
    Map<String, String> eligible,
    DateTime now, {
    Map<String, String> byProtocol = const {},
  }) {
    _expire(now);
    final good = <String>[],
        edgeOnly = <String>[],
        unknown = <String>[],
        poor = <String>[];
    final speeds = <String, (int, int, int, int)>{};
    for (final ip in eligible.keys) {
      final relevant = _matching(
        plan,
        download,
        byProtocol[ip] ?? protocol,
      ).where((s) => (download ? s.down : s.up) == ip);
      final trials = relevant.where((s) => !s.manual).toList();
      final edge = relevant.where((s) => s.manual).firstOrNull;
      // Prefer the largest independently repeated size. A quick probe
      // cannot erase a stall during confirmation or win on total time.
      final sizes = trials.map((s) => s.target).toSet().toList()
        ..sort((a, b) => b.compareTo(a));
      var classified = false;
      for (final size in sizes) {
        final batch = trials.where((s) => s.target == size).take(4).toList();
        if (batch.length < 2) continue;
        final ok = batch.where(_healthy).toList();
        if (ok.length * 4 >= batch.length * 3) {
          good.add(ip);
          int mean(int? Function(_Transfer) get) {
            final times = ok.map(get).nonNulls.toList();
            return times.length == ok.length
                ? times.reduce((a, b) => a + b) ~/ times.length
                : 1 << 31;
          }

          speeds[ip] = (
            size,
            mean((s) => s.elapsed),
            mean((s) => s.first),
            mean((s) => s.gap),
          );
          classified = true;
        } else if (ok.length * 2 <= batch.length) {
          poor.add(ip);
          classified = true;
        }
        break;
      }
      if (classified) continue;
      if (trials.isNotEmpty || edge == null) {
        unknown.add(ip);
      } else if (_healthy(edge)) {
        edgeOnly.add(ip);
      } else {
        poor.add(ip);
      }
    }
    final order = good.toList();
    good.sort((a, b) {
      final aProto = byProtocol[a] ?? protocol;
      final bProto = byProtocol[b] ?? protocol;
      if (aProto != bProto) return aProto == protocol ? -1 : 1;
      final x = speeds[a]!, y = speeds[b]!;
      for (final cmp in [
        y.$1.compareTo(x.$1),
        x.$2.compareTo(y.$2),
        x.$3.compareTo(y.$3),
        x.$4.compareTo(y.$4),
      ]) {
        if (cmp != 0) return cmp;
      }
      return order.indexOf(a).compareTo(order.indexOf(b));
    });
    // Rotate the exploration choice even when Go returns the same fastest
    // five every round. Only rotate addresses actually screened this time.
    final round = _rounds[(cfEdgeKey(plan, download), download)] ?? 1;
    if (unknown.isNotEmpty && round > 1) {
      unknown.insert(0, unknown.removeAt((round - 1) % unknown.length));
    }
    // Reserve one slot per measured region, then fill in preference order.
    final ranked = [
      ...good.take(4),
      ...unknown.take(1),
      ...good.skip(4),
      ...edgeOnly,
      ...unknown.skip(1),
      ...poor,
    ];
    final regions = eligible.values.toSet();
    final selected = <String>[];
    for (final ip in ranked) {
      if (regions.remove(eligible[ip]) ||
          selected.length + regions.length < 5) {
        selected.add(ip);
      }
      if (selected.length == 5) break;
    }
    if (selected.length > 1 &&
        selected.every(
          (ip) => ip.contains(':') == selected.first.contains(':'),
        )) {
      for (final ip in ranked) {
        if (ip.contains(':') == selected.first.contains(':') ||
            poor.contains(ip)) {
          continue;
        }
        final i = selected.lastIndexWhere(
          (old) => eligible[old] == eligible[ip],
        );
        if (i >= 0) {
          selected[i] = ip;
          break;
        }
      }
    }
    return selected;
  }
}
