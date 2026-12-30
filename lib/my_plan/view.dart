import 'dart:async';

import 'package:dio/dio.dart';
import 'package:url_launcher/url_launcher.dart';
import 'package:fl_clash/my_plan/managed_surface.dart';
import 'package:fl_clash/common/common.dart';
import 'package:fl_clash/enum/enum.dart';
import 'package:fl_clash/features/form/form.dart';
import 'package:fl_clash/l10n/l10n.dart';
import 'package:fl_clash/models/models.dart';
import 'package:fl_clash/providers/providers.dart';
import 'package:fl_clash/ui/icons/icons.dart';
import 'package:fl_clash/views/profiles/preview.dart';
import 'package:fl_clash/widgets/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter/widgets.dart';

import 'api.dart';
import 'cf_auto_selection.dart';
import 'cf_optimizer.dart';
import 'cf_selection.dart';
import 'connect_entry.dart';
import 'deployment_trial.dart';
import 'deployment_trial_widget.dart';
import 'device_nodes.dart';
import 'device_trust.dart';
import 'forms.dart';
import 'l10n.dart';
import 'models.dart';
import 'plan_sections.dart';
import 'port_state.dart';
import 'ports.dart';
import 'privacy_schedule.dart';
import 'profile_api.dart';
import 'profile_integrity.dart';
import 'profile_models.dart';
import 'profile_workbench.dart';
import 'route_focus.dart';
import 'routing_cloud_rules_section.dart';
import 'routing_sheets.dart';
import 'routing_strings.dart';
import 'routing_sync.dart';
import 'routing_tree_models.dart';
import 'routing_tree_view.dart';
import 'state.dart';
import 'subscription_sync.dart';
import 'subscription_status.dart';
import 'traffic_breakdown_sheet.dart';

class MyPlanView extends ConsumerStatefulWidget {
  final bool? isDesktopOverride;
  final bool? isAndroidOverride;

  const MyPlanView({super.key, this.isDesktopOverride, this.isAndroidOverride});

  @override
  ConsumerState<MyPlanView> createState() => _MyPlanViewState();
}

