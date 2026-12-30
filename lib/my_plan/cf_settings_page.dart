import 'dart:async';

import 'package:fl_clash/core/controller.dart';
import 'package:fl_clash/features/form/form.dart';
import 'package:fl_clash/ui/icons/icons.dart';
import 'package:fl_clash/ui/ui.dart';
import 'package:fl_clash/widgets/widgets.dart';
import 'package:flutter/widgets.dart';

import 'cf_auto_probe.dart';
import 'cf_screen.dart';
import 'cf_snapshot.dart';
import 'cf_optimizer.dart';
import 'cf_settings.dart';
import 'cf_speedtest_page.dart';

class MyPlanCfSettingsPage extends StatefulWidget {
  final int profileId;
  final List<CfPlan> plans;
  final List<CfScreen> screens;
  final CfSnapshot? snapshot;
  final String? defaultRoute;
  final CfOptimizerSettings initialSettings;
  final bool ipv6MasterEnabled;
  final bool advanced;
  final CfPreference? Function(CfPlan plan) choiceFor;
  final CfCandidateHistory? history;
  final CfManualRound Function()? beginRound;
  final List<String> customCidrs;
  final String? Function() issue;
  final ValueChanged<CfOptimizerSettings> onSettingsChanged;
  final Future<CfApplyResult> Function(CfTransport previous, CfTransport next)?
  onChangeTransport;
  final Widget? transportStatus;
  final Future<void> Function(
    CfPlan plan,
    CfMode mode,
    String? ip,
    String? downloadIp,
  )
  onApplyPlanSelection;
  final Future<void> Function(
    CfOptimizerSettings nextSettings, {
    String? bannerText,
  })?
  onApplyOptimizerSettings;
  final Future<void> Function(CfPlan plan) onOpenPlanSheet;

  const MyPlanCfSettingsPage({
    super.key,
    required this.profileId,
    required this.plans,
    this.screens = const [],
    this.snapshot,
    this.defaultRoute,
    required this.initialSettings,
    this.ipv6MasterEnabled = true,
    this.advanced = false,
    required this.choiceFor,
    this.history,
    this.beginRound,
    required this.customCidrs,
    required this.issue,
    required this.onSettingsChanged,
    this.onChangeTransport,
    this.transportStatus,
    required this.onApplyPlanSelection,
    this.onApplyOptimizerSettings,
    required this.onOpenPlanSheet,
  });

  @override
  State<MyPlanCfSettingsPage> createState() => _MyPlanCfSettingsPageState();
}

class _MyPlanCfSettingsPageState extends State<MyPlanCfSettingsPage> {
  bool get _zh => Localizations.localeOf(context).languageCode == 'zh';

  late CfOptimizerSettings _settings;
  late TextEditingController _cnamesController;
  late TextEditingController _downloadHostController;
  late TextEditingController _downloadPathController;
  final TextEditingController _newProfileNameController =
      TextEditingController();
  final TextEditingController _fixedIpController = TextEditingController();
  bool _editingCnames = false;
  bool _editingDownload = false;
  bool _addingProfile = false;
  bool _showHostOverrides = false;
  String? _editingFixedNodeId;
  String? _fixedError;
  bool _auxiliaryTesting = false;
  bool _changingTransport = false;
  String? _statusMessage;

  CfProfile get _active => _settings.activeProfile;
  String? get _preferredPin =>
      _active.pinnedIpv4 ??
      (widget.ipv6MasterEnabled ? _active.pinnedIpv6 : null);

  @override
  void initState() {
    super.initState();
    _settings = widget.initialSettings;
    _cnamesController = TextEditingController(
      text: _active.preferredCnames.join(', '),
    );
    _downloadHostController = TextEditingController(
      text: _settings.downloadTestHost,
    );
    _downloadPathController = TextEditingController(
      text: _settings.downloadTestPath,
    );
  }

  @override
  void dispose() {
    _cnamesController.dispose();
    _downloadHostController.dispose();
    _downloadPathController.dispose();
    _newProfileNameController.dispose();
    _fixedIpController.dispose();
    super.dispose();
  }

  void _syncControllersForActive() {
    _cnamesController.text = _active.preferredCnames.join(', ');
  }

