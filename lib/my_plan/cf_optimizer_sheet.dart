import 'dart:async';

import 'package:fl_clash/features/form/form.dart';
import 'package:fl_clash/ui/icons/icons.dart';
import 'package:fl_clash/ui/ui.dart';
import 'package:fl_clash/widgets/widgets.dart';
import 'package:flutter/widgets.dart';

import 'cf_auto_probe.dart';
import 'cf_optimizer.dart';

typedef MyPlanCfSelectionResult = ({
  CfMode mode,
  String? ip,
  String? downloadIp,
});

String cfDirectionLabel(CfPlan plan, [bool zh = true]) => plan.upload == null
    ? (zh ? '下行 CF' : 'CF download')
    : plan.download == null
    ? (zh ? '上行 CF' : 'CF upload')
    : (zh ? '双向 CF' : 'CF upload and download');

String cfModeLabel(CfMode mode, [bool zh = true]) => switch (mode) {
  CfMode.auto => (zh ? '自动优选' : 'Auto'),
  CfMode.fixed => (zh ? '固定地址' : 'Fixed IP'),
  CfMode.domain => (zh ? '跟随域名' : 'Domain'),
};

typedef MyPlanCfProbeRunner =
    Future<List<MyPlanCfProbeResult>> Function({required String sniHost});

typedef MyPlanCfTwoStageProbeRunner =
    Future<List<MyPlanCfProbeResult>> Function({
      required bool ipv6,
      required int sampleCount,
      required bool enableDownloadTest,
      required String sniHost,
      required List<String> customCidrs,
      required void Function(
        MyPlanCfProbeStage stage,
        int completed,
        int total,
        MyPlanCfProbeResult? latest,
      )
      onProgress,
    });

class MyPlanCfOptimizerSheet extends StatefulWidget {
  final CfPlan plan;
  final String? defaultRoute;
  final CfPreference? previous;
  final bool advanced;
  final bool independentAuto;
  final String? Function() issue;
  final CfCandidateHistory? history;
  final CfCandidateHistory Function()? beginProbe;
  final Future<void>? Function()? pending;
  final CfPreference? Function()? currentPreference;
  final List<String> customCidrs;
  final MyPlanCfProbeRunner? probeRunner;
  final MyPlanCfTwoStageProbeRunner? twoStageProbeRunner;

  const MyPlanCfOptimizerSheet({
    super.key,
    required this.plan,
    this.defaultRoute,
    required this.issue,
    this.previous,
    this.advanced = false,
    this.independentAuto = false,
    this.history,
    this.beginProbe,
    this.pending,
    this.currentPreference,
    this.customCidrs = const [],
    this.probeRunner,
    this.twoStageProbeRunner,
  });

  @override
  State<MyPlanCfOptimizerSheet> createState() => _MyPlanCfOptimizerSheetState();
}

class _MyPlanCfOptimizerSheetState extends State<MyPlanCfOptimizerSheet> {
  bool get _zh => Localizations.localeOf(context).languageCode == 'zh';

  late final TextEditingController _customIpController;
  late final TextEditingController _downloadController;
  late CfMode _mode;
  late bool _independent;
  late bool _independentAuto;
  String? get _currentIp =>
      widget.previous?.upload ?? widget.previous?.download;
  bool get _canSplit =>
      widget.plan.separateAddresses &&
      widget.plan.upload != null &&
      widget.plan.download != null;
  List<MyPlanCfProbeResult> _results = const [];
  final _completed = <(CfProbeDirection, String), MyPlanCfProbeResult>{};
  CfProbeDirection _direction = CfProbeDirection.shared;
  bool _interrupted = false;
  bool _ipv6 = false;
  int _sampleCount = defaultCloudflareSampleCount;
  bool _enableDownloadTest = false;
  bool _advanced = false;
  bool _probing = false;
  MyPlanCfProbeStage? _probeStage;
  int _progressCompleted = 0;
  int _progressTotal = 0;
  String? _probeError;
  String? _customIpError;

  @override
  void initState() {
    super.initState();
    _mode = widget.previous?.mode ?? CfMode.auto;
    _independentAuto = _canSplit && widget.independentAuto;
    _independent =
        _canSplit && widget.previous?.upload != widget.previous?.download;
    _customIpController = TextEditingController(text: _currentIp ?? '');
    _downloadController = TextEditingController(
      text: widget.previous?.download ?? '',
    );
  }

