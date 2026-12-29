import 'package:fl_clash/my_plan/cf_directions.dart';
import 'package:fl_clash/my_plan/cf_download_history.dart';
import 'package:fl_clash/my_plan/cf_feedback_preview.dart';
import 'package:fl_clash/my_plan/cf_trial_budget.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test(
    'only first known unmetered foreground round reserves large samples',
    () {
      const path = (epoch: 3, unmetered: true);
      final large = CfTrialBudget(first: true, network: path);
      expect(large.remaining, 25000000);
      large.charge(80000, large.screenRequests * 4096);
      large.charge(24000000, large.remaining);
      expect(large.remaining, 920000);
      expect(
        () => large.charge(920001, large.remaining),
        throwsFormatException,
      );
      for (final budget in [
        CfTrialBudget(first: false, network: path),
        CfTrialBudget(first: true, network: null),
        CfTrialBudget(first: true, network: (epoch: 4, unmetered: false)),
      ]) {
        expect(budget.large, isFalse);
        budget.charge(48 * 4096, 48 * 4096);
        expect(budget.remaining, 256 * 1024);
      }
    },
  );

  test('endpoint revisions and whole-round controls survive only in scope', () {
    Map proxy(int revision) => {
      'name': 'edge',
      'type': 'vless',
      'network': 'xhttp',
      'tls': true,
      'server': 'edge.example',
      'servername': 'edge.example',
      'port': 443,
      'xhttp-opts': {'mode': 'stream-up', 'host': 'edge.example'},
      'x-horizon-cf': {
        'version': 1,
        'plan': 'edge/a',
        'revision': 3,
        'split': false,
        'upload': true,
        'download': true,
        'endpoints': {
          'shared': {'id': 'edge/shared', 'revision': revision},
        },
      },
    };
    final plan = cfPlans([proxy(1)]).values.single;
    expect(plan.endpoints?.upload, plan.endpoints?.download);
    expect(cfPlans([proxy(0)]), isEmpty);
    expect(
      matchesCfChoice(proxy(2), plan, cfChoice(1, plan, CfMode.auto, null)),
      isFalse,
    );
    final now = DateTime.utc(2026, 1, 1);
    final history = CfDownloadHistory();
    for (var i = 0; i < 43; i++) {
      final round = CfObservationRound(
        plan,
        now,
        networkEpoch: 2,
        profileRevision: 'p',
        candidateRevision: 'c',
      );
      round.edge.add((download: false, sample: {'actualProtocol': 'h3'}));
      round.chain.addAll([
        {'original': true, 'outcome': 'timeout'},
        {
          'downloadProtocol': 'h2',
          'downloadFallback': true,
          'outcome': 'truncated',
        },
      ]);
      history.save(round);
    }
    final rounds = history.recent(now);
    expect(rounds.length, 42);
    expect(
      rounds.every(
        (r) =>
            r.length == 3 &&
            r.chain.first['original'] == true &&
            r.chain.last['downloadFallback'] == true,
      ),
      isTrue,
    );
    final budget = CfTrialBudget(
      first: true,
      network: (epoch: 2, unmetered: true),
    );
    final largest = CfObservationRound(plan, now);
    for (var i = 0; i < budget.screenRequests ~/ 2; i++) {
      largest.edge.add((download: i.isOdd, sample: {'protocol': 'h2'}));
    }
    for (var i = 0; i < 9 + 4 + 3; i++) {
      largest.chain.add({'outcome': 'timeout'});
    }
    history.save(largest);
    expect(history.recent(now).single.length, 128);
    expect(history.recent(now.add(const Duration(hours: 6))), isEmpty);
  });

  test(
    'local preview requires consent and distinct recent daily contributors',
    () {
      final a = CfFeedbackParticipant(), b = CfFeedbackParticipant();
      const group = (
        isp: CfAccessIsp.cu,
        download: true,
        ipv6: false,
        protocol: CfFeedbackProtocol.h3,
      );
      const sample = (
        group: group,
        outcome: CfFeedbackOutcome.complete,
        speed: CfFeedbackSpeed.from5To25,
      );
      final now = DateTime.utc(2026, 1, 1);
      expect(a.include(now, [sample]), isFalse);
      a.consent(true);
      b.consent(true);
      expect(a.include(now, [sample]), isTrue);
      expect(a.include(now, [sample]), isFalse);
      expect(cfFeedbackPreview([a, a], group, now), isNull);
      expect(b.include(now, [sample]), isTrue);
      expect(
        cfFeedbackPreview([a, b], group, now)?.speed,
        CfFeedbackSpeed.from5To25,
      );
      expect(
        cfFeedbackPreview(
          [a, b],
          (
            isp: CfAccessIsp.ct,
            download: true,
            ipv6: false,
            protocol: CfFeedbackProtocol.h3,
          ),
          now,
        ),
        isNull,
      );
      b.consent(false);
      expect(cfFeedbackPreview([a, b], group, now), isNull);
      b.consent(true);
      b.include(now.add(const Duration(days: 1)), [sample]);
      expect(
        cfFeedbackPreview([a, b], group, now.add(const Duration(days: 14))),
        isNull,
      );
    },
  );
}
