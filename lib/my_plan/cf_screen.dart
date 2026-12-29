import 'cf_trial_budget.dart';

import 'package:fl_clash/core/controller.dart';

import 'cf_directions.dart';
import 'cf_download_history.dart';
import 'cf_settings.dart';
import 'cf_snapshot.dart';

/// Each physical endpoint uses its own subscription transport and origin.
class CfScreen {
  final CfPlan plan;
  final CfTarget target;
  final String? origin;
  final List<String> protocols;
  final String? currentIp;
  final bool download;
  final bool automaticTransport;

  const CfScreen(
    this.plan,
    this.target,
    this.origin,
    this.protocols,
    this.currentIp,
    this.download, {
    this.automaticTransport = false,
  });

  static List<CfScreen> directions(
    CfPlan plan,
    Map proxy,
    CfPreference? current, {
    bool automatic = false,
  }) {
    final meta = proxy['x-horizon-cf'] as Map;
    final opts = proxy['xhttp-opts'] as Map;
    final separate = opts['download-settings'] as Map?;
    final downAlpn = separate?.containsKey('alpn') == true
        ? separate!['alpn']
        : proxy['alpn'];
    // Mirror the adapter's transport requirements. cfPlans already validated
    // the TLS targets, host names and independent direction flags.
    bool onlyH2(Object? value) =>
        value is List && value.length == 1 && value.first == 'h2';
    final auto =
        meta['transport'] == 'auto' &&
        const {'packet-up', 'stream-up'}.contains(opts['mode']) &&
        (proxy['dialer-proxy']?.toString().trim().isEmpty ?? true) &&
        proxy['skip-cert-verify'] != true &&
        (plan.upload == null ||
            plan.upload!.port == 443 && onlyH2(proxy['alpn'])) &&
        (!plan.split ||
            plan.download == null ||
            plan.download!.port == 443 &&
                separate?['skip-cert-verify'] != true &&
                onlyH2(downAlpn));
    List<String> allowed(Object? alpn) {
      if (auto) return const ['h3', 'h2'];
      // The XHTTP transport selects QUIC only for an exclusive h3 ALPN.
      if (alpn == null) return const ['h2'];
      if (alpn is! List) return const [];
      if (alpn.length == 1 && alpn.first == 'h3') return const ['h3'];
      return alpn.contains('h2') ? const ['h2'] : const [];
    }

    String? origin(String field) =>
        meta[field] is String ? meta[field] as String : null;
    final screens = [
      if (plan.upload case final target?)
        CfScreen(
          plan,
          target,
          origin('upload_origin_region'),
          allowed(proxy['alpn']),
          current?.upload,
          false,
          automaticTransport: auto,
        ),
      if (plan.split && plan.download != null)
        CfScreen(
          plan,
          plan.download!,
          origin('download_origin_region'),
          allowed(downAlpn),
          current?.download,
          true,
          automaticTransport: auto,
        ),
    ];
    if (!auto || automatic) return screens;
    // A manual action runs one trace protocol on one endpoint.
    return [
      for (final screen in screens)
        for (final protocol in screen.protocols)
          CfScreen(
            plan,
            screen.target,
            screen.origin,
            [protocol],
            screen.currentIp,
            screen.download,
            automaticTransport: true,
          ),
    ];
  }

  Future<List<String>?> run(
    CoreController core,
    CfSnapshot snapshot,
    CfProfile profile,
    List<String> customCidrs,
    bool dualStack,
    int directions,
    CfDownloadHistory history, {
    CfTrialBudget? budget,
    CfObservationRound? round,
  }) async {
    final ips = snapshot.active;
    if (protocols.isEmpty || (ips != null && ips.isEmpty)) return const [];
    final small = budget?.large != true;
    final requests = (budget?.screenRequests ?? 48) ~/ directions;
    final raw = await core.cfSweep(
      ipv6: false,
      dualStack: dualStack,
      candidateIps: ips == null
          ? null
          : history.screenOrder(plan, download, protocols, ips, DateTime.now()),
      protocols: protocols,
      originRegion: origin,
      metered: small,
      maxRequests: requests,
      maxTotalBytes: requests * 4096,
      timeoutMs: (small ? 12000 : 35000) ~/ directions,
      concurrency: 6,
      maxSubnets: 0,
      sni: target.sni,
      host: target.host,
      port: target.port,
      preferredCnames: profile.enableCnameHybrid
          ? profile.preferredCnames
          : const [],
      customCidrs: customCidrs,
      preferredRegions: profile.preferredRegions,
      excludeIps: [?currentIp],
      enableDownload: false,
      downloadHost: '',
      downloadPath: '',
      downloadMaxBytes: 0,
      minMbps: 0,
      targetPerRegion: 1,
      earlyExitOnCname: false,
    );
    budget?.charge(raw['downloadBytes'] as int, requests * 4096);
    final observations = raw['observations'] as List?;
    if (round != null && observations != null) {
      for (final entry in observations.whereType<Map>()) {
        round.edge.add((download: download, sample: entry));
      }
    }
    if (raw['budgetExhausted'] == true) return null;
    final results = raw['results'];
    if (results is! List) {
      throw const FormatException('Missing CF screening results');
    }
    final eligible = <String, String>{};
    final byProtocol = <String, String>{};
    // Prefer the H3 measurement for each address. A successful H2 trace
    // can reach a different colo and must not replace that region.
    for (final protocol in protocols) {
      for (final entry in [...results, ...?observations].whereType<Map>()) {
        final ip = entry['ip'];
        if (entry['successCount'] == 2 &&
            entry['failure'] == null &&
            entry['actualProtocol'] == protocol &&
            entry['protocol'] == protocol &&
            const {'HK', 'JP', 'SG', 'US', 'OTHER'}.contains(entry['region']) &&
            ip is String &&
            ip != currentIp &&
            !eligible.containsKey(ip) &&
            (dualStack || !ip.contains(':')) &&
            snapshot.allows(ip, null)) {
          eligible[ip] = entry['region'] as String;
          byProtocol[ip] = protocol;
        }
      }
    }
    return history.shortlist(
      plan,
      download,
      protocols.first,
      eligible,
      DateTime.now(),
      byProtocol: byProtocol,
    );
  }
}