  void _update(
    CfOptimizerSettings next, {
    bool applyLive = false,
    String? banner,
  }) {
    setState(() {
      _settings = next;
      _statusMessage = null;
    });
    _syncControllersForActive();
    if (applyLive && widget.onApplyOptimizerSettings != null) {
      unawaited(widget.onApplyOptimizerSettings!(next, bannerText: banner));
    } else {
      widget.onSettingsChanged(next);
    }
  }

  Future<void> _changeTransport(CfTransport next) async {
    if (_changingTransport || next == _settings.transport) return;
    setState(() {
      _changingTransport = true;
      _statusMessage = null;
    });
    final result = await widget.onChangeTransport!(_settings.transport, next);
    if (!mounted) return;
    setState(() {
      _changingTransport = false;
      if (result == CfApplyResult.applied || result == CfApplyResult.unknown) {
        _settings = _settings.copyWith(transport: next);
      }
      _statusMessage = switch (result) {
        CfApplyResult.applied => null,
        CfApplyResult.restored =>
          _zh ? '切换失败，已恢复原协议' : 'Switch failed. Previous transport restored.',
        CfApplyResult.restoreFailed =>
          _zh
              ? '原协议未确认恢复，请重新应用订阅'
              : 'Restore unconfirmed. Reapply the subscription.',
        CfApplyResult.unknown =>
          _zh ? '偏好已保存，尚未确认应用' : 'Preference saved. Application unconfirmed.',
        _ => _zh ? '配置已变化，请重新打开优选' : 'Settings changed. Reopen IP selection.',
      };
    });
  }

  Future<void> _openSpeedtest() async {
    CfManualRound? round;
    final picked = await showSheet<CfSpeedtestPickResult>(
      context: context,
      builder: (_) => MyPlanCfSpeedtestPage(
        plans: widget.plans,
        screens: widget.screens,
        snapshot: widget.snapshot,
        initialPlan: widget.plans
            .where((p) => p.name == widget.defaultRoute)
            .firstOrNull,
        defaultRoute: widget.defaultRoute,
        targetProfile: _active,
        settings: widget.onChangeTransport == null || !widget.advanced
            ? _settings.copyWith(transport: CfTransport.preferH3)
            : _settings,
        ipv6MasterEnabled: widget.ipv6MasterEnabled,
        history: widget.history,
        customCidrs: widget.customCidrs,
        beginProbe: () {
          round = widget.beginRound?.call();
          return round?.history ?? widget.history;
        },
        issue: () => (round?.issue ?? widget.issue)(),
        pending: () => round?.pending(),
      ),
    );
    if (picked == null || !mounted) return;
    if ((round?.issue ?? widget.issue)() case final message?) {
      setState(() => _statusMessage = message);
      return;
    }
    final metric = picked.metric;
    final isV6 = picked.ip.contains(':');
    final updatedProfile = _active
        .copyWith(clearMetrics: true)
        .copyWith(
          pinnedIpv4: isV6 ? null : picked.ip,
          pinnedIpv6: isV6 ? picked.ip : null,
          lastColo: metric?.colo,
          lastRegion: metric?.region,
          lastTtfbMs: metric?.effectiveRttMs,
          lastJitterMs: metric?.jitterMs,
          lastLossRate: metric?.lossRate,
          lastH3Ok: metric?.h3Ok,
          lastDownloadMbps: metric?.downloadMbps,
        );
    final nextSettings = _settings.upsertProfile(updatedProfile);
    if (widget.onApplyOptimizerSettings != null) {
      setState(() => _settings = nextSettings);
      await widget.onApplyOptimizerSettings!(
        nextSettings,
        bannerText: isV6 && updatedProfile.pinnedIpv4 != null
            ? (_zh ? '已保存 IPv6，仍优先使用 IPv4' : 'IPv6 saved. IPv4 has priority.')
            : (_zh
                  ? '已保存固定地址 ${picked.ip}'
                  : 'Saved fixed address ${picked.ip}'),
      );
    } else {
      _update(nextSettings);
      if (picked.plan != null) {
        await widget.onApplyPlanSelection(
          picked.plan!,
          picked.mode,
          picked.ip,
          null,
        );
      }
    }
    if (mounted) setState(() {});
  }

