import 'package:fl_clash/my_plan/cf_directions.dart';
import 'package:fl_clash/my_plan/cf_download_history.dart';
import 'package:fl_clash/my_plan/cf_screen.dart';
import 'package:flutter_test/flutter_test.dart';

const target = (sni: 'edge.example.test', host: 'edge.example.test', port: 443);
const CfPlan plan = (
  name: 'example',
  plan: 'edge/a',
  revision: 1,
  split: false,
  server: 'edge.example.test',
  endpoints: null,
  sameAddress: false,
  automatic: (upload: false, download: false),
  downloadServer: null,
  upload: target,
  download: target,
);

Map trial(
  int i,
  int elapsed, {
  int size = 36 << 10,
  int first = 10,
  int gap = 3,
}) => {
  'upload': '192.0.2.$i',
  'download': '192.0.2.$i',
  'uploadProtocol': 'h2',
  'downloadProtocol': 'h2',
  'bytes': size,
  'targetBytes': size,
  'outcome': 'complete',
  'elapsedMs': elapsed,
  'firstByteMs': first,
  'maxGapMs': gap,
};

void main() {
  final now = DateTime.now();
  final pool = {for (var i = 1; i <= 8; i++) '192.0.2.$i': 'HK'};
  test(
    'current control, actual protocol, size and complete timings determine priority',
    () {
      final history = CfDownloadHistory();
      for (var n = 0; n < 2; n++) {
        history.record(plan, const {}, [
          trial(1, 1, size: 4096),
          trial(2, 400),
          trial(3, 200, first: 40),
          trial(4, 200, gap: 20),
          {...trial(5, 200), 'previous': true},
          {...trial(6, 20), 'bytes': 4096},
          {...trial(7, 10), 'download': '192.0.2.3'},
          {...trial(8, 5), 'uploadProtocol': ''},
        ], now);
      }
      expect(history.shortlist(plan, false, 'h2', pool, now).take(4), [
        '192.0.2.5',
        '192.0.2.4',
        '192.0.2.3',
        '192.0.2.2',
      ]);
      expect(
        history.shortlist(plan, false, 'h3', pool, now),
        pool.keys.take(5),
      );
    },
  );

  test(
    'fresh snapshot rotates while retaining validated eligible addresses',
    () {
      final history = CfDownloadHistory();
      history.record(plan, const {}, [trial(7, 50), trial(9, 30)], now);
      List<String> screen() => history.screenOrder(
        plan,
        false,
        ['h3', 'h2'],
        pool.keys.toList(),
        now,
      );
      final first = screen(), second = screen();
      expect(first.first, '192.0.2.7');
      expect(second.first, first.first);
      expect(second, isNot(first));
      expect(second, unorderedEquals(pool.keys));
      expect(
        history.shortlist(plan, false, 'h2', pool, now).first,
        '192.0.2.2',
      );
    },
  );

  test('auto screen probes H3 and H2 without changing legacy ALPN', () {
    List<String> protocols(Map meta, {bool automatic = true}) =>
        CfScreen.directions(
          plan,
          {
            'x-horizon-cf': meta,
            'xhttp-opts': {'mode': 'packet-up'},
            'alpn': ['h2'],
          },
          null,
          automatic: automatic,
        ).first.protocols;
    expect(protocols({'transport': 'auto'}), ['h3', 'h2']);
    expect(protocols({}), ['h2']);
    expect(protocols({'transport': 'auto'}, automatic: false), ['h3']);
  });
}
