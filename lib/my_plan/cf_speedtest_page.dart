import 'dart:async';

import 'package:fl_clash/core/controller.dart';
import 'package:fl_clash/features/form/form.dart';
import 'package:fl_clash/ui/icons/icons.dart';
import 'package:fl_clash/ui/ui.dart';
import 'package:fl_clash/widgets/widgets.dart';
import 'package:flutter/widgets.dart';

import 'cf_auto_probe.dart';
import 'cf_download_history.dart';
import 'cf_screen.dart';
import 'cf_snapshot.dart';
import 'cf_optimizer.dart';
import 'cf_optimizer_sheet.dart';
import 'cf_settings.dart';

String cfProfileLabel(CfProfile profile, bool zh) =>
    !zh &&
        profile.id == defaultCfProfileId &&
        profile.name == defaultCfProfileName
    ? 'Default'
    : profile.name;

typedef CfSpeedtestPickResult = ({
  CfPlan? plan,
  String profileId,
  CfMode mode,
  String ip,
  bool ipv6,
  MyPlanCfProbeResult? metric,
});

class MyPlanCfSpeedtestPage extends StatefulWidget {
  final List<CfPlan> plans;
  final List<CfScreen> screens;
  final CfSnapshot? snapshot;
  final CfPlan? initialPlan;
  final String? defaultRoute;
  final CfProfile? targetProfile;
  final CfOptimizerSettings settings;
  final bool ipv6MasterEnabled;
  final CfCandidateHistory? history;
  final CfCandidateHistory? Function()? beginProbe;
  final Future<void>? Function()? pending;
  final List<String> customCidrs;
  final String? Function() issue;
  final MyPlanCfTwoStageProbeRunner? twoStageProbeRunner;

  const MyPlanCfSpeedtestPage({
    super.key,
    required this.plans,
    this.screens = const [],
    this.snapshot,
    this.initialPlan,
    this.defaultRoute,
    this.targetProfile,
    required this.settings,
    this.ipv6MasterEnabled = true,
    required this.issue,
    this.history,
    this.beginProbe,
    this.pending,
    this.customCidrs = const [],
    this.twoStageProbeRunner,
  });

  @override
  State<MyPlanCfSpeedtestPage> createState() => _MyPlanCfSpeedtestPageState();
}

const _cfSweepSubnetOptions = <int>[512, 1500, 0];
const _cfSweepConcurrencyOptions = <int>[64, 128];

class CfSpeedtestMeasurement extends MyPlanCfProbeResult {
  final bool h2Verified;
  final String? h3Colo;

  CfSpeedtestMeasurement.fromSweep(Map item)
    : h2Verified = item['actualProtocol'] == 'h2',
      h3Colo = item['h3Ok'] == true ? item['h3Colo'] as String? : null,
      super(
        ip: (item['ip'] as String?) ?? '',
        cidr: (item['cidr'] as String?) ?? '',
        colo: (item['colo'] as String?)?.isEmpty == true
            ? null
            : item['colo'] as String?,
        tcpRttMs: (item['tcpMs'] as num?)?.toInt(),
        tlsRttMs: (item['tlsMs'] as num?)?.toInt(),
        httpsRttMs: (item['httpsMs'] as num?)?.toInt(),
        ttfbMs: (item['ttfbMs'] as num?)?.toInt(),
        ttfbP95Ms: (item['ttfbP95Ms'] as num?)?.toInt(),
        jitterMs: (item['jitterMs'] as num?)?.toInt(),
        lossRate: (item['lossRate'] as num?)?.toDouble() ?? 0.0,
        probeCount: (item['probeCount'] as num?)?.toInt() ?? 1,
        successCount: (item['successCount'] as num?)?.toInt() ?? 1,
        reachable: (item['successCount'] as num? ?? 0) > 0,
        h3Ok:
            item['h3Ok'] as bool? ?? (item['h3Failure'] != null ? false : null),
        h3Ms: (item['h3Ms'] as num?)?.toInt(),
        downloadMbps: (item['downloadMbps'] as num?)?.toDouble(),
        downloadBytes: (item['downloadBytes'] as num?)?.toInt(),
        downloadStatus: item['downloadStatus'] as String?,
      );
}