  Future<void> _runAuxiliaryDownloadCheck() async {
    if (_auxiliaryTesting) return;
    final ip = _preferredPin;
    final profileId = _active.id;
    final round = widget.beginRound?.call();
    if ((round?.issue ?? widget.issue)() case final message?) {
      setState(() => _statusMessage = message);
      return;
    }
    if (ip == null) return;
    final seed = widget.plans.isNotEmpty ? widget.plans.first : null;
    final target = seed?.upload ?? seed?.download;
    final sni = target?.sni ?? defaultCfDownloadTestHost;
    final host = target?.host ?? sni;
    final port = target?.port ?? 443;
    setState(() {
      _auxiliaryTesting = true;
      _statusMessage = null;
    });
    try {
      final raw = await coreController.cfSweep(
        ipv6: ip.contains(':'),
        concurrency: 16,
        maxSubnets: 1,
        singleIp: ip,
        sni: sni,
        host: host,
        port: port,
        preferredCnames: const [],
        customCidrs: const [],
        preferredRegions: _active.preferredRegions,
        excludeIps: const [],
        enableDownload: true,
        enableH3Probe: true,
        downloadHost: _settings.downloadTestHost,
        downloadPath: _settings.downloadTestPath,
        downloadMaxBytes: cloudflareBandwidthCapBytes,
        minMbps: 0,
        targetPerRegion: 1,
        earlyExitOnCname: false,
      );
      final rawList = (raw['results'] as List?) ?? const [];
      if (!mounted || _active.id != profileId || _preferredPin != ip) return;
      if ((round?.issue ?? widget.issue)() case final message?) {
        setState(() => _statusMessage = message);
        return;
      }
      if (rawList.isNotEmpty && rawList.first is Map) {
        final item = rawList.first as Map;
        if (seed != null) {
          (round?.history ?? widget.history)?.downloads.manual(
            seed,
            _settings,
            item,
            download: seed.upload == null,
          );
        }
        final ttfb =
            (item['ttfbMs'] as num?)?.toInt() ??
            (item['httpsMs'] as num?)?.toInt();
        final jitter = (item['jitterMs'] as num?)?.toInt();
        final loss = (item['lossRate'] as num?)?.toDouble();
        final h3 =
            item['h3Ok'] as bool? ?? (item['h3Failure'] != null ? false : null);
        final mbps = (item['downloadMbps'] as num?)?.toDouble();
        final colo = (item['colo'] as String?)?.trim();
        final updated = _active
            .copyWith(clearMetrics: true)
            .copyWith(
              lastColo: (colo != null && colo.isNotEmpty) ? colo : null,
              lastRegion: (colo != null && colo.isNotEmpty)
                  ? cfRegionForColo(colo)
                  : null,
              lastTtfbMs: ttfb,
              lastJitterMs: jitter,
              lastLossRate: loss,
              lastH3Ok: h3,
              lastDownloadMbps: (mbps != null && mbps > 0) ? mbps : null,
            );
        _update(_settings.upsertProfile(updated));
        setState(() {
          _statusMessage = [
            if (item['actualProtocol'] == 'h2') 'H2 ${colo ?? ''}',
            if (h3 == true) 'H3 ${item['h3Colo'] ?? ''}',
            if (h3 == false) _zh ? 'H3 未通过' : 'H3 failed',
            if (ttfb != null) 'TTFB $ttfb ms',
            if (loss != null)
              _zh
                  ? '请求失败 ${(loss * 100).round()}%'
                  : 'Failed ${(loss * 100).round()}%',
            if (mbps != null && mbps > 0) '${mbps.toStringAsFixed(1)} Mbps',
          ].join(' · ');
        });
      } else {
        setState(
          () => _statusMessage = (_zh
              ? '未取得有效响应，请重新测速'
              : 'No valid response. Run the test again.'),
        );
      }
    } catch (_) {
      if (mounted) {
        setState(
          () => _statusMessage = (_zh
              ? '复测失败，请稍后重试'
              : 'Retest failed. Try again later.'),
        );
      }
    } finally {
      if (mounted) setState(() => _auxiliaryTesting = false);
    }
  }

