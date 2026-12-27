import 'dart:io';

import 'package:fl_clash/core/controller.dart';

import 'cf_directions.dart';
import 'cf_download_history.dart';
import 'cf_settings.dart';
import 'cf_snapshot.dart';

/// A separate request for each physical CF endpoint. ALPN is taken from the
/// authorized transport, never inferred from the edge address.
class CfScreen {
  final CfPlan plan;
  final CfTarget target;
  final String? origin;
  final List<String> protocols;
  final String? currentIp;
  final bool download;

  const CfScreen(
    this.plan,
    this.target,
    this.origin,
    this.protocols,
    this.currentIp,
    this.download,
  );

  static List<CfScreen> directions(
    CfPlan plan,
    Map proxy,
    CfPreference? current,
  ) {
    final meta = proxy['x-horizon-cf'] as Map;
    final opts = proxy['xhttp-opts'] as Map;
    final separate = opts['download-settings'] as Map?;
    List<String> allowed(Object? alpn) {
      // The XHTTP transport selects QUIC only for an exclusive h3 ALPN.
      if (alpn == null) return const ['h2'];
      if (alpn is! List) return const [];
      if (alpn.length == 1 && alpn.first == 'h3') return const ['h3'];
      return alpn.contains('h2') ? const ['h2'] : const [];
    }

    String? origin(String field) =>
        meta[field] is String ? meta[field] as String : null;
    return [
      if (plan.upload case final target?)
        CfScreen(
          plan,
          target,
          origin('upload_origin_region'),
          allowed(proxy['alpn']),
          current?.upload,
          false,
        ),
      if (plan.split && plan.download != null)
        CfScreen(
          plan,
          plan.download!,
          origin('download_origin_region'),
          allowed(separate?['alpn'] ?? proxy['alpn']),
          current?.download,
          true,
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
    CfDownloadHistory history,
  ) async {
    final ips = snapshot.active;
    if (protocols.isEmpty || (ips != null && ips.isEmpty)) return const [];
    // No additional network permissions. Use the smaller budget on mobile.
    final mobile = Platform.isAndroid || Platform.isIOS;
    final requests = (mobile ? 48 : 288) ~/ directions;
    final raw = await core.cfSweep(
      ipv6: false,
      dualStack: dualStack,
      candidateIps: ips,
      protocols: protocols,
      originRegion: origin,
      metered: mobile,
      maxRequests: requests,
      maxTotalBytes: requests * 4096,
      timeoutMs: (mobile ? 12000 : 35000) ~/ directions,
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
    if (raw['budgetExhausted'] == true) return null;
    final results = raw['results'];
    if (results is! List) {
      throw const FormatException('Missing CF screening results');
    }
    final observations = raw['observations'] as List?;
    final eligible = <String, String>{
      for (final entry in [...results, ...?observations].whereType<Map>())
        if (entry['successCount'] == 2 &&
            entry['failure'] == null &&
            entry['actualProtocol'] == entry['protocol'] &&
            protocols.contains(entry['protocol']) &&
            const {'HK', 'JP', 'SG', 'US', 'OTHER'}.contains(entry['region']) &&
            entry['ip'] is String &&
            entry['ip'] != currentIp &&
            (dualStack || !(entry['ip'] as String).contains(':')) &&
            snapshot.allows(entry['ip'], null))
          entry['ip'] as String: entry['region'] as String,
    };
    return history.shortlist(
      plan,
      download,
      protocols.single,
      eligible,
      DateTime.now(),
    );
  }
}