  @override
  void dispose() {
    _customIpController.dispose();
    _downloadController.dispose();
    super.dispose();
  }

  String _progressLineText() {
    if (_probeStage == MyPlanCfProbeStage.bandwidth) {
      final total = _progressTotal > 0
          ? _progressTotal
          : defaultCloudflareDownloadTopCount;
      return (_zh
          ? '吞吐校验 $_progressCompleted/$total'
          : 'Throughput $_progressCompleted/$total');
    }
    final total = _progressTotal > 0 ? _progressTotal : _sampleCount;
    return (_zh
        ? '延迟筛查 $_progressCompleted/$total'
        : 'Latency $_progressCompleted/$total');
  }

  void _handleStageProgress(
    MyPlanCfProbeStage stage,
    int completed,
    int total,
    MyPlanCfProbeResult? latest,
  ) {
    if (!mounted) {
      return;
    }
    if (latest != null) _completed[(_direction, latest.ip)] = latest;
    setState(() {
      _probeStage = stage;
      _progressCompleted = completed;
      _progressTotal = total;
    });
  }

  Future<void> _runProbe() async {
    if (_probing) return;
    final history = widget.beginProbe?.call() ?? widget.history;
    if (widget.issue() case final message?) {
      setState(() {
        _interrupted = true;
        _probeError = message;
      });
      return;
    }
    setState(() {
      _advanced = false;
      _probing = true;
      _completed.clear();
      _results = const [];
      _interrupted = false;
      _probeStage = MyPlanCfProbeStage.latency;
      _progressCompleted = 0;
      _progressTotal = _sampleCount;
      _probeError = null;
    });
    var results = const <MyPlanCfProbeResult>[];
    var first = true;
    Future<bool> current() async {
      if (!mounted) return false;
      if (widget.pending?.call() case final wait?) await wait;
      return mounted && widget.issue() == null;
    }

    Future<String?> pick(
      Set<CfTarget> targets,
      String? existing,
      CfProbeDirection direction,
    ) async {
      if (!await current()) throw const FormatException('测速已停止');
      _direction = direction;
      final sni = targets.first.sni;
      // The manual download allowance is shared across both directions.
      final download = first && _mode != CfMode.domain && _enableDownloadTest;
      first = false;
      if (widget.twoStageProbeRunner != null) {
        results = await widget.twoStageProbeRunner!(
          ipv6: _ipv6,
          sampleCount: _sampleCount,
          enableDownloadTest: download,
          sniHost: sni,
          customCidrs: widget.customCidrs,
          onProgress: _handleStageProgress,
        );
      } else if (widget.probeRunner != null) {
        results = await widget.probeRunner!(sniHost: sni);
      } else {
        results = await runCloudflareTwoStageProbe(
          candidates: (history ?? CfCandidateHistory()).sample(
            plan: widget.plan,
            direction: direction,
            ipv6: _ipv6,
            count: _sampleCount,
            current: existing,
            customCidrs: widget.customCidrs,
          ),
          bandwidthProbeFn: (ip, host, timeout, limit) async {
            if (!await current()) throw const FormatException('测速已停止');
            return defaultCloudflareBandwidthProbe(ip, host, timeout, limit);
          },
          probeFn: cfTargetProbe(targets, current),
          sniHost: sni,
          enableDownloadTest: download,
          onStageProgress: _handleStageProgress,
        );
      }
      for (final result in results) {
        _completed[(direction, result.ip)] = result;
      }
      if (!await current()) throw const FormatException('测速已停止');
      history?.remember(widget.plan, direction, _ipv6, results);
      // A responsive edge can still be unusable through the tunnel. The
      // current address is a control in the following proxy comparison.
      if (_mode == CfMode.auto && existing != null) {
        final alternative = results
            .where((r) => r.stable && r.ip != existing)
            .firstOrNull;
        if (alternative != null) return alternative.ip;
      }
      return selectAutomaticCfIp(results, current: existing);
    }

    try {
      final pair = await chooseAutomaticCfPair(
        plan: widget.plan,
        previous: widget.currentPreference == null
            ? widget.previous
            : widget.currentPreference!(),
        independent: _mode == CfMode.auto && _independentAuto,
        pick: pick,
      );
      if (!await current()) throw const FormatException('测速已停止');
      if (!mounted) return;
      if (_mode == CfMode.auto && pair != null) {
        Navigator.of(context).pop<MyPlanCfSelectionResult>((
          mode: CfMode.auto,
          ip: pair.ip,
          downloadIp: pair.downloadIp,
        ));
        return;
      }
      setState(() {
        if (_mode == CfMode.auto) {
          _probeError = (_zh
              ? '没有地址通过全部测试，已保留原配置'
              : 'No address passed all checks. Settings unchanged.');
        }
        _results = results;
        _probing = false;
        _probeStage = null;
      });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _interrupted = true;
        _probeError =
            widget.issue() ??
            (_zh
                ? '测速中断，请检查网络后重试'
                : 'Test interrupted. Check your connection and retry.');
        _results = _completed.values.toList();
        _probing = false;
        _probeStage = null;
      });
    }
  }

  void _applyCustomIp() {
    final raw = _customIpController.text.trim();
    final download = _independent ? _downloadController.text.trim() : null;
    final error =
        validateCustomCfIp(raw, isZh: _zh) ??
        (download == null ? null : validateCustomCfIp(download, isZh: _zh));
    if (error != null) {
      setState(() {
        _customIpError = error;
      });
      return;
    }
    setState(() {
      _customIpError = null;
    });
    Navigator.of(context).pop<MyPlanCfSelectionResult>((
      mode: CfMode.fixed,
      ip: raw,
      downloadIp: download,
    ));
  }

  void _resetSelection() {
    Navigator.of(context).pop<MyPlanCfSelectionResult>((
      mode: CfMode.domain,
      ip: null,
      downloadIp: null,
    ));
  }

  void _selectResult(MyPlanCfProbeResult item) {
    if (!item.reachable || _interrupted) return;
    if (widget.issue() case final message?) {
      setState(() {
        _probeError = message;
        _interrupted = true;
      });
      return;
    }
    Navigator.of(context).pop<MyPlanCfSelectionResult>((
      mode: CfMode.fixed,
      ip: item.ip,
      downloadIp: null,
    ));
  }

  String _resultMetricsSubtitle(MyPlanCfProbeResult item) {
    if (!item.reachable) {
      return item.cidr;
    }
    final parts = <String>[
      item.cidr,
      (_zh
          ? '探测成功 ${item.successCount}/${item.probeCount}'
          : 'Passed ${item.successCount}/${item.probeCount}'),
    ];
    final mbps = item.downloadMBps;
    if (mbps != null) {
      parts.add('${_zh ? '边缘' : 'Edge'} ${mbps.toStringAsFixed(1)} MB/s');
    }
    return parts.join(' | ');
  }

  @override
  Widget build(BuildContext context) {
    final colorScheme = context.colorScheme;
    final currentIp = _currentIp;
    final plan = widget.plan;
    final current =
        _canSplit && widget.previous?.upload != widget.previous?.download
        ? '${widget.previous?.upload} / ${widget.previous?.download}'
        : currentIp;
    return Scaffold(
      isLoading: _probing,
      title: (_zh ? 'Cloudflare IP 优选' : 'Cloudflare IP selection'),
      body: Builder(
        builder: (bodyContext) {
          return ListView(
            padding: EdgeInsets.fromLTRB(
              16,
              bodyContext.contentTopPadding,
              16,
              24 + bodyContext.bottomInset,
            ),
            children: [
              generateSection(
                atTop: true,
                footer: _zh
                    ? '切换地址可能中断现有连接。'
                    : 'Changing addresses may interrupt active connections.',
                items: [
                  ListItem(
                    title: Text(_zh ? '优选线路' : 'Route'),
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
                    subtitle: current == null
                        ? null
                        : Text(
                            current,
                            style: AppTextStyle.footnote.of(context).toTabular,
                          ),
                  ),
                  if (widget.defaultRoute case final route?
                      when route != plan.name)
                    ListItem(
                      title: Text(_zh ? '当前使用' : 'In use'),
                      trailing: ConstrainedBox(
                        constraints: BoxConstraints(
                          maxWidth: MediaQuery.sizeOf(context).width * .5,
                        ),
                        child: Text(
                          route,
                          style: AppTextStyle.subheadline.of(context),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                    ),
                ],
              ),
              ListHeader(title: (_zh ? '优选方式' : 'Selection mode')),
              SegmentedControl<CfMode>(
                segments: [
                  for (final mode in CfMode.values)
                    (mode, cfModeLabel(mode, _zh)),
                ],
                value: _mode,
                onChanged: (value) {
                  if (_probing) return;
                  setState(() {
                    _mode = value;
                    _results = const [];
                    _probeError = null;
                  });
                },
              ),
              const SizedBox(height: 12),
              if (_mode == CfMode.domain)
                TonalButton(
                  key: const Key('cf_reset_btn'),
                  size: TonalButtonSize.bar,
                  label: (_zh ? '使用订阅域名' : 'Use subscription domain'),
                  onPressed: _probing ? null : _resetSelection,
                ),
              if (_mode != CfMode.domain) ...[
                generateSection(
                  atTop: true,
                  last: true,
                  footer: _enableDownloadTest
                      ? (_zh
                            ? '仅测试前三名，最多下载 3 MiB。'
                            : 'Tests the top three only. Downloads up to 3 MiB total.')
                      : null,
                  items: [
                    ListItem(
                      title: Text(_zh ? '高级选项' : 'Advanced options'),
                      trailing: GlyphIcon(
                        _advanced ? AppGlyphs.chevronUp : AppGlyphs.chevronDown,
                      ),
                      onTap: () => setState(() => _advanced = !_advanced),
                    ),
                  ],
                ),
                if (_advanced) ...[
                  ListHeader(title: (_zh ? 'IP 版本' : 'IP version')),
                  SegmentedControl<bool>(
                    key: const Key('cf_ip_stack_segment'),
                    segments: const [(false, 'IPv4'), (true, 'IPv6')],
                    value: _ipv6,
                    onChanged: (value) {
                      if (_probing) {
                        return;
                      }
                      setState(() => _ipv6 = value);
                    },
                  ),
                  const SizedBox(height: 12),
                  generateSection(
                    last: true,
                    items: [
                      ListItem(title: Text(cfDirectionLabel(plan, _zh))),
                      if (widget.advanced)
                        for (final target in {?plan.upload, ?plan.download})
                          ListItem(
                            title: Text(
                              '${target.host}:${target.port}',
                              style: AppTextStyle.body.of(context).toTabular,
                            ),
                          ),
                      if (_mode == CfMode.auto &&
                          _canSplit &&
                          (widget.advanced || _independentAuto))
                        ListItem.toggle(
                          title: Text(
                            (_zh
                                ? '上下行分别测速'
                                : 'Test upload and download separately'),
                          ),
                          value: _independentAuto,
                          onChanged: _probing
                              ? null
                              : (value) =>
                                    setState(() => _independentAuto = value),
                        ),
                      ListItem<int>.options(
                        key: const Key('cf_sample_count_selector'),
                        title: Text((_zh ? '测速范围' : 'Sample size')),
                        value: _sampleCount,
                        options: _probing
                            ? [_sampleCount]
                            : cloudflareSampleCountOptions,
                        textBuilder: (val) => switch (val) {
                          24 => (_zh ? '快速（24 个）' : 'Quick (24)'),
                          48 => (_zh ? '标准（48 个）' : 'Standard (48)'),
                          96 => (_zh ? '深度（96 个）' : 'Deep (96)'),
                          _ => (_zh ? '$val 个' : '$val'),
                        },
                        onChanged: (val) {
                          if (_probing) {
                            return;
                          }
                          setState(() => _sampleCount = val);
                        },
                      ),
                      ListItem.toggle(
                        key: const Key('cf_download_test_switch'),
                        title: Text((_zh ? '下载测速' : 'Download test')),
                        subtitle: Text(
                          _zh
                              ? '仅测到边缘，不经过代理主机'
                              : 'Edge only, excluding the proxy server',
                        ),
                        value: _enableDownloadTest,
                        onChanged: _probing
                            ? null
                            : (val) =>
                                  setState(() => _enableDownloadTest = val),
                      ),
                    ],
                  ),
                ],
              ],
              const SizedBox(height: 12),
              TonalButton(
                key: const Key('cf_probe_start_btn'),
                size: TonalButtonSize.bar,
                glyph: AppGlyphs.bolt,
                label: _probing
                    ? (_zh ? '正在测速…' : 'Testing…')
                    : _mode == CfMode.auto
                    ? (_zh ? '测速并优选' : 'Test and select')
                    : (_zh ? '开始测速' : 'Start test'),
                onPressed: _probing ? null : _runProbe,
              ),
              if (_probing) ...[
                const SizedBox(height: 10),
                generateSection(
                  items: [
                    DecorationListItem(
                      key: const Key('cf_probe_progress'),
                      title: Text(
                        _progressLineText(),
                        style: AppTextStyle.footnote.of(context).toTabular,
                      ),
                      subtitle: Padding(
                        padding: const EdgeInsets.only(top: 6),
                        child: ClipRRect(
                          borderRadius: BorderRadius.circular(999),
                          child: LinearProgressIndicator(
                            minHeight: 4,
                            value: _progressTotal > 0
                                ? (_progressCompleted / _progressTotal).clamp(
                                    0.0,
                                    1.0,
                                  )
                                : null,
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
              ],
              if (_probeError != null) ...[
                const SizedBox(height: 10),
                ErrorBanner(message: _probeError),
              ],
              if (_results.isNotEmpty) ...[
                const SizedBox(height: 14),
                generateSection(
                  title: _interrupted
                      ? (_zh
                            ? '已测 ${_results.length} 个，仅供参考'
                            : '${_results.length} tested. Results are estimates.')
                      : _mode == CfMode.fixed && !_independent
                      ? (_zh ? '选择固定地址' : 'Choose a fixed address')
                      : (_zh ? '测速结果' : 'Test results'),
                  items: [
                    for (final item in _results)
                      ListItem(
                        key: _interrupted ? null : Key('cf_result_${item.ip}'),
                        onTap:
                            _mode == CfMode.fixed &&
                                !_interrupted &&
                                item.reachable &&
                                !_independent
                            ? () => _selectResult(item)
                            : null,
                        leading: GlyphIcon(
                          item.reachable
                              ? AppGlyphs.checkCircle
                              : AppGlyphs.warning,
                          color: item.reachable
                              ? colorScheme.primary
                              : colorScheme.onSurfaceVariant,
                        ),
                        title: Text(
                          item.ip,
                          style: AppTextStyle.body.of(context).toTabular,
                        ),
                        subtitle: Text(
                          _resultMetricsSubtitle(item),
                          style: AppTextStyle.caption1.of(context).toTabular,
                        ),
                        trailing: Text(
                          item.reachable
                              ? '${item.effectiveRttMs} ms'
                              : (item.error ?? (_zh ? '不可达' : 'Unreachable')),
                          style: AppTextStyle.subheadline
                              .of(context)
                              .toTabular
                              .copyWith(
                                color: item.reachable
                                    ? (currentIp == item.ip
                                          ? colorScheme.primary
                                          : colorScheme.onSurface)
                                    : colorScheme.onSurfaceVariant,
                              ),
                        ),
                      ),
                  ],
                ),
              ],
              if (_mode == CfMode.fixed) ...[
                generateSection(
                  title: (_zh ? '手动设置' : 'Manual setup'),
                  items: [
                    if (_canSplit && (widget.advanced || _independent))
                      ListItem.toggle(
                        title: Text(
                          (_zh
                              ? '独立设置上下行'
                              : 'Separate upload and download IPs'),
                        ),
                        value: _independent,
                        onChanged: _probing
                            ? null
                            : (value) => setState(() => _independent = value),
                      ),
                    FormRow(
                      title: _independent
                          ? (_zh ? '上行 IP' : 'Upload IP')
                          : (_zh ? '固定 IP' : 'Fixed IP'),
                      invalid: _customIpError != null,
                      trailing: FormRowTextField(
                        key: const Key('cf_custom_ip_field'),
                        controller: _customIpController,
                        hintText: 'IPv4 / IPv6',
                        keyboardType: TextInputType.url,
                        autocorrect: false,
                      ),
                    ),
                    if (_independent)
                      FormRow(
                        title: (_zh ? '下行 IP' : 'Download IP'),
                        trailing: FormRowTextField(
                          controller: _downloadController,
                          hintText: 'IPv4 / IPv6',
                          keyboardType: TextInputType.url,
                          autocorrect: false,
                        ),
                      ),
                  ],
                ),
                if (_customIpError != null)
                  ErrorBanner(message: _customIpError),
                const SizedBox(height: 12),
                TonalButton(
                  key: const Key('cf_custom_ip_apply_btn'),
                  size: TonalButtonSize.bar,
                  label: (_zh ? '固定地址' : 'Set fixed IP'),
                  onPressed: _probing ? null : _applyCustomIp,
                ),
              ],
            ],
          );
        },
      ),
    );
  }
}