class _MyPlanCfSpeedtestPageState extends State<MyPlanCfSpeedtestPage> {
  bool get _zh => Localizations.localeOf(context).languageCode == 'zh';

  late CfProfile _profile;
  CfScreen? _screen;
  CfPlan? _plan;
  bool _ipv6 = false;
  int _subnetLimit = 512;
  int _concurrency = 128;
  bool _enableDownloadVerify = true;
  bool _advanced = false;
  bool _running = false;
  String? _retestingIp;
  MyPlanCfProbeStage? _stage;
  int _completed = 0;
  int _total = 0;
  String? _error;
  List<MyPlanCfProbeResult> _results = const [];
  final _partial = <String, MyPlanCfProbeResult>{};
  int _scannedSubnets = 0;
  int _aliveTcp = 0;
  int _elapsedMs = 0;
  bool _finished = false;
  void _clearResults() {
    _results = const [];
    _partial.clear();
    _finished = false;
    _error = null;
    _scannedSubnets = _aliveTcp = _elapsedMs = 0;
  }

  String _coverage() {
    final counts = <String, int>{};
    for (final item in _results.where((item) => item.reachable)) {
      final regions = {
        item.region ?? 'UNKNOWN',
        if (item case CfSpeedtestMeasurement(h3Colo: final code?))
          cfRegionForColo(code) ?? 'UNKNOWN',
      };
      for (final region in regions) {
        counts[region] = (counts[region] ?? 0) + 1;
      }
    }
    const regions = ['HK', 'JP', 'SG', 'US', 'OTHER'];
    final missing = regions.where((region) => !counts.containsKey(region));
    return [
      for (final region in regions)
        if (counts.containsKey(region)) '$region ${counts[region]}',
      if (counts['UNKNOWN'] case final n?) _zh ? '未知 $n' : 'Unknown $n',
      if (missing.isNotEmpty)
        _zh ? '缺少 ${missing.join(' / ')}' : 'Missing ${missing.join(' / ')}',
    ].join(' · ');
  }

  @override
  void initState() {
    super.initState();
    _profile = widget.targetProfile ?? widget.settings.activeProfile;
    _plan = widget.initialPlan ?? widget.plans.firstOrNull;
    _screen = _defaultScreen;
    if (!widget.ipv6MasterEnabled) {
      _ipv6 = false;
    }
  }

  CfScreen? get _defaultScreen => widget.screens
      .where(
        (s) =>
            s.plan == _plan &&
            s.automaticTransport &&
            s.protocols.single == widget.settings.transport.firstProtocol,
      )
      .firstOrNull;

  CfPlan? get _seedPlan => _plan;

  CfProbeDirection get _direction => switch (_screen) {
    final screen? when screen.plan.separateAddresses =>
      screen.download ? CfProbeDirection.download : CfProbeDirection.upload,
    _ => CfProbeDirection.shared,
  };

  CfTarget _resolveProbeTarget() {
    if (_screen case final screen?) return screen.target;
    final seed = _seedPlan;
    final candidate = seed?.upload ?? seed?.download;
    if (candidate != null) return candidate;
    return (
      sni: defaultCfDownloadTestHost,
      host: defaultCfDownloadTestHost,
      port: 443,
    );
  }

