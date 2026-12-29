import 'package:fl_clash/core/controller.dart';
import 'package:fl_clash/core/spill.dart';
import 'package:fl_clash/core/interface.dart';
import 'package:fl_clash/core/method.dart';
import 'package:fl_clash/my_plan/cf_directions.dart';
import 'package:fl_clash/my_plan/cf_download_history.dart';
import 'package:fl_clash/my_plan/cf_screen.dart';
import 'package:fl_clash/my_plan/cf_settings.dart';
import 'package:fl_clash/my_plan/cf_snapshot.dart';
import 'package:flutter_test/flutter_test.dart';

class _Sweep extends CoreHandlerInterface {
  Map? request;
  bool exhausted = false;
  @override
  Future<Object?> invokeMethod({
    required CoreMethod method,
    Object? arguments,
    Duration? timeout,
    CoreResultModel? model,
  }) async {
    expect(method, CoreMethod.cfSweep);
    request = arguments as Map;
    return {
      'budgetExhausted': exhausted,
      'results': [
        for (final protocol in ['h2', 'h3'])
          {
            'ip': protocol == 'h3' ? _v6 : _v4,
            'protocol': protocol,
            'actualProtocol': protocol,
            'successCount': 2,
            'region': 'JP',
          },
      ],
    };
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

const _v4 = '192.0.2.3', _v6 = '2001:db8::4';
const _key = 'x-horizon-cf-candidates';
Map<String, dynamic> _raw() => {
  _key: {
    'revision': '2026-12-27T13:32:29Z',
    'addresses': [
      for (final ip in [_v4, _v6])
        {'ip': ip, 'expires_at': '2099-12-27T13:32:29Z'},
      {'ip': '192.0.2.2', 'expires_at': '2020-01-01T00:00:00Z'},
    ],
  },
  'proxies': [
    {
      'name': 'edge',
      'type': 'vless',
      'network': 'xhttp',
      'server': 'up.example.test',
      'ip-version': 'ipv4-only',
      'port': 443,
      'tls': true,
      'servername': 'up.example.test',
      'alpn': ['h3'],
      'x-horizon-cf': {
        'version': 1,
        'plan': 'n/a',
        'revision': 1,
        'upload': true,
        'download': true,
        'split': true,
        'download_origin_region': 'JP',
      },
      'xhttp-opts': {
        'mode': 'packet-up',
        'host': 'up.example.test',
        'download-settings': {
          'server': 'down.example.test',
          'port': 443,
          'tls': true,
          'servername': 'down.example.test',
          'host': 'down.example.test',
          'alpn': ['h2', 'http/1.1'],
        },
      },
    },
  ],
};

void main() {
  test(
    'absent, empty, expired and invalid snapshots have distinct semantics',
    () {
      expect(CfSnapshot.fromConfig({}).active, isNull);
      for (final value in [
        null,
        {},
        {'revision': 'a', 'addresses': []},
      ]) {
        expect(CfSnapshot.fromConfig({_key: value}).active, isEmpty);
      }
      final snapshot = CfSnapshot.fromConfig(_raw());
      expect(snapshot.active, [_v4, _v6]);
      expect(snapshot.allows('192.0.2.2', _v6), isFalse);
      expect(snapshot.allows(_v4, '2001:db8:0:0::4'), isTrue);
    },
  );

  test(
    'screening preserves authorized ALPN and origin independently of node IPv4 preference',
    () async {
      final raw = _raw();
      final plan = cfPlans(raw['proxies']).values.single;
      final requests = CfScreen.directions(plan, raw['proxies'][0], null);
      final api = _Sweep();
      final core = CoreController.scoped(api);
      Future<List<String>?> run(CfScreen screen) => screen.run(
        core,
        CfSnapshot.fromConfig(raw),
        const CfProfile(),
        [],
        true,
        requests.length,
        CfDownloadHistory(),
      );
      expect(await run(requests.first), [_v6]);
      expect(api.request!['dualStack'], true);
      expect(api.request!['candidateIps'], [_v4, _v6]);
      expect(api.request!['protocols'], ['h3']);
      expect(api.request!['originRegion'], isNull);
      expect(await run(requests.last), [_v4]);
      expect(api.request!['originRegion'], 'JP');
      expect(api.request!['protocols'], ['h2']);
      api.exhausted = true;
      expect(await run(requests.last), isNull);
    },
  );

  test(
    'trial history respects regions, protocol, direction, stalls and expiry',
    () {
      final history = CfDownloadHistory();
      final plan = cfPlans(_raw()['proxies']).values.single;
      final now = DateTime.now();
      final pool = {
        for (var i = 1; i <= 7; i++) '192.0.2.$i': i == 1 ? 'HK' : 'JP',
      };
      List<String> pick(bool download, String protocol, DateTime time) =>
          history.shortlist(plan, download, protocol, pool, time);
      final baseline = pool.keys.take(5).toList();
      for (var i = 0; i < 2; i++) {
        history.record(
          plan,
          {true: 'h2'},
          [
            for (final ip in [1, 2, 6, 7, 8])
              {
                'upload': '',
                'download': '192.0.2.$ip',
                'bytes': 4096,
                'maxGapMs': ip <= 2 ? 2100 : 50,
                'outcome': ip == 7 ? 'budget' : 'complete',
              },
          ],
          now,
        );
      }
      final order = pick(true, 'h2', now);
      expect(order.first, '192.0.2.6');
      expect(order, contains('192.0.2.1'));
      expect(order, isNot(contains('192.0.2.2')));
      expect(order, isNot(contains('192.0.2.8')));
      expect(pick(false, 'h2', now), baseline);
      expect(pick(true, 'h3', now), baseline);
      expect(pick(true, 'h2', now.add(const Duration(hours: 6))), baseline);
      history.manual(plan, const CfOptimizerSettings(), {
        'downloadComplete': true,
        'downloadMaxGapMs': 2200,
        'downloadProtocol': 'h2',
        'ip': '192.0.2.3',
      });
      expect(pick(true, 'h2', DateTime.now()), isNot(contains('192.0.2.3')));
    },
  );

  test(
    'paired confirmation supersedes the small probe and preserves both families',
    () {
      final history = CfDownloadHistory();
      final plan = cfPlans(_raw()['proxies']).values.single;
      final now = DateTime.now();
      final pool = {
        for (var i = 1; i <= 6; i++) '192.0.2.$i': i == 1 ? 'HK' : 'JP',
        _v6: 'HK',
      };
      for (var n = 0; n < 2; n++) {
        history.record(
          plan,
          {true: 'h2', false: 'h3'},
          [
            for (final id in [2, 6]) ...[
              {
                'upload': '192.0.2.$id',
                'download': '192.0.2.$id',
                'outcome': 'complete',
                'bytes': 4096,
                'maxGapMs': 0,
              },
              {
                'upload': '192.0.2.$id',
                'download': '192.0.2.$id',
                'outcome': id == 2 ? 'truncated' : 'complete',
                'bytes': 36 << 10,
                'maxGapMs': 10,
              },
            ],
            {
              'upload': '192.0.2.6',
              'download': '192.0.2.2',
              'outcome': 'error',
            },
          ],
          now,
        );
      }
      for (final down in [false, true]) {
        final selected = history.shortlist(
          plan,
          down,
          down ? 'h2' : 'h3',
          pool,
          now,
        );
        expect(selected, hasLength(5));
        expect(selected.first, '192.0.2.6');
        expect(selected, contains(_v6));
        expect(selected, isNot(contains('192.0.2.2')));
      }
    },
  );

  test('automatic pairs expire atomically, manual pins keep their intent', () {
    for (final mode in [CfMode.auto, CfMode.fixed]) {
      final raw = _raw();
      final plan = cfPlans(raw['proxies']).values.single;
      applyCloudflareServerOverridesToRawConfig(
        rawConfig: raw,
        profileId: 7,
        effectiveCfMode: 'opt_in',
        preferences: [cfChoice(7, plan, mode, _v6, downloadIp: '192.0.2.2')],
      );
      final first = raw['proxies'][0];
      expect(first['server'], mode == CfMode.auto ? plan.server : _v6);
      expect(
        first['xhttp-opts']['download-settings']['server'],
        mode == CfMode.auto ? plan.downloadServer : '192.0.2.2',
      );
    }
  });

  test(
    'compact plans apply a host pin only in authorized directions and suppress stale auto choices',
    () {
      final settings = const CfOptimizerSettings().upsertProfile(
        const CfProfile(pinnedIpv6: '2606:4700::10'),
      );
      for (final enabled in [true, false]) {
        final raw = <String, dynamic>{
          'x-flclash-cf-plans': [
            {
              'plan': 'jp/download',
              'revision': 2,
              'upload': false,
              'download': true,
            },
          ],
        };
        applyCloudflareServerOverridesToRawConfig(
          rawConfig: raw,
          profileId: 1,
          effectiveCfMode: 'opt_in',
          cfSettings: settings,
          ipv6MasterEnabled: enabled,
          preferences: const [
            (
              profileId: 1,
              plan: 'jp/download',
              revision: 2,
              mode: CfMode.auto,
              upload: null,
              download: '192.0.2.1',
            ),
          ],
        );
        expect(raw.containsKey('x-flclash-cf-plans'), isFalse);
        expect(
          raw[cfOverridesKey],
          enabled
              ? [
                  {
                    'plan': 'jp/download',
                    'revision': 2,
                    'download': '2606:4700::10',
                  },
                ]
              : null,
        );
      }
    },
  );
}