  String _pinSummary(String? v4, String? v6) {
    if (v4 == null && v6 == null) {
      return _zh ? '从订阅原域名开始' : 'Using subscription domain';
    }
    return [
      if (v4 != null) 'IPv4 $v4',
      if (v6 != null)
        [
          'IPv6 $v6',
          if (!widget.ipv6MasterEnabled)
            _zh ? '已关闭' : 'Off'
          else if (v4 != null)
            _zh ? '已保留' : 'Saved',
        ].join(' · '),
    ].join('\n');
  }

  void _clearPin(bool v6, {String? nodeId}) {
    if (nodeId != null) {
      final current = _settings.nodeOverrides[nodeId]!;
      final v4 = v6 ? current.fixedIpv4 : null;
      final remainingV6 = v6 ? null : current.fixedIpv6;
      setState(() => _editingFixedNodeId = null);
      _update(
        _settings.withNodeOverride(
          nodeId,
          v4 == null && remainingV6 == null
              ? const CfNodeOverride()
              : CfNodeOverride(
                  mode: CfNodeOverrideMode.fixed,
                  fixedIpv4: v4,
                  fixedIpv6: remainingV6,
                ),
        ),
        applyLive: true,
      );
      return;
    }
    _update(
      _settings.upsertProfile(
        _active.copyWith(
          clearPinnedIpv4: !v6,
          clearPinnedIpv6: v6,
          clearMetrics: true,
        ),
      ),
      applyLive: true,
    );
  }

  ListItem _clearRow(bool v6, {String? nodeId}) {
    final family = v6 ? 'IPv6' : 'IPv4';
    return ListItem(
      key: Key('cf_clear_${nodeId ?? 'profile'}_$family'),
      title: Text(_zh ? '清除固定 $family' : 'Clear fixed $family'),
      onTap: () => _clearPin(v6, nodeId: nodeId),
    );
  }

  ListItem _planSelection(CfPlan plan, CfNodeOverride? override) {
    final profile = override?.mode == CfNodeOverrideMode.profile
        ? _settings.profileById(override?.profileId) ?? _active
        : _active;
    final locked =
        override?.mode == CfNodeOverrideMode.domain ||
        override?.mode == CfNodeOverrideMode.fixed ||
        profile.hasPinnedIp;
    final choice = widget.choiceFor(plan);
    final mode = switch (choice?.mode) {
      CfMode.fixed => _zh ? '固定地址' : 'Fixed address',
      CfMode.domain => _zh ? '原域名' : 'Original domain',
      _ => _zh ? '自动优选' : 'Automatic selection',
    };
    return ListItem(
      key: Key('cf_plan_selection_${plan.plan}'),
      title: Text(plan.name),
      subtitle: Text(
        locked
            ? (_zh ? '请先解除主机或方案指定' : 'Clear the host or profile override first')
            : mode,
      ),
      trailing: locked ? null : const GlyphIcon(AppGlyphs.chevronForward),
      onTap: locked
          ? null
          : () async {
              await widget.onOpenPlanSheet(plan);
              if (mounted) setState(() {});
            },
    );
  }