  String _stageText() {
    if (_screen case final screen?) {
      final protocol = screen.protocols.single.toUpperCase();
      return _zh ? '正在检测 $protocol 延迟…' : 'Testing $protocol latency…';
    }
    if (_stage == MyPlanCfProbeStage.bandwidth) {
      final total = _total > 0 ? _total : defaultCloudflareDownloadTopCount;
      return (_zh
          ? '下载测试（1 MB）$_completed/$total'
          : 'Download test (1 MB) $_completed/$total');
    }
    if (widget.twoStageProbeRunner != null && _total > 0) {
      return (_zh
          ? '请求延迟与成功率 $_completed/$_total'
          : 'Response time and success rate $_completed/$_total');
    }
    return (_zh
        ? '正在扫描（$_concurrency 并发）…'
        : 'Scanning ($_concurrency parallel tests)…');
  }

  String _sourceTag(String cidr) {
    if (cidr == '单点复测') return _zh ? cidr : 'Retest';
    if (cidr.startsWith('CNAME')) return cidr;
    return (_zh ? '网段 $cidr' : 'Subnet $cidr');
  }

  String _formatMetricsLine(MyPlanCfProbeResult item) {
    final parts = <String>[];
    final protocol = _screen?.protocols.single.toUpperCase();
    final h2 = item is CfSpeedtestMeasurement && item.h2Verified;
    final h3Colo = item is CfSpeedtestMeasurement ? item.h3Colo : null;
    final latency = item.ttfbMs ?? item.httpsRttMs;
    parts.add(
      [
        protocol ?? (h2 ? 'H2' : 'TTFB'),
        if (latency != null) '$latency ms',
        ?item.colo,
      ].join(' '),
    );
    if (protocol == null) {
      parts.add(switch (item.h3Ok) {
        true => [
          'H3',
          if (item.h3Ms != null) '${item.h3Ms} ms',
          ?h3Colo,
        ].join(' '),
        false => _zh ? 'H3 未通过' : 'H3 failed',
        null => _zh ? 'H3 未测' : 'H3 untested',
      });
    }
    final checked = protocol ?? (h2 ? 'H2' : (_zh ? '请求' : 'Requests'));
    parts.add(
      _zh
          ? '$checked 成功 ${item.successCount}/${item.probeCount}'
          : '$checked ${item.successCount}/${item.probeCount} passed',
    );
    if (item.downloadStatus == 'zero') {
      parts.add((_zh ? '无下载速度' : 'No download'));
    } else if (item.downloadStatus == 'blocked') {
      parts.add((_zh ? '测速源拒绝访问' : 'Test source denied access'));
    } else if (item.downloadMbps != null) {
      parts.add(
        '${_zh ? '边缘' : 'Edge'} ${item.downloadMbps!.toStringAsFixed(1)} Mbps',
      );
    }
    final detail = <String>[];
    if (item.tcpRttMs != null && item.tcpRttMs! > 0) {
      detail.add('TCP ${item.tcpRttMs}');
    }
    if (item.tlsRttMs != null && item.tlsRttMs! > 0) {
      detail.add('TLS ${item.tlsRttMs}');
    }
    if (item.jitterMs != null && item.probeCount >= 2) {
      detail.add(
        (_zh ? '抖动 ${item.jitterMs} ms' : 'Jitter ${item.jitterMs} ms'),
      );
    }
    if (detail.isNotEmpty) {
      parts.add(detail.join(' / '));
    }
    if (_advanced && item.cidr.isNotEmpty) parts.add(_sourceTag(item.cidr));
    return parts.join(' / ');
  }