class _MyPlanViewState extends ConsumerState<MyPlanView>
    with WidgetsBindingObserver {
  bool get _isAndroid => widget.isAndroidOverride ?? system.isAndroid;

  bool get _isDesktop =>
      widget.isDesktopOverride ?? (!_isAndroid && system.isDesktop);
  MyPlanTab _activeTab = MyPlanTab.routing;
  String? _syncError;
  var _routingSync = MyPlanRoutingSync();
  var _routingDraft = RouteDraft();
  var _isAddingProfile = false;
  var _isSyncing = false;
  var _externalNodesMutated = false;
  String? _hydratedProfilesSessionKey;

  @override
  void initState() {
    super.initState();
    ref.listenManual(planRouteFocusProvider, (_, target) {
      if (target == null) return;
      setState(() {
        _activeTab = MyPlanTab.routing;
        _routingDraft
          ..scene = target.scene
          ..expanded =
              target.part ?? (target.scene == 'Default' ? 'entry' : 'exit');
      });
    }, fireImmediately: true);
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.detached && mounted) {
      unawaited(
        wipeUntrustedMyPlanProfilesWithContainer(
          ProviderScope.containerOf(context, listen: false),
        ),
      );
    }
    if (state == AppLifecycleState.resumed && mounted) {
      ref.read(myPlanProfileIntegrityTickProvider.notifier).bump();
      unawaited(_refreshManagedRoutes());
    }
  }

  Future<void> _refreshManagedRoutes() async {
    final session = ref.read(myPlanSessionProvider);
    final profile = ref.read(currentProfileProvider);
    if (session == null ||
        session.grant == null ||
        profile == null ||
        !profile.realAutoUpdate ||
        profile.url != session.grant!.profileUrl ||
        _isSyncing ||
        _isAddingProfile ||
        _routingDraft.edits.isNotEmpty ||
        ref.read(activeTrialProvider).value != null ||
        _routingSync.result == MyPlanRoutingResult.unknown) {
      return;
    }
    final provider = myPlanRoutingTreeProvider(session);
    final prior = ref.read(provider).value?.devicePlanVersion;
    if (prior == null) return;
    // A foreground check must not replace edits made while the read was in flight.
    final MyPlanRoutingTree fresh;
    try {
      fresh = await ref.read(myPlanRepositoryProvider).routingTree(session);
    } catch (error) {
      if (_activeSession(session)) {
        setState(() => _syncError = context.myPlanL10n.syncChangesFailed);
      }
      return;
    }
    if (!_activeSession(session) ||
        _isSyncing ||
        _isAddingProfile ||
        _routingDraft.edits.isNotEmpty ||
        ref.read(currentProfileProvider) != profile ||
        ref.read(activeTrialProvider).value != null ||
        ref.read(provider).value?.devicePlanVersion != prior ||
        fresh.devicePlanVersion == prior) {
      return;
    }
    ref.read(provider.notifier).accept(fresh);
    if (fresh.devicePlanVersion != null) await _saveRoutingTree(session, null);
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  Future<void> _exitPreviousTrial(ProviderContainer container) async {
    try {
      final active = await container.read(activeTrialProvider.future);
      final session = container.read(myPlanSessionProvider);
      if (active == null ||
          (session != null && active.accountKey == myPlanAccountKey(session))) {
        return;
      }
      await container.read(activeTrialProvider.notifier).exit();
    } catch (_) {
      // Preserve the trial and its exit action when restoration fails.
      commonPrint.log('Trial restoration failed', logLevel: LogLevel.warning);
    }
  }

  void _signOut() {
    final active = ref.read(myPlanSessionProvider);
    if (active?.grant case final grant?) {
      unawaited(
        grant.revoke().then((ok) {
          if (!ok) {
            dialogs.showBanner('已退出本机，请在网页确认撤销设备。', level: BannerLevel.warning);
          }
        }),
      );
    }
    final container = ProviderScope.containerOf(context, listen: false);
    ref.read(myPlanLocalWorkspaceModeProvider.notifier).clear();
    ref.read(myPlanSessionProvider.notifier).signOut();
    unawaited(_exitPreviousTrial(container));
    setState(() {
      _activeTab = MyPlanTab.routing;
      _hydratedProfilesSessionKey = null;
      _syncError = null;
    });
  }

  void _invalidateRemoteState(MyPlanSession session) {
    ref.invalidate(myPlanDashboardProvider(session));
    ref.invalidate(myPlanPreferencesProvider(session));
    ref.invalidate(myPlanClientChainProvider(session));
    ref.invalidate(myPlanConnectionMethodsProvider(session));
    ref.invalidate(myPlanSmartRoutingProvider(session));
    ref.invalidate(myPlanRoutingTreeProvider(session));
    ref.invalidate(myPlanExternalNodesProvider(session));
    ref.invalidate(myPlanRoutingProfilesProvider(session));
    ref.invalidate(myPlanPrivacyAuditProvider(session));
  }

  Future<String?> _resolveRemoteUpdatedAt(
    MyPlanSession? session, {
    String? fallback,
  }) async {
    final cleanFallback = fallback?.trim();
    if (cleanFallback != null && cleanFallback.isNotEmpty) {
      return cleanFallback;
    }
    if (session == null) {
      return null;
    }
    final cached = ref
        .read(myPlanRoutingTreeProvider(session))
        .value
        ?.updatedAt
        ?.trim();
    if (cached != null && cached.isNotEmpty) {
      return cached;
    }
    try {
      final tree = await ref.read(myPlanRoutingTreeProvider(session).future);
      final updated = tree.updatedAt?.trim();
      return (updated == null || updated.isEmpty) ? null : updated;
    } catch (_) {
      return null;
    }
  }

  Future<void> _recordProfileBaseline(
    Profile profile,
    String? remoteUpdatedAt,
  ) async {
    final session = ref.read(myPlanSessionProvider);
    final latest = ref.read(profilesProvider).getProfile(profile.id);
    if (session == null || latest == null || latest.url != profile.url) return;
    final store = ref.read(myPlanProfileIntegrityStoreProvider);
    unawaited(
      MyPlanDeviceTrustStore.instance.recordManagedProfileId(latest.id),
    );
    final readBytes = ref.read(myPlanProfileBytesReaderProvider);
    final yamlSha256 = await computeProfileYamlSha256(
      latest,
      readBytes: readBytes,
    );
    final metaDigest = computeProfileMetaDigest(latest);
    final previous = await store.load(profile.id);
    if (!_activeSession(session) ||
        ref.read(profilesProvider).getProfile(profile.id) != latest) {
      return;
    }
    final account = myPlanAccountKey(session);
    if (previous != null &&
        previous.downloadedVersion.isNotEmpty &&
        (previous.accountKey != account ||
            previous.yamlSha256 != yamlSha256 ||
            previous.metaDigest != metaDigest)) {
      return;
    }
    final baseline = MyPlanProfileBaseline(
      accountKey: account,
      downloadedVersion: previous?.downloadedVersion ?? '',
      devicePlan: previous?.devicePlan,
      appliedVersion: previous?.accountKey == account
          ? previous!.appliedVersion
          : '',
      profileId: latest.id,
      url: latest.url,
      label: latest.label,
      yamlSha256: yamlSha256,
      metaDigest: metaDigest,
      remoteTreeUpdatedAt: remoteUpdatedAt?.trim() ?? '',
      syncedAtIso: DateTime.now().toUtc().toIso8601String(),
    );
    await store.save(baseline);
    if (_activeSession(session)) {
      if (_routingSync.result == MyPlanRoutingResult.modified ||
          _routingSync.result == MyPlanRoutingResult.localFailed ||
          _routingSync.result == MyPlanRoutingResult.importNeeded) {
        _routingSync.result = MyPlanRoutingResult.updated;
      }
      ref.read(myPlanProfileIntegrityTickProvider.notifier).bump();
    }
  }

  bool _activeSession(MyPlanSession session) =>
      mounted && ref.read(myPlanSessionProvider) == session;

  Future<void> _syncAll(MyPlanSession session, Uri? subscriptionUrl) async {
    if (_isSyncing || _isAddingProfile) return;
    ref.invalidate(deploymentTrialsProvider(session));
    if (ref.read(activeTrialProvider).value != null) return;
    if (_routingSync.result == MyPlanRoutingResult.modified ||
        _routingSync.result == MyPlanRoutingResult.unknown ||
        _routingSync.result == MyPlanRoutingResult.localFailed) {
      await _saveRoutingTree(session, null);
      return;
    }
    setState(() {
      _isSyncing = true;
      _syncError = null;
    });
    final previousUpdatedAt = ref
        .read(myPlanRoutingTreeProvider(session))
        .value
        ?.updatedAt;
    _invalidateRemoteState(session);
    try {
      String? freshUpdatedAt;
      try {
        final tree = await ref.read(myPlanRoutingTreeProvider(session).future);
        freshUpdatedAt = tree.updatedAt;
      } catch (_) {
        freshUpdatedAt = previousUpdatedAt;
      }
      if (!_activeSession(session)) return;
      final matched = _findMatchedProfileFrom(
        ref.read(profilesProvider),
        subscriptionUrl,
      );
      if (matched != null) {
        unawaited(
          MyPlanDeviceTrustStore.instance.recordManagedProfileId(matched.id),
        );
        await _syncMatchedProfile(
          session,
          matched,
          remoteUpdatedAt: freshUpdatedAt ?? previousUpdatedAt,
        );
      }
    } catch (_) {
      if (_activeSession(session)) {
        setState(() => _syncError = context.myPlanL10n.syncChangesFailed);
      }
    } finally {
      if (_activeSession(session)) {
        setState(() => _isSyncing = false);
      }
    }
  }

  Future<MyPlanRoutingResult> _syncMatchedProfile(
    MyPlanSession session,
    Profile? matchedProfile, {
    String? remoteUpdatedAt,
  }) async {
    if (matchedProfile == null) return MyPlanRoutingResult.importNeeded;
    if (!_activeSession(session)) return MyPlanRoutingResult.localFailed;
    final report = await ref.refresh(
      myPlanProfileIntegrityProvider((
        profile: matchedProfile,
        remoteUpdatedAt: remoteUpdatedAt,
        isZh: myPlanRoutingStrings(context).isZh,
      )).future,
    );
    if (!_activeSession(session) ||
        ref.read(profilesProvider).getProfile(matchedProfile.id) !=
            matchedProfile) {
      return MyPlanRoutingResult.localFailed;
    }
    if (report.isModified) return MyPlanRoutingResult.modified;
    var target = matchedProfile;
    unawaited(
      MyPlanDeviceTrustStore.instance.recordManagedProfileId(target.id),
    );
    if (isLegacyDefaultMyPlanProfileLabel(target.label)) {
      target = target.copyWith(label: myPlanDefaultProfileLabel);
      ref
          .read(profilesProvider.notifier)
          .updateProfile(
            target.id,
            (state) => state.copyWith(label: myPlanDefaultProfileLabel),
          );
    }
    await ref
        .read(profilesActionProvider.notifier)
        .updateProfile(target, showLoading: true);
    if (!_activeSession(session)) return MyPlanRoutingResult.localFailed;
    var latest = ref.read(profilesProvider).getProfile(target.id);
    if (latest == null || latest.url != target.url) {
      return MyPlanRoutingResult.importNeeded;
    }
    if (isLegacyDefaultMyPlanProfileLabel(latest.label)) {
      ref
          .read(profilesProvider.notifier)
          .updateProfile(
            latest.id,
            (state) => state.copyWith(label: myPlanDefaultProfileLabel),
          );
      latest =
          ref.read(profilesProvider).getProfile(target.id) ??
          latest.copyWith(label: myPlanDefaultProfileLabel);
    }
    final resolvedRemote = await _resolveRemoteUpdatedAt(
      ref.read(myPlanSessionProvider),
      fallback: remoteUpdatedAt,
    );
    if (!_activeSession(session)) return MyPlanRoutingResult.localFailed;
    await _recordProfileBaseline(latest, resolvedRemote);
    return MyPlanRoutingResult.updated;
  }

  Future<void> _restoreHorizonProfile(
    Profile matched,
    MyPlanSession session,
    String? remoteUpdatedAt,
  ) async {
    if (_isSyncing || _isAddingProfile) return;
    unawaited(
      MyPlanDeviceTrustStore.instance.recordManagedProfileId(matched.id),
    );
    setState(() {
      _isSyncing = true;
      _syncError = null;
    });
    try {
      final resetProfile = matched.copyWith(
        label: myPlanDefaultProfileLabel,
        exitTargets: const {},
        scriptId: null,
        overrides: const ProfileOverrides(),
      );
      await ref
          .read(profilesActionProvider.notifier)
          .updateProfile(resetProfile, showLoading: true, restore: true);
      if (!_activeSession(session)) return;
      ref
          .read(profilesProvider.notifier)
          .updateProfile(
            matched.id,
            (state) => state.copyWith(
              label: myPlanDefaultProfileLabel,
              exitTargets: const {},
              scriptId: null,
              overrides: const ProfileOverrides(),
            ),
          );
      final resolvedRemote = await _resolveRemoteUpdatedAt(
        session,
        fallback: remoteUpdatedAt,
      );
      if (!_activeSession(session)) return;
      final latest =
          ref.read(profilesProvider).getProfile(matched.id) ?? resetProfile;
      await _recordProfileBaseline(latest, resolvedRemote);
    } catch (_) {
      if (_activeSession(session)) {
        setState(() => _syncError = context.myPlanL10n.syncChangesFailed);
      }
    } finally {
      if (_activeSession(session)) {
        setState(() => _isSyncing = false);
      }
    }
  }

  Future<void> _changeWorkspaceMode(
    MyPlanSession session,
    String mode,
    Profile? matchedProfile,
  ) async {
    if (_isSyncing) return;
    ref.read(myPlanLocalWorkspaceModeProvider.notifier).setMode(mode);
    setState(() {
      if (mode != 'advanced' &&
          (_activeTab == MyPlanTab.rules || _activeTab == MyPlanTab.privacy)) {
        _activeTab = MyPlanTab.routing;
      }
      _isSyncing = true;
      _syncError = null;
    });
    try {
      await ref.read(myPlanRepositoryProvider).saveWorkspaceMode(session, mode);
      ref.invalidate(myPlanPreferencesProvider(session));
      ref.invalidate(myPlanRoutingTreeProvider(session));
      await _syncMatchedProfile(session, matchedProfile);
    } on DioException catch (error) {
      // 网络或面板暂不可达时保留本地工作台切换，仅对明确服务端错误提示同步失败
      if (error.response != null && _activeSession(session)) {
        setState(() => _syncError = context.myPlanL10n.syncChangesFailed);
      }
    } catch (_) {
      if (_activeSession(session)) {
        setState(() => _syncError = context.myPlanL10n.syncChangesFailed);
      }
    } finally {
      if (_activeSession(session)) setState(() => _isSyncing = false);
    }
  }

  Future<void> _handleWorkspaceModeSettingTap({
    required MyPlanSession session,
    required bool isAdvancedMode,
    required Profile? matchedProfile,
  }) async {
    final zh = myPlanRoutingStrings(context).isZh;
    final message = isAdvancedMode
        ? (zh
              ? '普通模式的线路与分流跟随管理员设置。'
              : 'In basic mode, routes follow your administrator’s settings.')
        : (zh
              ? '可设置${_isAndroid ? '应用分流' : '桌面进程规则'}、隐私和多跳线路。普通模式下的托管规则可能改变。'
              : 'Edit ${_isAndroid ? 'app routing' : 'process rules'}, privacy and multi-hop routes. Managed rules may change.');
    final confirmed = await dialogs.showCommonDialog<bool>(
      context: context,
      child: Builder(
        builder: (dialogContext) => AlertDialog(
          title: isAdvancedMode
              ? (zh ? '关闭进阶模式' : 'Turn off advanced mode')
              : (zh ? '开启进阶模式' : 'Turn on advanced mode'),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(dialogContext).pop(false),
              child: Text(zh ? '取消' : 'Cancel'),
            ),
            TextButton(
              onPressed: () => Navigator.of(dialogContext).pop(true),
              child: Text(
                isAdvancedMode
                    ? (zh ? '确认' : 'Turn off')
                    : (zh ? '确认开启' : 'Turn on'),
              ),
            ),
          ],
          child: Text(message),
        ),
      ),
    );
    if (confirmed == true && _activeSession(session)) {
      await _changeWorkspaceMode(
        session,
        isAdvancedMode ? 'basic' : 'advanced',
        matchedProfile,
      );
    }
  }

  Future<void> _toggleStrictDns(
    MyPlanSession session,
    bool enableStrict,
    Profile? matchedProfile,
  ) async {
    if (_isSyncing) return;
    setState(() {
      _isSyncing = true;
      _syncError = null;
    });
    final repo = ref.read(myPlanRepositoryProvider);
    try {
      await repo.saveLocalRouterDnsMode(
        session,
        enableStrict ? 'strict' : 'default',
      );
      ref.invalidate(myPlanPreferencesProvider(session));
      await _syncMatchedProfile(session, matchedProfile);
    } catch (_) {
      if (mounted) {
        setState(() => _syncError = context.myPlanL10n.syncChangesFailed);
      }
    } finally {
      if (mounted) setState(() => _isSyncing = false);
    }
  }

  Future<void> _saveConnectionPlan(
    MyPlanSession session,
    String nodeId,
    String id,
    Profile? matchedProfile,
  ) async {
    if (_isSyncing || _isAddingProfile) return;
    final sync = _routingSync;
    setState(() {
      _isSyncing = true;
      _syncError = null;
    });
    try {
      await ref
          .read(myPlanRepositoryProvider)
          .saveConnectionPlan(session, nodeId, id);
      if (!mounted || sync != _routingSync) return;
      ref.invalidate(myPlanConnectionMethodsProvider(session));
      ref.invalidate(myPlanRoutingTreeProvider(session));
      await _syncMatchedProfile(session, matchedProfile);
    } on DioException {
      if (mounted && sync == _routingSync) {
        setState(() => _syncError = context.myPlanL10n.syncChangesFailed);
      }
    } finally {
      if (mounted && sync == _routingSync) {
        setState(() => _isSyncing = false);
      }
    }
  }

  Future<void> _openClientChainSheet(
    MyPlanSession session,
    MyPlanClientChain? chain,
    List<MyPlanNodePlans> nodePlans,
    bool isAdvancedMode,
    Profile? matchedProfile,
  ) async {
    final saved = await showFormSheet<bool>(
      context: context,
      builder: (_) => MyPlanClientChainFormSheet(
        session: session,
        initialChain: chain ?? const MyPlanClientChain(enabled: false),
        nodePlans: nodePlans,
        isAdvancedMode: isAdvancedMode,
      ),
    );
    if (saved == true && mounted) {
      ref.invalidate(myPlanClientChainProvider(session));
      await _syncMatchedProfile(session, matchedProfile);
    }
  }

  Future<void> _openServerRouterSheet(
    MyPlanSession session,
    List<MyPlanNodeSummary> edgeNodes,
    Profile? matchedProfile,
  ) async {
    final saved = await showFormSheet<bool>(
      context: context,
      builder: (_) =>
          MyPlanServerRouterFormSheet(session: session, edgeNodes: edgeNodes),
    );
    if (saved == true && mounted) {
      await _syncMatchedProfile(session, matchedProfile);
    }
  }

  Future<void> _openGlobalSmartRoutingSheet(
    MyPlanSession session,
    MyPlanSmartRouting? initialRouting,
    List<MyPlanNodeSummary> nodes,
    Profile? matchedProfile,
  ) async {
    final saved = await showFormSheet<bool>(
      context: context,
      builder: (_) => MyPlanGlobalSmartRoutingSheet(
        session: session,
        initialRouting: initialRouting,
        nodes: nodes,
      ),
    );
    if (saved == true && mounted) {
      ref.invalidate(myPlanSmartRoutingProvider(session));
      await _syncMatchedProfile(session, matchedProfile);
    }
  }

  Future<bool> _saveSmartRoutingInline(
    MyPlanSession session,
    MyPlanSmartRouting nextRouting,
    Profile? matchedProfile,
  ) async {
    try {
      await ref
          .read(myPlanRepositoryProvider)
          .saveSmartRouting(session, nextRouting);
      if (!mounted) {
        return false;
      }
      ref.invalidate(myPlanSmartRoutingProvider(session));
      ref.invalidate(myPlanPrivacyAuditProvider(session));
      await _syncMatchedProfile(session, matchedProfile);
      return true;
    } catch (_) {
      return false;
    }
  }

  Future<bool> _saveRoutingTree(
    MyPlanSession session,
    MyPlanRoutingTree? nextTree,
  ) async {
    if (_isSyncing || _isAddingProfile) return false;
    if (nextTree != null &&
        session.grant != null &&
        !ref.read(horizonAdvancedProvider)) {
      return false;
    }
    if (nextTree != null && nextTree.preferencePatch == null) {
      nextTree = nextTree.copyWith(
        preferencePatch: nextTree.preferences!.patch(
          {},
          rules: nextTree.customRuleGroups,
        ),
      );
    }
    final sync = _routingSync;
    final repo = ref.read(myPlanRepositoryProvider);
    final provider = myPlanRoutingTreeProvider(session);
    bool active() => mounted && sync == _routingSync;
    Future<MyPlanRoutingTree> read() => repo.routingTree(session);
    void accept(MyPlanRoutingTree tree) {
      if (active()) ref.read(provider.notifier).accept(tree);
    }

    Future<MyPlanRoutingResult> updateLocal() async {
      if (!active()) return MyPlanRoutingResult.localFailed;
      final tree = ref.read(provider).requireValue;
      final url = ref
          .read(myPlanDashboardProvider(session))
          .value
          ?.mihomoSubscriptionUrl;
      return _syncMatchedProfile(
        session,
        _findMatchedProfileFrom(ref.read(profilesProvider), url),
        remoteUpdatedAt: tree.updatedAt,
      );
    }

    setState(() {
      _isSyncing = true;
      _syncError = null;
    });
    try {
      if (nextTree == null) {
        await sync.retry(read: read, accept: accept, updateLocal: updateLocal);
      } else {
        await sync.save(
          nextTree,
          write: () => repo.saveRoutingTree(session, nextTree!),
          read: read,
          accept: accept,
          updateLocal: updateLocal,
        );
      }
      return sync.result != MyPlanRoutingResult.rejected;
    } finally {
      if (active()) setState(() => _isSyncing = false);
    }
  }

  void _toggleSshProcessDirect(bool enabled) {
    ref
        .read(myPlanPortSettingsProvider.notifier)
        .update(
          (state) => state.copyWith(
            localRouting: state.localRouting.copyWith(
              sshProcessDirect: enabled,
            ),
          ),
        );
  }

  void _toggleExclusivePort(MyPlanPortKind kind, bool enabled) {
    final localizations = context.appLocalizations;
    final myPlanL10n = context.myPlanL10n;
    final current = ref.read(myPlanPortSettingsProvider);
    if (enabled) {
      final issues = validateMyPlanPorts(
        inputs: {
          MyPlanPortKind.global: '${current.globalPort}',
          MyPlanPortKind.rule:
              (kind == MyPlanPortKind.rule || current.ruleEnabled)
              ? '${current.rulePort}'
              : '0',
          MyPlanPortKind.direct: '${current.directPort}',
        },
        labels: {
          MyPlanPortKind.global: myPlanL10n.exclusivePortGlobal,
          MyPlanPortKind.rule: myPlanL10n.exclusivePortRule,
          MyPlanPortKind.direct: myPlanL10n.exclusivePortDirect,
        },
        clashConfig: ref.read(patchClashConfigProvider),
        appLocalizations: localizations,
      );
      if (issues[kind] case final message?) {
        setState(() => _syncError = message);
        return;
      }
    }
    setState(() => _syncError = null);
    ref
        .read(myPlanPortSettingsProvider.notifier)
        .update((state) => state.withEnabled(kind, enabled));
  }

  @override
  Widget build(BuildContext context) {
    final localizations = context.appLocalizations;
    final myPlanL10n = context.myPlanL10n;
    ref.listen(myPlanSessionProvider, (previous, next) {
      if (previous != next) {
        _routingSync = MyPlanRoutingSync();
        _routingDraft = RouteDraft();
        _isSyncing = false;
        _isAddingProfile = false;
        _syncError = null;
      }
      if (next == null && previous != null) {
        _hydratedProfilesSessionKey = null;
        _activeTab = MyPlanTab.routing;
      }
      if (next != null && next != previous) {
        unawaited(
          _exitPreviousTrial(ProviderScope.containerOf(context, listen: false)),
        );
      }
    });
    final session = ref.watch(myPlanSessionProvider);
    final dashboard = session == null
        ? null
        : ref.watch(myPlanDashboardProvider(session));
    if (session != null) {
      ref.listen(myPlanDashboardProvider(session), (previous, next) {
        final error = next.error;
        if (error != null && error != previous?.error) {
          commonPrint.log(
            'my_plan dashboard failed: '
            '${describeMyPlanErrorDetail(error) ?? compactError(error)}',
            logLevel: LogLevel.warning,
          );
        }
      });
    }
    final isLoading =
        _isSyncing || (dashboard?.isLoading == true && !dashboard!.hasValue);
    final subscriptionUrl = dashboard?.value?.mihomoSubscriptionUrl;
    final background = SurfaceLevel.page.colorOf(context.colorScheme);
    if (session != null &&
        session.grant != null &&
        dashboard?.hasValue == true &&
        !dashboard!.hasError &&
        ref.watch(activeTrialProvider).value == null) {
      return ColoredBox(
        color: background,
        child: SafeArea(
          bottom: false,
          child: Stack(
            children: [
              ListView(
                padding: EdgeInsets.fromLTRB(
                  16,
                  16,
                  16,
                  80 + context.bottomInset,
                ),
                children: [_buildPlan(session, dashboard.requireValue)],
              ),
              if (isLoading) const LinearProgressIndicator(),
            ],
          ),
        ),
      );
    }
    return Scaffold(
      backgroundColor: background,
      isLoading: isLoading,
      title: myPlanL10n.myPlan,
      iconActions: session == null
          ? const []
          : [
              IconButtonData(
                glyph: AppGlyphs.sync,
                tooltip: localizations.update,
                onPressed: isLoading
                    ? null
                    : () => unawaited(_syncAll(session, subscriptionUrl)),
              ),
            ],
      body: AppBarClearance(
        child: Builder(
          builder: (bodyContext) {
            if (session == null) {
              return ListView(
                padding: EdgeInsets.fromLTRB(
                  16,
                  bodyContext.contentTopPadding,
                  16,
                  80 + bodyContext.bottomInset,
                ),
                children: [
                  ListItem(
                    leading: const GlyphIcon(AppGlyphs.link),
                    title: Text(
                      myPlanRoutingStrings(context).isZh
                          ? '从服务网页连接此设备'
                          : 'Connect from the service website',
                    ),
                    subtitle: Text(
                      myPlanRoutingStrings(context).isZh
                          ? '登录后选择「连接 FlClash」，按提示输入六位配对码。'
                          : 'Sign in, select Connect FlClash and enter the six-digit code if prompted.',
                    ),
                    trailing: const GlyphIcon(AppGlyphs.chevronForward),
                    onTap: () => openSubscriptionService(context, ref),
                  ),
                ],
              );
            }
            if (dashboard == null) {
              return const SizedBox.shrink();
            }
            return dashboard.when(
              data: (value) => ListView(
                padding: EdgeInsets.fromLTRB(
                  16,
                  bodyContext.contentTopPadding,
                  16,
                  80 + bodyContext.bottomInset,
                ),
                children: [_buildPlan(session, value)],
              ),
              error: (_, _) => _buildLoadError(session, localizations),
              loading: () => const SizedBox.shrink(),
            );
          },
        ),
      ),
    );
  }

  Profile? _findMatchedProfileFrom(
    List<Profile> profiles,
    Uri? subscriptionUrl,
  ) {
    if (subscriptionUrl == null) return null;
    final targetUrl = subscriptionUrl.toString();
    for (final item in profiles) {
      if (item.type == ProfileType.url && item.url == targetUrl) {
        return item;
      }
    }
    return null;
  }

  Profile? _findMatchedProfile(Uri? subscriptionUrl) {
    return _findMatchedProfileFrom(
      ref.watch(profilesProvider),
      subscriptionUrl,
    );
  }

  String _chainSubtitle(MyPlanClientChain chain, List<MyPlanNodePlans> nodes) {
    String nameOf(String id) {
      for (final node in nodes) {
        if (node.nodeId == id) return node.nodeName;
      }
      return id;
    }

    return '${nameOf(chain.entryNodeId)} → ${nameOf(chain.exitNodeId)}';
  }

  void _hydrateAdvancedProfilesIfNeeded(
    MyPlanProfileListResult result,
    List<MyPlanNodeSummary> nodes,
  ) {
    final profiles = result.profiles;
    if (profiles.isEmpty) {
      return;
    }
    final activeSlug = ref
        .read(myPlanPortSettingsProvider)
        .localRouting
        .activeProfileSlug;
    MyPlanRoutingProfile? resolvedActive;
    if (activeSlug != null) {
      for (final profile in profiles) {
        if (profile.slug == activeSlug) {
          resolvedActive = profile;
          break;
        }
      }
    }
    if (resolvedActive == null) {
      for (final profile in profiles) {
        if (profile.isDefault) {
          resolvedActive = profile;
          break;
        }
      }
    }
    resolvedActive ??= profiles.first;
    final names = <String, String>{
      for (final node in nodes)
        node.nodeId: node.countryEmoji.isEmpty
            ? node.name
            : '${node.countryEmoji} ${node.name}',
    };
    ref.read(myPlanPortSettingsProvider.notifier).update((state) {
      return state.copyWith(
        localRouting: state.localRouting.withActiveProfile(
          resolvedActive!,
          nodeDisplayNames: names,
        ),
      );
    });
  }

  MyPlanTab _visibleTab(bool advanced, bool connected) {
    if (_activeTab == MyPlanTab.rules && (connected || !advanced) ||
        _activeTab == MyPlanTab.privacy && !advanced) {
      return MyPlanTab.routing;
    }
    return _activeTab;
  }

  Widget _tabs(bool advanced, bool connected) => MyPlanSegmentedTabBar(
    activeTab: _visibleTab(advanced, connected),
    readOnly: connected,
    isAdvancedMode: advanced,
    onSelectTab: (tab) => setState(() => _activeTab = tab),
  );

  Widget _buildPlan(MyPlanSession session, MyPlanDashboard dashboard) {
    final myPlanL10n = context.myPlanL10n;
    final trialActive = ref.watch(activeTrialProvider).value != null;
    final subscriptionUrl = trialActive
        ? null
        : dashboard.mihomoSubscriptionUrl;
    final matchedProfile = _findMatchedProfile(subscriptionUrl);
    final preference = ref.watch(myPlanPreferencesProvider(session)).value;
    final connected = session.grant != null;
    final isAdvancedMode = connected
        ? ref.watch(horizonAdvancedProvider)
        : (ref.watch(myPlanLocalWorkspaceModeProvider) ??
                  preference?.workspaceMode) ==
              'advanced';
    final routingSettings = ref.watch(myPlanSmartRoutingProvider(session));
    final smartRouting = routingSettings.value;
    if (isAdvancedMode && !connected) {
      final profilesAsync = ref.watch(myPlanRoutingProfilesProvider(session));
      final sessionKey = '${session.server}|${session.username}';
      if (profilesAsync case AsyncData(:final value)) {
        if (_hydratedProfilesSessionKey != sessionKey) {
          _hydratedProfilesSessionKey = sessionKey;
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (!_activeSession(session)) return;
            _hydrateAdvancedProfilesIfNeeded(value, dashboard.nodes);
          });
        }
      }
    }
    final applied = connected
        ? ref.watch(myPlanAppliedSubscriptionProvider)
        : null;
    final canProbe =
        !connected ||
        (applied != null && applied.profileId == matchedProfile?.id);
    if (isAdvancedMode && canProbe && smartRouting != null) {
      ref.watch(
        privacyScheduleFor(session, smartRouting, applied: applied).notifier,
      );
    }
    final effectiveTab = _visibleTab(isAdvancedMode, connected);
    final chain = connected
        ? null
        : ref.watch(myPlanClientChainProvider(session)).value;
    final nodePlans = connected
        ? const <MyPlanNodePlans>[]
        : ref.watch(myPlanConnectionMethodsProvider(session)).value ?? const [];
    final routingTreeAsync = ref.watch(myPlanRoutingTreeProvider(session));
    final routingTree = routingTreeAsync.value;
    final externalNodesAsync = connected
        ? const AsyncData<List<MyPlanExternalNode>>([])
        : ref.watch(myPlanExternalNodesProvider(session));
    final latestAudit = connected
        ? null
        : ref.watch(myPlanPrivacyAuditProvider(session)).value;
    final routingStrings = myPlanRoutingStrings(context);
    final routingResult = _routingSync.result;
    final needsCheck = routingResult == MyPlanRoutingResult.unknown;
    final retryLocal = routingResult == MyPlanRoutingResult.localFailed;
    final needsImport = routingResult == MyPlanRoutingResult.importNeeded;
    final hasRecovery =
        needsCheck ||
        retryLocal ||
        needsImport ||
        routingResult == MyPlanRoutingResult.modified;
    final busy = _isSyncing || _isAddingProfile;
    final integrityReport = matchedProfile == null
        ? null
        : ref
              .watch(
                myPlanProfileIntegrityProvider((
                  profile: matchedProfile,
                  remoteUpdatedAt: routingTree?.updatedAt,
                  isZh: routingStrings.isZh,
                )),
              )
              .value;
    final cfMeta = matchedProfile == null
        ? null
        : (MyPlanCfHeaderCache.instance.getMemoryByProfileId(
                matchedProfile.id,
              ) ??
              ref
                  .watch(
                    myPlanCfHeaderMetaProvider((
                      profileId: matchedProfile.id,
                      url: matchedProfile.url,
                    )),
                  )
                  .value);
    final effectiveCfMode = cfMeta?.mode ?? 'off';
    final ports = ref.watch(myPlanPortSettingsProvider);
    final localRouting = ports.localRouting;
    final accessControlEnabled =
        _isAndroid &&
        ref.watch(
          vpnSettingProvider.select((state) => state.accessControlProps.enable),
        );
    final customGlobalAiCount = smartRouting == null
        ? 0
        : myPlanAiSlotKeys
              .where((key) => smartRouting.aiRouteOf(key) != 'follow_proxy')
              .length;
    final appDirectCount = localRouting.appRoutingModes.values
        .where((mode) => mode == 'direct')
        .length;
    final appGlobalCount = localRouting.appRoutingModes.values
        .where((mode) => mode == 'global')
        .length;
    final edgeNodes = [
      for (final node in dashboard.nodes)
        if (node.role == 'edge' && node.canActAsEntry) node,
    ];

    final tabs = _tabs(isAdvancedMode, connected);
    return Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 1120),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            MyPlanSummaryHeader(
              key: ValueKey(session),
              session: session,
              dashboard: dashboard,
              isAdvancedMode: isAdvancedMode,
              isSyncing: _isSyncing,
              isAddingProfile: _isAddingProfile,
              hasMatchedProfile: matchedProfile != null,
              subscriptionStatus:
                  subscriptionUrl == null ||
                      hasRecovery ||
                      matchedProfile == null ||
                      integrityReport?.hasIssue == true
                  ? null
                  : MyPlanSubscriptionStatus(
                      inline: true,
                      session: session,
                      profile: matchedProfile,
                      report: integrityReport,
                      tree: routingTree,
                      advanced: isAdvancedMode,
                    ),
              subscriptionUrl: hasRecovery || integrityReport?.hasIssue == true
                  ? null
                  : subscriptionUrl,
              onOpenNodes: () => showFormSheet<void>(
                context: context,
                builder: (_) => MyPlanNodesSheet(nodes: dashboard.nodes),
              ),
              onOpenTrafficBreakdown: () => showFormSheet<void>(
                context: context,
                builder: (_) => MyPlanTrafficBreakdownSheet(
                  session: session,
                  usage: dashboard.usage,
                  plan: session.plan,
                  nodes: dashboard.nodes,
                ),
              ),
              onToggleWorkspaceMode: trialActive || connected
                  ? null
                  : () => unawaited(
                      _handleWorkspaceModeSettingTap(
                        session: session,
                        isAdvancedMode: isAdvancedMode,
                        matchedProfile: matchedProfile,
                      ),
                    ),
              onAddOrSyncProfile: subscriptionUrl == null || busy
                  ? null
                  : () => unawaited(
                      _addSubscriptionProfile(
                        subscriptionUrl,
                        remoteUpdatedAt: routingTree?.updatedAt,
                      ),
                    ),
              onRefresh: connected && !trialActive && !busy
                  ? () => unawaited(_syncAll(session, subscriptionUrl))
                  : null,
              onSignOut: _signOut,
            ),
            ErrorBanner(message: _syncError),
            MyPlanVpnAccessConflictBanner(visible: accessControlEnabled),
            DeploymentTrialWidget(
              key: ObjectKey(session),
              session: session,
              advanced: isAdvancedMode,
              busy: busy,
            ),
            if (!trialActive &&
                routingResult != null &&
                routingResult != MyPlanRoutingResult.rejected &&
                (needsImport || needsCheck || retryLocal)) ...[
              const SizedBox(height: 10),
              generateSection(
                items: [
                  DecorationListItem(
                    key: const ValueKey('routing_sync_status'),
                    title: Text(routingStrings.syncStatus(routingResult)),
                    trailing: needsImport && subscriptionUrl != null
                        ? TonalButton(
                            size: TonalButtonSize.compact,
                            glyph: AppGlyphs.addCircle,
                            label: routingStrings.importSubscription,
                            onPressed: busy
                                ? null
                                : () => unawaited(
                                    _addSubscriptionProfile(
                                      subscriptionUrl,
                                      remoteUpdatedAt: routingTree?.updatedAt,
                                    ),
                                  ),
                          )
                        : TonalButton(
                            size: TonalButtonSize.compact,
                            glyph: AppGlyphs.sync,
                            label: needsCheck
                                ? routingStrings.recheck
                                : routingStrings.retryLocal,
                            onPressed: busy
                                ? null
                                : () => unawaited(
                                    _saveRoutingTree(session, null),
                                  ),
                          ),
                  ),
                ],
              ),
            ],
            if (matchedProfile != null &&
                integrityReport != null &&
                integrityReport.hasIssue &&
                !needsCheck &&
                (integrityReport.isModified || !retryLocal)) ...[
              const SizedBox(height: 10),
              _buildIntegrityBanner(
                context: context,
                session: session,
                matchedProfile: matchedProfile,
                subscriptionUrl: subscriptionUrl,
                report: integrityReport,
                remoteUpdatedAt: routingTree?.updatedAt,
                isZh: routingStrings.isZh,
              ),
            ],
            if (!trialActive) ...[
              const SizedBox(height: 16),
              if (effectiveTab != MyPlanTab.routing ||
                  needsCheck ||
                  routingTree == null) ...[
                tabs,
                const SizedBox(height: 16),
              ],
              switch (effectiveTab) {
                MyPlanTab.routing when needsCheck => const SizedBox.shrink(),
                MyPlanTab.routing => _buildRoutingTab(
                  cfShortcut:
                      isAdvancedMode &&
                          effectiveCfMode != 'off' &&
                          matchedProfile != null
                      ? CfShortcut(
                          profile: matchedProfile,
                          advanced: isAdvancedMode,
                          cidrs: cfMeta!.customCidrs,
                        )
                      : isAdvancedMode && matchedProfile != null
                      ? XhttpStatusShortcut(profile: matchedProfile)
                      : null,
                  tabs: tabs,
                  session: session,
                  dashboard: dashboard,
                  routingTreeAsync: routingTreeAsync,
                  externalNodesAsync: externalNodesAsync,
                  isAdvancedMode: isAdvancedMode,
                  matchedProfile: matchedProfile,
                ),
                MyPlanTab.rules => _buildRulesTab(
                  session: session,
                  dashboard: dashboard,
                  routingTreeAsync: routingTreeAsync,
                  matchedProfile: matchedProfile,
                ),
                MyPlanTab.privacy when !canProbe => Text(
                  routingStrings.isZh
                      ? '应用此订阅后可检测'
                      : 'Apply this subscription to run checks',
                ),
                MyPlanTab.privacy when smartRouting == null =>
                  _centeredSingleColumn(
                    routingSettings.hasError
                        ? TonalButton(
                            size: TonalButtonSize.compact,
                            label: context.appLocalizations.retry,
                            onPressed: () => ref.invalidate(
                              myPlanSmartRoutingProvider(session),
                            ),
                          )
                        : const LinearProgressIndicator(),
                  ),
                MyPlanTab.privacy => _buildPrivacyTab(
                  session: session,
                  smartRouting: smartRouting!,
                  latestAudit: latestAudit,
                  matchedProfile: matchedProfile,
                ),
                MyPlanTab.device => _buildDeviceTab(
                  session: session,
                  dashboard: dashboard,
                  myPlanL10n: myPlanL10n,
                  routingStrings: routingStrings,
                  chain: chain,
                  nodePlans: nodePlans,
                  preference: preference,
                  edgeNodes: edgeNodes,
                  matchedProfile: matchedProfile,
                  integrityReport: integrityReport,
                  smartRouting: smartRouting,
                  customGlobalAiCount: customGlobalAiCount,
                  effectiveCfMode: effectiveCfMode,
                  customCfCidrs:
                      routingTree?.cfPolicy.customCfCidrs ?? const [],
                  ports: ports,
                  localRouting: localRouting,
                  appDirectCount: appDirectCount,
                  appGlobalCount: appGlobalCount,
                  isAdvancedMode: isAdvancedMode,
                ),
              },
            ],
          ],
        ),
      ),
    );
  }

  Widget _buildRoutingTab({
    required Widget? cfShortcut,
    required Widget tabs,
    required MyPlanSession session,
    required MyPlanDashboard dashboard,
    required AsyncValue<MyPlanRoutingTree> routingTreeAsync,
    required AsyncValue<List<MyPlanExternalNode>> externalNodesAsync,
    required bool isAdvancedMode,
    required Profile? matchedProfile,
  }) {
    final tree = routingTreeAsync.value;
    Future<bool> saveRoutes(MyPlanRoutingTree nextTree) async {
      final sync = _routingSync;
      final ok = await _saveRoutingTree(session, nextTree);
      return ok &&
          sync.result != MyPlanRoutingResult.unknown &&
          sync.result != MyPlanRoutingResult.different;
    }

    if (session.grant != null) {
      final zh = myPlanRoutingStrings(context).isZh;
      if (tree == null) {
        return routingTreeAsync.hasError
            ? DecorationListItem(
                title: Text(zh ? '暂时无法加载线路' : 'Could not load routes'),
                trailing: TonalButton(
                  label: context.appLocalizations.retry,
                  onPressed: () =>
                      ref.invalidate(myPlanRoutingTreeProvider(session)),
                ),
              )
            : const LinearProgressIndicator();
      }
      return MyPlanRoutingTreeSection(
        key: ObjectKey(_routingDraft),
        navigation: tabs,
        cfShortcut: cfShortcut,
        draft: _routingDraft,
        tree: tree,
        nodes: dashboard.nodes,
        isAdvancedMode: isAdvancedMode,
        onOpenWeb: () async {
          final url = session.server.resolve('/app/workspace/routing/policies');
          if (!await launchUrl(url, mode: LaunchMode.externalApplication)) {
            dialogs.showBanner(
              zh ? '无法打开网页' : 'Could not open browser',
              level: BannerLevel.warning,
            );
          }
        },
        onSaveTree: saveRoutes,
      );
    }
    if (tree != null) {
      final fetchedExt = externalNodesAsync.value;
      final resolvedExternalNodes =
          (fetchedExt != null &&
              (_externalNodesMutated || fetchedExt.isNotEmpty))
          ? fetchedExt
          : tree.externalNodes;
      return MyPlanRoutingTreeSection(
        key: ObjectKey(_routingDraft),
        navigation: tabs,
        cfShortcut: cfShortcut,
        draft: _routingDraft,
        tree: tree,
        nodes: dashboard.nodes,
        externalNodes: resolvedExternalNodes,
        isAdvancedMode: isAdvancedMode,
        onSaveTree: saveRoutes,
        onCreateExternalNode: (input) => ref
            .read(myPlanRepositoryProvider)
            .createExternalNode(session, input),
        onUpdateExternalNode: (id, input) => ref
            .read(myPlanRepositoryProvider)
            .updateExternalNode(session, id, input),
        onDeleteExternalNode: (id) =>
            ref.read(myPlanRepositoryProvider).deleteExternalNode(session, id),
        onExternalNodesMutated: () {
          _externalNodesMutated = true;
          ref.invalidate(myPlanExternalNodesProvider(session));
          ref.invalidate(myPlanRoutingTreeProvider(session));
          unawaited(_syncMatchedProfile(session, matchedProfile));
        },
      );
    }
    return _centeredSingleColumn(
      generateSection(
        items: [
          if (routingTreeAsync.isLoading)
            DecorationListItem(
              title: Text(
                myPlanRoutingStrings(context).isZh
                    ? '正在加载线路'
                    : 'Loading routes',
              ),
              subtitle: const Padding(
                padding: EdgeInsets.only(top: 8),
                child: LinearProgressIndicator(),
              ),
            )
          else
            DecorationListItem(
              leading: const GlyphIcon(AppGlyphs.info),
              title: Text(
                myPlanRoutingStrings(context).isZh
                    ? '暂时无法加载线路'
                    : 'Could not load routes',
              ),
              trailing: TonalButton(
                size: TonalButtonSize.compact,
                glyph: AppGlyphs.sync,
                label: context.appLocalizations.retry,
                onPressed: () =>
                    ref.invalidate(myPlanRoutingTreeProvider(session)),
              ),
            ),
        ],
      ),
    );
  }

  Widget _centeredSingleColumn(Widget child) => Center(
    child: ConstrainedBox(
      constraints: const BoxConstraints(maxWidth: 760),
      child: SizedBox(width: double.infinity, child: child),
    ),
  );

  Widget _buildRulesTab({
    required MyPlanSession session,
    required MyPlanDashboard dashboard,
    required AsyncValue<MyPlanRoutingTree> routingTreeAsync,
    required Profile? matchedProfile,
  }) {
    final tree = routingTreeAsync.value;
    return _centeredSingleColumn(
      Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (tree != null &&
              _routingSync.result != MyPlanRoutingResult.unknown) ...[
            MyPlanCloudRuleSetsSection(
              tree: tree.copyWith(
                outboundProfiles: tree.preferences!.favorites,
              ),
              nodes: dashboard.nodes,
              onSaveTree: (nextTree) => _saveRoutingTree(session, nextTree),
            ),
            const SizedBox(height: 16),
          ],
          MyPlanProfileWorkbench(
            session: session,
            nodes: dashboard.nodes,
            matchedProfile: matchedProfile,
            isAndroidOverride: _isAndroid,
            isDesktopOverride: _isDesktop,
            onSyncMatchedProfile: () =>
                _syncMatchedProfile(session, matchedProfile),
          ),
        ],
      ),
    );
  }

  Widget _buildPrivacyTab({
    required MyPlanSession session,
    required MyPlanSmartRouting smartRouting,
    required MyPlanPrivacyAuditReport? latestAudit,
    required Profile? matchedProfile,
  }) {
    return _centeredSingleColumn(
      MyPlanAdvancedPrivacySection(
        key: ValueKey(session),
        session: session,
        routing: smartRouting,
        latestAudit: latestAudit,
        onSaveRouting: (nextRouting) =>
            _saveSmartRoutingInline(session, nextRouting, matchedProfile),
      ),
    );
  }

  Widget _buildIntegrityBanner({
    required BuildContext context,
    required MyPlanSession session,
    required Profile matchedProfile,
    required Uri? subscriptionUrl,
    required MyPlanProfileIntegrityReport report,
    required String? remoteUpdatedAt,
    required bool isZh,
  }) {
    final cs = context.colorScheme;
    if (report.isModified) {
      return generateSection(
        items: [
          DecorationListItem(
            key: const ValueKey('my_plan_profile_modified_banner'),
            leading: GlyphIcon(AppGlyphs.warning, color: cs.warning),
            title: Text(isZh ? '本机配置已修改' : 'Local changes detected'),
            subtitle: Text(
              [
                ...report.reasons,
                isZh ? '恢复会覆盖本机修改' : 'Restoring overwrites local changes.',
              ].join('\n'),
            ),
            trailing: TonalButton(
              size: TonalButtonSize.compact,
              glyph: AppGlyphs.sync,
              label: isZh ? '从云端恢复' : 'Restore from cloud',
              onPressed: (_isSyncing || _isAddingProfile)
                  ? null
                  : () => unawaited(
                      _restoreHorizonProfile(
                        matchedProfile,
                        session,
                        remoteUpdatedAt,
                      ),
                    ),
            ),
          ),
        ],
      );
    }
    return generateSection(
      items: [
        DecorationListItem(
          key: const ValueKey('my_plan_profile_outdated_banner'),
          leading: GlyphIcon(AppGlyphs.cloudSync, color: cs.primary),
          title: Text(isZh ? '云端配置有更新' : 'Cloud update available'),
          trailing: TonalButton(
            size: TonalButtonSize.compact,
            glyph: AppGlyphs.sync,
            label: isZh ? '同步' : 'Sync',
            onPressed: (_isSyncing || _isAddingProfile)
                ? null
                : () => unawaited(_syncAll(session, subscriptionUrl)),
          ),
        ),
      ],
    );
  }

  Widget _buildDeviceTab({
    required MyPlanSession session,
    required MyPlanDashboard dashboard,
    required MyPlanL10n myPlanL10n,
    required MyPlanRoutingStrings routingStrings,
    required MyPlanClientChain? chain,
    required List<MyPlanNodePlans> nodePlans,
    required MyPlanWorkspacePreference? preference,
    required List<MyPlanNodeSummary> edgeNodes,
    required Profile? matchedProfile,
    required MyPlanProfileIntegrityReport? integrityReport,
    required MyPlanSmartRouting? smartRouting,
    required int customGlobalAiCount,
    required String effectiveCfMode,
    List<String> customCfCidrs = const [],
    required MyPlanPortSettings ports,
    required MyPlanLocalRouting localRouting,
    required int appDirectCount,
    required int appGlobalCount,
    required bool isAdvancedMode,
  }) {
    final connectionSection = generateSection(
      title: routingStrings.isZh ? '连接策略' : 'Connection',
      atTop: true,
      items: [
        if (isAdvancedMode && ref.watch(horizonAdvancedProvider))
          ListItem<Mode>.options(
            title: Text(context.appLocalizations.outboundMode),
            options: Mode.values,
            value: ref.watch(effectiveOutboundModeProvider),
            textBuilder: (mode) => mode.label,
            onChanged: (mode) =>
                ref.read(setupActionProvider.notifier).changeMode(mode),
          ),
        if (session.grant == null) ...[
          if (isAdvancedMode)
            ListItem(
              leading: const GlyphIcon(AppGlyphs.swap),
              title: Text(myPlanL10n.clientChain),
              subtitle: chain == null
                  ? null
                  : Text(
                      chain.enabled
                          ? _chainSubtitle(chain, nodePlans)
                          : myPlanL10n.clientChainDisabled,
                    ),
              trailing: const GlyphIcon(AppGlyphs.chevronForward),
              onTap: () => unawaited(
                _openClientChainSheet(
                  session,
                  chain,
                  nodePlans,
                  isAdvancedMode,
                  matchedProfile,
                ),
              ),
            ),
          ListItem.toggle(
            leading: const GlyphIcon(AppGlyphs.dns),
            title: Text(myPlanL10n.strictDns),
            value: preference?.isStrictDns ?? false,
            onChanged: (enabled) =>
                unawaited(_toggleStrictDns(session, enabled, matchedProfile)),
          ),
          if (isAdvancedMode && edgeNodes.isNotEmpty)
            ListItem(
              leading: const GlyphIcon(AppGlyphs.split),
              title: Text(myPlanL10n.serverRouter),
              trailing: const GlyphIcon(AppGlyphs.chevronForward),
              onTap: () => unawaited(
                _openServerRouterSheet(session, edgeNodes, matchedProfile),
              ),
            ),
        ] else if (preference != null)
          DecorationListItem(
            title: Text(myPlanL10n.strictDns),
            subtitle: Text(
              preference.isStrictDns
                  ? (routingStrings.isZh ? '已开启' : 'On')
                  : (routingStrings.isZh ? '已关闭' : 'Off'),
            ),
          ),
        if (isAdvancedMode &&
            effectiveCfMode != 'off' &&
            matchedProfile != null)
          ListItem(
            key: const Key('my_plan_cf_optimizer_entry'),
            leading: const GlyphIcon(AppGlyphs.bolt),
            title: Text(
              routingStrings.isZh
                  ? 'Cloudflare IP 优选'
                  : 'Cloudflare IP selection',
            ),
            trailing: const GlyphIcon(AppGlyphs.chevronForward),
            onTap: () => unawaited(
              openCfOptimizer(
                context,
                profile: matchedProfile,
                advanced: isAdvancedMode,
                customCidrs: customCfCidrs,
              ),
            ),
          ),
      ],
    );

    final listsAndLocalSection = generateSection(
      title: routingStrings.localSectionTitle,
      items: [
        if (session.grant == null)
          ListItem(
            leading: const GlyphIcon(AppGlyphs.cloudSync),
            title: Text(routingStrings.globalEntryTitle),
            subtitle: Text(
              smartRouting == null
                  ? routingStrings.globalScopeFooter
                  : routingStrings.globalSummary(
                      sshPort22Direct: smartRouting.sshPort22Direct,
                      directCount: smartRouting.directEntries.length,
                      proxyCount: smartRouting.proxyEntries.length,
                      customAiCount: customGlobalAiCount,
                    ),
              style: AppTextStyle.footnote.of(context).toTabular,
            ),
            trailing: const GlyphIcon(AppGlyphs.chevronForward),
            onTap: () => unawaited(
              _openGlobalSmartRoutingSheet(
                session,
                smartRouting,
                dashboard.nodes,
                matchedProfile,
              ),
            ),
          ),
        if (_isDesktop)
          ListItem.toggle(
            leading: const GlyphIcon(AppGlyphs.logs),
            title: Text(routingStrings.sshProcessDirectTitle),
            subtitle: Text(routingStrings.sshProcessDirectSubtitle),
            value: localRouting.sshProcessDirect,
            onChanged: _toggleSshProcessDirect,
          ),
      ],
    );

    final portsSection = !_isAndroid
        ? MyPlanExclusivePortsSection(
            ports: ports,
            isAdvancedMode: isAdvancedMode,
            onToggle: _toggleExclusivePort,
          )
        : null;

    final androidAppsSection = _isAndroid
        ? generateSection(
            title: routingStrings.isZh ? '专属分流应用' : 'Exclusive App Routing',
            footer: routingStrings.isZh
                ? '所选应用跳过分流规则。全局走默认线路，直连走本地网络。'
                : 'Selected apps bypass rules. Global uses the default route. Direct uses the local network.',
            last: true,
            items: [
              ListItem(
                key: const Key('android_forced_global_apps_entry'),
                leading: const GlyphIcon(AppGlyphs.proxies),
                title: Text(
                  routingStrings.isZh ? '强制全局应用' : 'Forced Global Apps',
                ),
                subtitle: Text(
                  routingStrings.isZh
                      ? '$appGlobalCount 个应用'
                      : '$appGlobalCount apps',
                  style: AppTextStyle.footnote.of(context).toTabular,
                ),
                trailing: const GlyphIcon(AppGlyphs.chevronForward),
                onTap: () => showSheet<void>(
                  context: context,
                  builder: (_) =>
                      const MyPlanAppRoutingSheet(targetMode: 'global'),
                ),
              ),
              ListItem(
                key: const Key('android_forced_direct_apps_entry'),
                leading: const GlyphIcon(AppGlyphs.send),
                title: Text(
                  routingStrings.isZh ? '强制直连应用' : 'Forced Direct Apps',
                ),
                subtitle: Text(
                  routingStrings.isZh
                      ? '$appDirectCount 个应用'
                      : '$appDirectCount apps',
                  style: AppTextStyle.footnote.of(context).toTabular,
                ),
                trailing: const GlyphIcon(AppGlyphs.chevronForward),
                onTap: () => showSheet<void>(
                  context: context,
                  builder: (_) =>
                      const MyPlanAppRoutingSheet(targetMode: 'direct'),
                ),
              ),
            ],
          )
        : null;

    final appLocalizations = context.appLocalizations;
    final matchedProfileSubtitle = switch (integrityReport?.status) {
      MyPlanProfileIntegrityStatus.synced =>
        routingStrings.isZh ? '与下载内容一致' : 'Matches download',
      MyPlanProfileIntegrityStatus.locallyModified =>
        routingStrings.isZh ? '本机已修改' : 'Edited locally',
      MyPlanProfileIntegrityStatus.remoteOutdated =>
        routingStrings.isZh ? '云端有更新' : 'Update available',
      MyPlanProfileIntegrityStatus.noBaseline ||
      null => appLocalizations.runtimeConfig,
    };

    final matchedProfileSection = matchedProfile != null
        ? generateSection(
            title: appLocalizations.profiles,
            items: [
              ListItem.open(
                leading: const GlyphIcon(AppGlyphs.profiles),
                title: Text(matchedProfile.realLabel),
                subtitle: Text(matchedProfileSubtitle),
                trailing: Row(
                  mainAxisSize: MainAxisSize.min,
                  spacing: 6,
                  children: [
                    LastUpdateTimeText(
                      lastUpdateDate: matchedProfile.lastUpdateDate,
                      style: AppTextStyle.footnote.of(context).toLighter,
                      compact: true,
                    ),
                    const GlyphIcon(AppGlyphs.chevronForward),
                  ],
                ),
                widget: PreviewProfileView(profile: matchedProfile),
              ),
            ],
          )
        : null;

    return _centeredSingleColumn(
      Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          connectionSection,
          if (isAdvancedMode &&
              (session.grant == null ||
                  matchedProfile != null &&
                      ref.watch(currentProfileIdProvider) == matchedProfile.id))
            MyPlanDeviceNodes(
              key: ValueKey(session),
              plans: nodePlans,
              deviceProfileId: session.grant == null
                  ? null
                  : matchedProfile?.id,
              edgeNodes: edgeNodes,
              onSelectPlan: (nodeId, id) =>
                  _saveConnectionPlan(session, nodeId, id, matchedProfile),
            ),
          if (session.grant == null || _isDesktop) listsAndLocalSection,
          ?portsSection,
          ?androidAppsSection,
          ?matchedProfileSection,
        ],
      ),
    );
  }

  Future<void> _addSubscriptionProfile(
    Uri subscriptionUrl, {
    String? remoteUpdatedAt,
  }) async {
    final session = ref.read(myPlanSessionProvider);
    if (_isAddingProfile || session == null) return;
    setState(() => _isAddingProfile = true);
    try {
      final urlString = subscriptionUrl.toString();
      final existing = _findMatchedProfileFrom(
        ref.read(profilesProvider),
        subscriptionUrl,
      );
      if (existing != null) {
        await _syncMatchedProfile(
          session,
          existing,
          remoteUpdatedAt: remoteUpdatedAt,
        );
        return;
      }
      await ref
          .read(profilesActionProvider.notifier)
          .addProfileFromLink(urlString, label: myPlanDefaultProfileLabel);
      if (!_activeSession(session)) return;
      var matched = _findMatchedProfileFrom(
        ref.read(profilesProvider),
        subscriptionUrl,
      );
      if (matched != null) {
        unawaited(
          MyPlanDeviceTrustStore.instance.recordManagedProfileId(matched.id),
        );
        if (isLegacyDefaultMyPlanProfileLabel(matched.label)) {
          ref
              .read(profilesProvider.notifier)
              .updateProfile(
                matched.id,
                (state) => state.copyWith(label: myPlanDefaultProfileLabel),
              );
          matched =
              ref.read(profilesProvider).getProfile(matched.id) ??
              matched.copyWith(label: myPlanDefaultProfileLabel);
        }
        final resolvedRemote = await _resolveRemoteUpdatedAt(
          ref.read(myPlanSessionProvider),
          fallback: remoteUpdatedAt,
        );
        if (!_activeSession(session)) return;
        await _recordProfileBaseline(matched, resolvedRemote);
      }
    } catch (_) {
      if (_activeSession(session)) {
        setState(() => _syncError = context.myPlanL10n.syncChangesFailed);
      }
    } finally {
      if (_activeSession(session)) setState(() => _isAddingProfile = false);
    }
  }

  Widget _buildLoadError(
    MyPlanSession session,
    AppLocalizations localizations,
  ) {
    return MyPlanLoadErrorView(
      onRetry: () => ref.invalidate(myPlanDashboardProvider(session)),
      onSignOut: _signOut,
    );
  }
}