  List<Widget> _hostRows(CfHostGroup host, List<CfProfile> profiles) {
    final nodeId = host.nodeId;
    final ov = _settings.nodeOverrides[nodeId];
    final current = switch (ov?.mode) {
      CfNodeOverrideMode.domain => '__domain__',
      CfNodeOverrideMode.fixed => '__fixed__',
      CfNodeOverrideMode.profile => 'profile:${ov?.profileId ?? _active.id}',
      _ => '__default__',
    };
    final subtitle = switch (ov?.mode) {
      CfNodeOverrideMode.domain => _zh ? '不自动优选' : 'Auto selection off',
      CfNodeOverrideMode.fixed => _pinSummary(ov?.fixedIpv4, ov?.fixedIpv6),
      CfNodeOverrideMode.profile =>
        _settings.profileById(ov?.profileId)?.name ?? _active.name,
      _ => cfProfileLabel(_active, _zh),
    };
    void save(CfNodeOverride next, {String? banner}) {
      _editingFixedNodeId = null;
      _fixedError = null;
      _update(
        _settings.withNodeOverride(nodeId, next),
        applyLive: true,
        banner: banner,
      );
    }

    return [
      ListItem<String>.options(
        key: Key('cf_host_override_$nodeId'),
        title: Text(host.displayName),
        subtitle: Text(
          _zh
              ? '$subtitle / ${host.plans.length} 条 CF 线路'
              : '$subtitle / ${host.plans.length} CF routes',
          style: AppTextStyle.caption1.of(context).toTabular,
        ),
        value: current,
        options: [
          '__default__',
          for (final p in profiles)
            if (p.id != _active.id || current == 'profile:${p.id}')
              'profile:${p.id}',
          '__fixed__',
          '__domain__',
        ],
        textBuilder: (opt) => switch (opt) {
          '__default__' => _zh ? '跟随默认' : 'Use default',
          '__domain__' => _zh ? '原域名' : 'Original domain',
          '__fixed__' => _zh ? '固定 IP' : 'Fixed IP',
          _ => _settings.profileById(opt.substring(8))?.name ?? _active.name,
        },
        onChanged: (opt) {
          if (opt == '__fixed__') {
            _fixedIpController.text = ov?.fixedIpv4 ?? ov?.fixedIpv6 ?? '';
            setState(() {
              _fixedError = null;
              _editingFixedNodeId = nodeId;
            });
            return;
          }
          save(switch (opt) {
            '__default__' => const CfNodeOverride(),
            '__domain__' => const CfNodeOverride(
              mode: CfNodeOverrideMode.domain,
            ),
            _ => CfNodeOverride(
              mode: CfNodeOverrideMode.profile,
              profileId: opt.substring(8),
            ),
          });
        },
      ),
      if (ov?.mode == CfNodeOverrideMode.fixed) ...[
        if (ov?.fixedIpv4 != null) _clearRow(false, nodeId: nodeId),
        if (ov?.fixedIpv6 != null) _clearRow(true, nodeId: nodeId),
      ],
      if (_editingFixedNodeId == nodeId) ...[
        FormRow(
          title: _zh ? '固定 IP' : 'Fixed IP',
          trailing: FormRowTextField(
            key: Key('cf_host_fixed_field_$nodeId'),
            controller: _fixedIpController,
            hintText: _zh ? '输入 IPv4 或 IPv6' : 'IPv4 or IPv6',
            autocorrect: false,
            enableSuggestions: false,
          ),
        ),
        ListItem(
          key: Key('cf_host_fixed_save_$nodeId'),
          title: Text(_zh ? '保存固定 IP' : 'Save fixed IP'),
          subtitle: _fixedError == null
              ? null
              : Text(
                  _fixedError!,
                  style: AppTextStyle.caption1
                      .of(context)
                      .copyWith(color: context.colorScheme.error),
                ),
          onTap: () {
            final ip = _fixedIpController.text.trim();
            final error = validateCustomCfIp(ip, isZh: _zh);
            if (error != null ||
                !isOfficialCloudflareCidrIp(
                  ip,
                  customCidrs: widget.customCidrs,
                )) {
              setState(
                () => _fixedError =
                    error ??
                    (_zh
                        ? '请输入允许范围内的 Cloudflare 地址'
                        : 'Enter an allowed Cloudflare address.'),
              );
              return;
            }
            final v6 = ip.contains(':');
            save(
              CfNodeOverride(
                mode: CfNodeOverrideMode.fixed,
                fixedIpv4: v6 ? ov?.fixedIpv4 : ip,
                fixedIpv6: v6 ? ip : ov?.fixedIpv6,
              ),
              banner: _zh
                  ? '已为 ${host.displayName} 保存固定 IP $ip'
                  : 'Saved $ip for ${host.displayName}',
            );
          },
        ),
      ],
      if (widget.advanced)
        for (final plan in host.plans) _planSelection(plan, ov),
    ];
  }