  Future<List<Map>> _sweep(bool ipv6, {String? ip}) async {
    final target = _resolveProbeTarget();
    final screen = _screen;
    final retest = ip != null;
    final snapshot = screen == null ? null : widget.snapshot;
    // An explicit empty list disables discovery, including on a stale retest.
    final candidates = screen != null && ip != null
        ? [if (snapshot?.allows(ip, null) != false) ip]
        : snapshot?.active;
    final raw = await coreController.cfSweep(
      ipv6: ipv6,
      concurrency: screen != null
          ? 6
          : retest
          ? 16
          : _concurrency,
      maxSubnets: screen != null
          ? 0
          : retest
          ? 1
          : _subnetLimit,
      singleIp: screen == null ? ip : null,
      candidateIps: candidates,
      protocols: screen?.protocols,
      originRegion: screen?.origin,
      sni: target.sni,
      host: target.host,
      port: target.port,
      preferredCnames: !retest && _profile.enableCnameHybrid
          ? _profile.preferredCnames
          : const [],
      customCidrs: widget.customCidrs,
      preferredRegions: _profile.preferredRegions,
      excludeIps: const [],
      enableDownload: screen == null && (retest || _enableDownloadVerify),
      enableH3Probe: screen == null || screen.protocols.single == 'h3',
      downloadHost: widget.settings.downloadTestHost,
      downloadPath: widget.settings.downloadTestPath,
      downloadMaxBytes: cloudflareBandwidthCapBytes,
      minMbps: 0,
      targetPerRegion: retest ? 1 : 2,
      earlyExitOnCname: false,
    );
    if (!retest && mounted) {
      _scannedSubnets = (raw['scannedSubnets'] as num?)?.toInt() ?? 0;
      _aliveTcp = (raw['aliveTcp'] as num?)?.toInt() ?? 0;
      _elapsedMs = (raw['elapsedMs'] as num?)?.toInt() ?? 0;
    }
    final protocol = screen?.protocols.single;
    return [
      for (final item in (raw['results'] as List).whereType<Map>())
        if ((ip == null || item['ip'] == ip) &&
            (protocol == null ||
                item['ip'] is String &&
                    snapshot?.allows(item['ip'], null) != false &&
                    item['protocol'] == protocol &&
                    item['actualProtocol'] == protocol &&
                    item['failure'] == null &&
                    item['successCount'] == 2))
          item,
    ];
  }

  CfCandidateHistory? _history;

  Future<void> _start() async {
    if (_running || _retestingIp != null) return;
    _history = widget.beginProbe?.call() ?? widget.history;
    if (widget.issue() case final msg?) {
      setState(() {
        _clearResults();
        _error = msg;
      });
      return;
    }
    final target = _resolveProbeTarget();
    final useIpv6 = widget.ipv6MasterEnabled && _ipv6;
    setState(() {
      _advanced = false;
      _running = true;
      _stage = MyPlanCfProbeStage.latency;
      _completed = 0;
      _total = _subnetLimit > 0 ? _subnetLimit : 1500;
      _clearResults();
    });

    bool current() => mounted && widget.issue() == null;
    var results = const <MyPlanCfProbeResult>[];
    try {
      if (widget.twoStageProbeRunner != null) {
        results = await widget.twoStageProbeRunner!(
          ipv6: useIpv6,
          sampleCount: _subnetLimit > 0 ? _subnetLimit : 256,
          enableDownloadTest: _enableDownloadVerify,
          sniHost: target.sni,
          customCidrs: widget.customCidrs,
          onProgress: (stage, completed, total, latest) {
            if (!mounted) return;
            if (latest != null) _partial[latest.ip] = latest;
            setState(() {
              _stage = stage;
              _completed = completed;
              _total = total;
            });
          },
        );
      } else {
        final rawList = await _sweep(useIpv6);
        results = rawList.map(CfSpeedtestMeasurement.fromSweep).toList();
        if (!mounted) return;
        if (widget.pending?.call() case final wait?) await wait;
        if (!current()) throw const FormatException('测速已停止');
        if (_screen case final screen?) {
          final round = CfObservationRound(screen.plan, DateTime.now());
          for (final sample in rawList) {
            round.edge.add((download: screen.download, sample: sample));
          }
          _history?.downloads.save(round);
        } else if (_enableDownloadVerify && _seedPlan != null) {
          for (final item in rawList) {
            _history?.downloads.manual(
              _seedPlan!,
              widget.settings,
              item,
              download: _seedPlan!.upload == null,
            );
          }
        }
      }
      if (!current()) throw const FormatException('测速已停止');
      final seedPlan = _seedPlan;
      if (seedPlan != null && _screen == null) {
        _history?.remember(seedPlan, _direction, useIpv6, results);
      }
      setState(() {
        _results = results;
        _finished = true;
        _running = false;
        _stage = null;
      });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _error =
            widget.issue() ??
            (_zh
                ? '测速中断，请检查网络后重试'
                : 'Test interrupted. Check your connection and retry.');
        _results = results.isEmpty ? _partial.values.toList() : results;
        _running = false;
        _stage = null;
      });
    }
  }

  Future<void> _retestSingleIp(int index) async {
    if (_running || _retestingIp != null) return;
    if (index < 0 || index >= _results.length) return;
    if (widget.issue() case final message?) {
      setState(() {
        _finished = false;
        _error = message;
      });
      return;
    }
    final currentItem = _results[index];
    setState(() {
      _retestingIp = currentItem.ip;
      _error = null;
    });
    try {
      final rawList = await _sweep(
        currentItem.ip.contains(':'),
        ip: currentItem.ip,
      );
      if (!mounted) return;
      if (widget.pending?.call() case final wait?) await wait;
      if (!mounted) return;
      if (widget.issue() case final message?) {
        setState(() {
          _finished = false;
          _error = message;
        });
        return;
      }
      if (rawList.isEmpty) {
        setState(() {
          _results = List.of(_results)..removeAt(index);
          _error = _zh ? '复测未通过，已移除该地址' : 'Retest failed. Address removed.';
        });
        return;
      }
      final item = rawList.first;
      final refreshed = CfSpeedtestMeasurement.fromSweep(item);
      if (_screen == null && _seedPlan != null) {
        _history?.downloads.manual(
          _seedPlan!,
          widget.settings,
          item,
          download: _seedPlan!.upload == null,
        );
      }
      setState(() {
        _results = List.of(_results)..[index] = refreshed;
        _error = null;
      });
    } catch (_) {
      if (mounted) {
        setState(
          () =>
              _error = (_zh ? '复测失败，请稍后重试' : 'Retest failed. Try again later.'),
        );
      }
    } finally {
      if (mounted) setState(() => _retestingIp = null);
    }
  }

  @override
  Widget build(BuildContext context) {
    final colorScheme = context.colorScheme;
    final managed = _defaultScreen != null;
    final both =
        managed &&
        _plan!.separateAddresses &&
        _plan!.upload != null &&
        _plan!.download != null;
    final options = {
      for (final protocol in managed ? const ['h3', 'h2'] : const ['h2', 'h3'])
        protocol: ?widget.screens
            .where(
              (s) =>
                  s.plan == _plan &&
                  (!both || s.download == (_screen?.download ?? false)) &&
                  s.protocols.contains(protocol),
            )
            .firstOrNull,
    };
    final notes = [
      if (widget.defaultRoute case final route? when route != _plan?.name)
        _zh ? '当前使用 $route' : 'Default route · $route',
      if (_screen == null && _enableDownloadVerify)
        _zh ? '每个测速地址最多下载 1 MB' : 'Up to 1 MB per address',
    ];
    final regionSummary = _profile.preferredRegions.isEmpty
        ? (_zh ? '全部区域' : 'All regions')
        : _profile.preferredRegions.join(' / ');

    return Scaffold(
      isLoading: _running || _retestingIp != null,
      title: (_zh ? 'Cloudflare 测速' : 'Cloudflare speed test'),
      body: Builder(
        builder: (bodyContext) => AppBarClearance(
          child: ListView(
            padding: EdgeInsets.fromLTRB(
              16,
              bodyContext.contentTopPadding - bodyContext.appBarInset,
              16,
              24 + bodyContext.bottomInset,
            ),
            children: [
              generateSection(
                atTop: true,
                last: true,
                footer: notes.isEmpty ? null : notes.join('\n'),
                items: [
                  if (widget.plans.length > 1 && _plan != null)
                    ListItem<CfPlan>.options(
                      key: const Key('cf_speedtest_plan'),
                      title: Text(_zh ? '测速线路' : 'Test route'),
                      value: _plan!,
                      options: widget.plans,
                      textBuilder: (v) => v.name,
                      onChanged: (v) {
                        if (_running || _retestingIp != null || _plan == v) {
                          return;
                        }
                        setState(() {
                          _plan = v;
                          _screen = _defaultScreen;
                          _clearResults();
                        });
                      },
                    )
                  else if (_plan case final plan?)
                    ListItem(
                      title: Text(_zh ? '测速线路' : 'Test route'),
                      trailing: ConstrainedBox(
                        constraints: BoxConstraints(
                          maxWidth: MediaQuery.sizeOf(context).width * .5,
                        ),
                        child: Text(
                          plan.name,
                          style: AppTextStyle.subheadline.of(context),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                    ),
                  ListItem(
                    title: Text(_zh ? '高级选项' : 'Advanced options'),
                    trailing: GlyphIcon(
                      _advanced ? AppGlyphs.chevronUp : AppGlyphs.chevronDown,
                    ),
                    onTap: () => setState(() => _advanced = !_advanced),
                  ),
                ],
              ),
              const SizedBox(height: 12),
              TonalButton(
                key: const Key('cf_speedtest_start_btn'),
                size: TonalButtonSize.bar,
                glyph: AppGlyphs.bolt,
                label: _running
                    ? (_zh ? '正在测速…' : 'Testing…')
                    : (_zh ? '开始测速' : 'Start test'),
                onPressed: _running || _retestingIp != null ? null : _start,
              ),
              if (_advanced) ...[
                generateSection(
                  items: [
                    ListItem(
                      key: const Key('cf_speedtest_target_profile'),
                      title: Text(cfProfileLabel(_profile, _zh)),
                      subtitle: Text(
                        (_zh
                            ? '$regionSummary${_profile.enableCnameHybrid ? ' / ${_profile.preferredCnames.length} 个域名' : ''}'
                            : '$regionSummary${_profile.enableCnameHybrid ? ' / ${_profile.preferredCnames.length} domains' : ''}'),
                        style: AppTextStyle.caption1.of(context).toTabular,
                      ),
                    ),
                    if (both && _screen != null)
                      ListItem<bool>.options(
                        title: Text(_zh ? '测速方向' : 'Test direction'),
                        options: const [false, true],
                        value: _screen!.download,
                        textBuilder: (down) => down
                            ? (_zh ? '下行' : 'Download')
                            : (_zh ? '上行' : 'Upload'),
                        onChanged: (down) {
                          if (_running ||
                              _retestingIp != null ||
                              _screen?.download == down) {
                            return;
                          }
                          setState(() {
                            _screen = widget.screens.firstWhere(
                              (s) =>
                                  s.plan == _plan &&
                                  s.download == down &&
                                  s.protocols.single ==
                                      _screen!.protocols.single,
                            );
                            _clearResults();
                          });
                        },
                      ),
                    if (_screen == null) ...[
                      ListItem<int>.options(
                        key: const Key('cf_speedtest_sample_count'),
                        title: Text(
                          (_ipv6
                              ? (_zh ? 'IPv6 采样数量' : 'IPv6 samples')
                              : (_zh ? '/24 子网数量' : '/24 subnets')),
                        ),
                        value: _subnetLimit,
                        options: _cfSweepSubnetOptions,
                        textBuilder: (v) => switch (v) {
                          512 => (_zh ? '均衡（512）' : 'Balanced (512)'),
                          1500 => (_zh ? '深度（1500）' : 'Deep (1500)'),
                          0 => (_zh ? '全部' : 'All'),
                          _ => (_zh ? '$v 个' : '$v'),
                        },
                        onChanged: (v) {
                          if (_running) return;
                          setState(() => _subnetLimit = v);
                        },
                      ),
                      ListItem<int>.options(
                        key: const Key('cf_speedtest_concurrency'),
                        title: Text((_zh ? '并发数' : 'Parallel tests')),
                        value: _concurrency,
                        options: _cfSweepConcurrencyOptions,
                        textBuilder: (v) => '$v',
                        onChanged: (v) {
                          if (_running) return;
                          setState(() => _concurrency = v);
                        },
                      ),
                      ListItem.toggle(
                        key: const Key('cf_speedtest_download_toggle'),
                        title: Text(
                          (_zh ? '下载测试（1 MB）' : 'Download test (1 MB)'),
                        ),
                        subtitle: Text(
                          (_zh
                              ? '仅测到边缘，不经过代理主机'
                              : 'Edge only, excluding the proxy server'),
                          style: AppTextStyle.caption1.of(context),
                        ),
                        value: _enableDownloadVerify,
                        onChanged: _running
                            ? null
                            : (v) => setState(() => _enableDownloadVerify = v),
                      ),
                    ],
                  ],
                ),
                if (options.isNotEmpty) ...[
                  ListHeader(
                    title: [
                      _zh ? '初筛协议' : 'Screening protocol',
                      if (options.length == 1)
                        _zh
                            ? '订阅仅提供 ${options.keys.single.toUpperCase()}'
                            : 'Subscription offers ${options.keys.single.toUpperCase()} only',
                    ].join(' · '),
                  ),
                  SegmentedControl<String>(
                    key: const Key('cf_speedtest_protocol'),
                    segments: [
                      (
                        'auto',
                        managed
                            ? (_zh ? '网段扫描' : 'Subnet scan')
                            : (_zh ? '自动' : 'Auto'),
                      ),
                      for (final protocol in options.keys)
                        (protocol, protocol.toUpperCase()),
                    ],
                    value: _screen?.protocols.single ?? 'auto',
                    onChanged: (v) {
                      if (_running ||
                          _retestingIp != null ||
                          options[v] == _screen) {
                        return;
                      }
                      setState(() {
                        _screen = options[v];
                        _clearResults();
                      });
                    },
                  ),
                ],
                ListHeader(title: (_zh ? 'IP 版本' : 'IP version')),
                if (!widget.ipv6MasterEnabled)
                  generateSection(
                    items: [
                      ListItem(
                        key: const Key('cf_speedtest_ipv6_locked'),
                        title: Text((_zh ? '仅 IPv4' : 'IPv4 only')),
                        subtitle: Text(
                          (_zh
                              ? 'IPv6 已关闭，测速和优选仅使用 IPv4'
                              : 'IPv6 is off. Tests and selection use IPv4 only.'),
                        ),
                      ),
                    ],
                  )
                else
                  SegmentedControl<bool>(
                    key: const Key('cf_speedtest_ip_stack'),
                    segments: const [(false, 'IPv4'), (true, 'IPv6')],
                    value: _ipv6,
                    onChanged: (v) {
                      if (_running || _retestingIp != null || v == _ipv6) {
                        return;
                      }
                      setState(() {
                        _ipv6 = v;
                        _clearResults();
                      });
                    },
                  ),
              ],
              if (_running) ...[
                const SizedBox(height: 10),
                generateSection(
                  items: [
                    DecorationListItem(
                      key: const Key('cf_speedtest_progress'),
                      title: Text(
                        _stageText(),
                        style: AppTextStyle.footnote.of(context).toTabular,
                      ),
                      subtitle: Padding(
                        padding: const EdgeInsets.only(top: 6),
                        child: ClipRRect(
                          borderRadius: BorderRadius.circular(999),
                          child: LinearProgressIndicator(
                            minHeight: 4,
                            value:
                                widget.twoStageProbeRunner != null && _total > 0
                                ? (_completed / _total).clamp(0.0, 1.0)
                                : null,
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
              ],
              if (_error != null) ...[
                const SizedBox(height: 10),
                ErrorBanner(message: _error),
              ],
              if (_finished) ...[
                generateSection(
                  title: (_zh ? '测速结果' : 'Test results'),
                  items: [
                    ListItem(
                      title: Text(
                        !_results.any((item) => item.reachable)
                            ? (_zh ? '没有通过测试的地址' : 'No addresses passed')
                            : _coverage(),
                        style: AppTextStyle.subheadline.of(context).toTabular,
                      ),
                      subtitle: _scannedSubnets == 0
                          ? null
                          : Text(
                              _screen != null
                                  ? (_zh
                                        ? '已测 $_scannedSubnets 个地址'
                                        : '$_scannedSubnets addresses tested')
                                  : (_zh
                                        ? '已扫 $_scannedSubnets 个子网，TCP 可达 $_aliveTcp${_elapsedMs > 0 ? '，用时 ${(_elapsedMs / 1000).toStringAsFixed(1)} s' : ''}'
                                        : '$_scannedSubnets subnets / $_aliveTcp reachable via TCP${_elapsedMs > 0 ? ' / ${(_elapsedMs / 1000).toStringAsFixed(1)} s' : ''}'),
                              style: AppTextStyle.caption1
                                  .of(context)
                                  .toTabular,
                            ),
                    ),
                  ],
                ),
              ],
              if (_results.isNotEmpty) ...[
                generateSection(
                  title: !_finished
                      ? (_zh ? '已测结果，仅供参考' : 'Partial results • View only')
                      : (_zh
                            ? '为「${_profile.name}」固定地址'
                            : 'Pin an address for "${cfProfileLabel(_profile, false)}"'),
                  items: [
                    for (var i = 0; i < _results.length; i++)
                      Builder(
                        builder: (context) {
                          final item = _results[i];
                          final isRetesting = _retestingIp == item.ip;
                          return ListItem(
                            key: Key('cf_speedtest_result_${item.ip}'),
                            onTap:
                                _finished &&
                                    !_running &&
                                    _retestingIp == null &&
                                    item.reachable
                                ? () {
                                    if (widget.issue() case final message?) {
                                      setState(() {
                                        _finished = false;
                                        _error = message;
                                      });
                                      return;
                                    }
                                    Navigator.of(
                                      context,
                                    ).pop<CfSpeedtestPickResult>((
                                      plan: _seedPlan,
                                      profileId: _profile.id,
                                      mode: CfMode.fixed,
                                      ip: item.ip,
                                      ipv6: item.ip.contains(':'),
                                      metric: item,
                                    ));
                                  }
                                : null,
                            leading: GlyphIcon(
                              item.reachable && item.downloadStatus != 'zero'
                                  ? AppGlyphs.checkCircle
                                  : AppGlyphs.warning,
                              color:
                                  item.reachable &&
                                      item.downloadStatus != 'zero'
                                  ? colorScheme.primary
                                  : colorScheme.onSurfaceVariant,
                            ),
                            title: Text(
                              item.ip,
                              style: AppTextStyle.body.of(context).toTabular,
                            ),
                            subtitle: Text(
                              item.reachable
                                  ? _formatMetricsLine(item)
                                  : _sourceTag(item.cidr),
                              style: AppTextStyle.caption1
                                  .of(context)
                                  .toTabular,
                            ),
                            trailing: !item.reachable
                                ? Text(
                                    item.error ?? (_zh ? '不可达' : 'Unreachable'),
                                  )
                                : !_finished ||
                                      widget.twoStageProbeRunner != null
                                ? null
                                : TextButton(
                                    key: Key('cf_speedtest_retest_${item.ip}'),
                                    onPressed: _retestingIp != null || _running
                                        ? null
                                        : () => unawaited(_retestSingleIp(i)),
                                    child: Text(
                                      isRetesting
                                          ? (_zh ? '测速中' : 'Testing')
                                          : _screen != null
                                          ? (_zh ? '复测' : 'Retest')
                                          : '1 MB',
                                    ),
                                  ),
                          );
                        },
                      ),
                  ],
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}