  @override
  Widget build(BuildContext context) {
    final hostGroups = cfHostGroupsFromPlans(widget.plans);
    final profiles = _settings.effectiveProfiles;
    final hasOverrideCount = hostGroups
        .where((h) => _settings.nodeOverrides.containsKey(h.nodeId))
        .length;

    return Scaffold(
      isLoading: _auxiliaryTesting || _changingTransport,
      title: (_zh ? 'Cloudflare 优选' : 'Cloudflare IP selection'),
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
                items: [
                  ListItem<String>.options(
                    key: const Key('cf_active_profile_selector'),
                    title: Text((_zh ? '默认方案' : 'Default profile')),
                    value: _active.id,
                    options: [for (final p in profiles) p.id],
                    textBuilder: (id) => cfProfileLabel(
                      _settings.profileById(id) ?? const CfProfile(),
                      _zh,
                    ),
                    onChanged: (id) => _update(
                      _settings.copyWith(activeProfileId: id),
                      applyLive: true,
                      banner: (_zh ? '已切换默认优选方案' : 'Default profile changed'),
                    ),
                  ),
                  ListItem(
                    key: const Key('cf_active_profile_status'),
                    title: Text(
                      !_active.hasPinnedIp
                          ? (_zh ? '自动优选' : 'Automatic selection')
                          : _preferredPin == null
                          ? (_zh ? '固定地址已暂停' : 'Fixed address paused')
                          : _active.pinnedIpv4 != null &&
                                _active.pinnedIpv6 != null
                          ? (_zh
                                ? '固定地址 · IPv4 优先'
                                : 'Fixed addresses · IPv4 first')
                          : (_zh ? '固定地址' : 'Fixed address'),
                    ),
                    subtitle: Text(
                      _pinSummary(_active.pinnedIpv4, _active.pinnedIpv6),
                      style: AppTextStyle.caption1.of(context).toTabular,
                    ),
                  ),
                  if (_preferredPin != null)
                    ListItem(
                      key: const Key('cf_aux_retest_btn'),
                      title: Text(
                        _auxiliaryTesting
                            ? (_zh ? '正在复测…' : 'Retesting…')
                            : (_zh
                                  ? '复测固定地址（1 MB）'
                                  : 'Retest fixed address (1 MB)'),
                      ),
                      trailing: const GlyphIcon(AppGlyphs.bolt),
                      onTap: _auxiliaryTesting
                          ? null
                          : () => unawaited(_runAuxiliaryDownloadCheck()),
                    ),
                  if (_active.pinnedIpv4 != null) _clearRow(false),
                  if (_active.pinnedIpv6 != null) _clearRow(true),
                ],
              ),
              if (widget.advanced && widget.onChangeTransport != null) ...[
                ListHeader(title: _zh ? '高级设置 · 传输协议' : 'Advanced · Transport'),
                SegmentedControl<CfTransport>(
                  key: const Key('cf_transport'),
                  segments: [
                    for (final option in CfTransport.values)
                      (option, option.label(_zh)),
                  ],
                  value: _settings.transport,
                  onChanged: _changeTransport,
                ),
              ],
              if (widget.advanced && widget.transportStatus != null)
                KeyedSubtree(
                  key: ValueKey(_settings.transport),
                  child: widget.transportStatus!,
                ),
              Padding(
                padding: const EdgeInsets.only(top: 12, bottom: 4),
                child: TonalButton(
                  key: const Key('cf_open_speedtest_btn'),
                  size: TonalButtonSize.bar,
                  glyph: AppGlyphs.bolt,
                  label: (_zh
                      ? '测速并更新「${cfProfileLabel(_active, _zh)}」'
                      : 'Test and update "${cfProfileLabel(_active, _zh)}"'),
                  onPressed: _openSpeedtest,
                ),
              ),
              if (_statusMessage != null) ...[
                const SizedBox(height: 8),
                generateSection(
                  items: [
                    ListItem(
                      title: Text(
                        _statusMessage!,
                        style: AppTextStyle.caption1.of(context).toTabular,
                      ),
                    ),
                  ],
                ),
              ],
              const SizedBox(height: 12),
              generateSection(
                title: (_zh ? '优先区域' : 'Preferred regions'),
                items: [
                  for (final code in allCloudflareRegionTags)
                    ListItem.toggle(
                      key: Key('cf_region_toggle_$code'),
                      title: Text(_zh ? formatCfRegionLabel(code) : code),
                      value: _active.preferredRegions.contains(code),
                      onChanged: (enabled) {
                        final next = List<String>.from(
                          _active.preferredRegions,
                        );
                        if (enabled && !next.contains(code)) {
                          next.add(code);
                        } else if (!enabled) {
                          next.remove(code);
                        }
                        _update(
                          _settings.upsertProfile(
                            _active.copyWith(preferredRegions: next),
                          ),
                        );
                      },
                    ),
                ],
              ),
              const SizedBox(height: 12),
              generateSection(
                title: (_zh ? '域名与方案' : 'Domains and profiles'),
                items: [
                  ListItem.toggle(
                    key: const Key('cf_cname_hybrid_toggle'),
                    title: Text(
                      (_zh
                          ? '同时测试 CNAME 和 IP'
                          : 'Test CNAMEs and IPs together'),
                    ),
                    value: _active.enableCnameHybrid,
                    onChanged: (v) => _update(
                      _settings.upsertProfile(
                        _active.copyWith(enableCnameHybrid: v),
                      ),
                    ),
                  ),
                  if (_active.enableCnameHybrid) ...[
                    ListItem(
                      key: const Key('cf_cname_edit_toggle'),
                      title: Text((_zh ? 'CNAME 域名' : 'CNAMEs')),
                      subtitle: Text(
                        (_zh
                            ? '${_active.preferredCnames.length} 个域名'
                            : '${_active.preferredCnames.length} domains'),
                        style: AppTextStyle.caption1.of(context).toTabular,
                      ),
                      trailing: GlyphIcon(
                        _editingCnames
                            ? AppGlyphs.chevronDown
                            : AppGlyphs.chevronForward,
                      ),
                      onTap: () =>
                          setState(() => _editingCnames = !_editingCnames),
                    ),
                    if (_editingCnames) ...[
                      FormRow(
                        title: (_zh ? '用逗号分隔' : 'Comma-separated'),
                        trailing: FormRowTextField(
                          key: const Key('cf_cname_list_field'),
                          controller: _cnamesController,
                          hintText: 'www.wto.org, icook.hk',
                          autocorrect: false,
                          enableSuggestions: false,
                        ),
                      ),
                      ListItem(
                        key: const Key('cf_cname_save_btn'),
                        title: Text((_zh ? '保存 CNAME' : 'Save CNAMEs')),
                        onTap: () {
                          final parsed = _cnamesController.text.split(
                            RegExp(r'[\n,;]+'),
                          );
                          _update(
                            _settings.upsertProfile(
                              _active.copyWith(preferredCnames: parsed),
                            ),
                          );
                          setState(() => _editingCnames = false);
                        },
                      ),
                    ],
                  ],
                  ListItem(
                    key: const Key('cf_add_profile_toggle'),
                    title: Text((_zh ? '新建优选方案' : 'New profile')),
                    trailing: GlyphIcon(
                      _addingProfile
                          ? AppGlyphs.chevronDown
                          : AppGlyphs.chevronForward,
                    ),
                    onTap: () =>
                        setState(() => _addingProfile = !_addingProfile),
                  ),
                  if (_addingProfile) ...[
                    FormRow(
                      title: (_zh ? '方案名称' : 'Profile name'),
                      trailing: FormRowTextField(
                        key: const Key('cf_new_profile_name_field'),
                        controller: _newProfileNameController,
                        hintText: (_zh ? '如亚洲低延迟' : 'e.g. Low latency in Asia'),
                        autocorrect: false,
                        enableSuggestions: false,
                      ),
                    ),
                    ListItem(
                      key: const Key('cf_new_profile_save_btn'),
                      title: Text((_zh ? '创建并切换' : 'Create and switch')),
                      onTap: () {
                        final name = _newProfileNameController.text.trim();
                        if (name.isEmpty) return;
                        final newId =
                            'cfp_${DateTime.now().millisecondsSinceEpoch}';
                        final created = CfProfile(id: newId, name: name);
                        _newProfileNameController.clear();
                        _update(
                          _settings
                              .upsertProfile(created)
                              .copyWith(activeProfileId: newId),
                        );
                        setState(() => _addingProfile = false);
                      },
                    ),
                  ],
                  if (_active.id != defaultCfProfileId)
                    ListItem(
                      key: const Key('cf_delete_profile_btn'),
                      title: Text(
                        (_zh
                            ? '删除方案「${cfProfileLabel(_active, _zh)}」'
                            : 'Delete profile "${cfProfileLabel(_active, _zh)}"'),
                      ),
                      onTap: () => _update(
                        _settings.deleteProfile(_active.id),
                        applyLive: true,
                        banner: (_zh
                            ? '已删除方案并恢复默认优选'
                            : 'Profile deleted. Default restored.'),
                      ),
                    ),
                ],
              ),
              const SizedBox(height: 12),
              generateSection(
                title: (_zh ? '自动复测' : 'Automatic retesting'),
                items: [
                  ListItem<int>.options(
                    key: const Key('cf_auto_cooldown_selector'),
                    title: Text((_zh ? '异常复测最短间隔' : 'Minimum retest interval')),
                    value: _settings.autoCooldownMinutes,
                    options: cfAutoCooldownMinuteOptions,
                    textBuilder: (v) =>
                        _zh ? formatCfCooldownLabel(v) : '$v min',
                    onChanged: (v) =>
                        _update(_settings.copyWith(autoCooldownMinutes: v)),
                  ),
                  ListItem.toggle(
                    key: const Key('cf_auto_fallback_toggle'),
                    title: Text(
                      (_zh
                          ? '自动切换备用节点'
                          : 'Switch to backup when quality drops'),
                    ),
                    value: _settings.autoFallbackEnabled,
                    onChanged: (v) =>
                        _update(_settings.copyWith(autoFallbackEnabled: v)),
                  ),
                  ListItem(
                    key: const Key('cf_download_source_toggle'),
                    title: Text(
                      (_zh ? '下载测速源（1 MB）' : 'Download test source (1 MB)'),
                    ),
                    subtitle: Text(
                      _settings.downloadTestHost,
                      style: AppTextStyle.caption1.of(context).toTabular,
                    ),
                    trailing: GlyphIcon(
                      _editingDownload
                          ? AppGlyphs.chevronDown
                          : AppGlyphs.chevronForward,
                    ),
                    onTap: () =>
                        setState(() => _editingDownload = !_editingDownload),
                  ),
                  if (_editingDownload) ...[
                    FormRow(
                      title: (_zh ? '主机' : 'Host'),
                      trailing: FormRowTextField(
                        key: const Key('cf_download_host_field'),
                        controller: _downloadHostController,
                        hintText: defaultCfDownloadTestHost,
                        autocorrect: false,
                        enableSuggestions: false,
                      ),
                    ),
                    FormRow(
                      title: (_zh ? '路径' : 'Path'),
                      trailing: FormRowTextField(
                        key: const Key('cf_download_path_field'),
                        controller: _downloadPathController,
                        hintText: defaultCfDownloadTestPath,
                        autocorrect: false,
                        enableSuggestions: false,
                      ),
                    ),
                    ListItem(
                      key: const Key('cf_download_save_btn'),
                      title: Text((_zh ? '保存测速源' : 'Save test source')),
                      onTap: () {
                        _update(
                          _settings.copyWith(
                            downloadTestHost: _downloadHostController.text,
                            downloadTestPath: _downloadPathController.text,
                          ),
                        );
                        setState(() => _editingDownload = false);
                      },
                    ),
                  ],
                ],
              ),
              if (hostGroups.isNotEmpty) ...[
                const SizedBox(height: 14),
                generateSection(
                  items: [
                    ListItem(
                      key: const Key('cf_host_overrides_toggle'),
                      title: Text(
                        widget.advanced
                            ? (_zh ? '按主机和线路设置' : 'Hosts and routes')
                            : (_zh ? '按主机设置' : 'Per-host settings'),
                      ),
                      subtitle: Text(
                        hasOverrideCount > 0
                            ? (_zh
                                  ? '已单独设置 $hasOverrideCount 台，其余跟随默认方案'
                                  : '$hasOverrideCount customized, others use the default')
                            : (_zh
                                  ? '${hostGroups.length} 台主机均使用默认方案'
                                  : 'All ${hostGroups.length} hosts use the default'),
                        style: AppTextStyle.caption1.of(context).toTabular,
                      ),
                      trailing: GlyphIcon(
                        _showHostOverrides
                            ? AppGlyphs.chevronDown
                            : AppGlyphs.chevronForward,
                      ),
                      onTap: () => setState(
                        () => _showHostOverrides = !_showHostOverrides,
                      ),
                    ),
                    if (_showHostOverrides)
                      for (final host in hostGroups)
                        ..._hostRows(host, profiles),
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
