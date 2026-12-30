import 'dart:async';

import 'package:dio/dio.dart';
import 'package:url_launcher/url_launcher.dart';
import 'package:fl_clash/my_plan/managed_surface.dart';
import 'package:fl_clash/common/common.dart';
import 'package:fl_clash/enum/enum.dart';
import 'package:fl_clash/features/form/form.dart';
import 'package:fl_clash/models/models.dart';
import 'package:fl_clash/providers/providers.dart';
import 'package:fl_clash/ui/icons/icons.dart';
import 'package:fl_clash/views/profiles/preview.dart';
import 'package:fl_clash/widgets/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter/widgets.dart';

import 'package:fl_clash/views/tools.dart' show BasicSettings;
import 'account_menu.dart';
import 'connect_protocol.dart';
import 'subscription_switch.dart';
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

part 'workspace_sections.dart';
part 'workspace_actions.dart';

class MyPlanView extends ConsumerStatefulWidget {
  final PageLabel? section;
  final bool? isDesktopOverride;
  final bool? isAndroidOverride;

  const MyPlanView({
    super.key,
    this.section,
    this.isDesktopOverride,
    this.isAndroidOverride,
  });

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
    if (widget.section == PageLabel.horizonSettings) {
      _activeTab = MyPlanTab.device;
      return;
    }
    if (widget.section == PageLabel.horizonRoutes) {
      _routingDraft = ref.read(workspaceDraftProvider);
    }
    if (widget.section != PageLabel.myPlan) {
      ref.listenManual(planRouteFocusProvider, (_, target) {
        if (target == null) return;
        setState(() {
          _activeTab = MyPlanTab.routing;
          _routingDraft
            ..scene = target.scene
            ..expanded =
                target.part ?? (target.scene == 'Default' ? 'entry' : 'exit');
        });
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted && ref.read(planRouteFocusProvider) == target) {
            ref.read(planRouteFocusProvider.notifier).select(null);
          }
        });
      }, fireImmediately: true);
    }
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (widget.section != null &&
        ref.read(shownPageLabelProvider) != widget.section &&
        !(widget.section == PageLabel.myPlan &&
            ref.read(shownPageLabelProvider) != PageLabel.horizonRoutes)) {
      return;
    }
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

  Future<bool> _recordProfileBaseline(
    Profile profile,
    String? remoteUpdatedAt,
  ) async {
    final session = ref.read(myPlanSessionProvider);
    bool failed() {
      if (session != null && _activeSession(session)) {
        setState(() => _syncError = context.myPlanL10n.syncChangesFailed);
      }
      return false;
    }

    final latest = ref.read(profilesProvider).getProfile(profile.id);
    if (session == null || latest == null || latest.url != profile.url) {
      return failed();
    }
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
        ref.read(profilesProvider).getProfile(profile.id) != latest ||
        yamlSha256.isEmpty) {
      return failed();
    }
    final account = myPlanAccountKey(session);
    if (previous != null && previous.downloadedVersion.isNotEmpty) {
      // The downloader owns the versioned baseline, including its tree time.
      // Rewriting it here can race the core's apply receipt.
      if (previous.accountKey != account ||
          previous.url != latest.url ||
          previous.yamlSha256 != yamlSha256 ||
          evaluateProfileIntegrity(
            profile: latest,
            baseline: previous,
            currentYamlSha256: yamlSha256,
            currentMetaDigest: metaDigest,
            remoteTreeUpdatedAt: remoteUpdatedAt,
          ).hasIssue) {
        return failed();
      }
    } else {
      if (session.grant != null ||
          (previous != null &&
              previous.accountKey.isNotEmpty &&
              previous.accountKey != account)) {
        return failed();
      }
      await store.save(
        MyPlanProfileBaseline(
          accountKey: account,
          profileId: latest.id,
          url: latest.url,
          label: latest.label,
          yamlSha256: yamlSha256,
          metaDigest: metaDigest,
          remoteTreeUpdatedAt:
              remoteUpdatedAt?.trim() ?? previous?.remoteTreeUpdatedAt ?? '',
          syncedAtIso: DateTime.now().toUtc().toIso8601String(),
        ),
      );
    }
    if (_activeSession(session)) {
      if (_routingSync.result == MyPlanRoutingResult.modified ||
          _routingSync.result == MyPlanRoutingResult.localFailed ||
          _routingSync.result == MyPlanRoutingResult.importNeeded) {
        _routingSync.result = MyPlanRoutingResult.updated;
      }
      ref.read(myPlanProfileIntegrityTickProvider.notifier).bump();
    }
    return true;
  }

  bool _activeSession(MyPlanSession session) =>
      mounted && ref.read(myPlanSessionProvider) == session;

  void _accountStatus({bool busy = false, String? error}) {
    setState(() {
      _isSyncing = busy;
      _syncError = error;
    });
  }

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
    final matched = _findMatchedProfileFrom(
      ref.read(profilesProvider),
      subscriptionUrl,
    );
    _invalidateRemoteState(session);
    try {
      if (matched == null) return;
      final tree = await ref.read(myPlanRoutingTreeProvider(session).future);
      if (!_activeSession(session)) return;
      final result = await _syncMatchedProfile(
        session,
        matched,
        remoteUpdatedAt: tree.updatedAt,
      );
      if (result != MyPlanRoutingResult.updated && _activeSession(session)) {
        setState(() => _syncError = context.myPlanL10n.syncChangesFailed);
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
    final recorded = await _recordProfileBaseline(latest, remoteUpdatedAt);
    return recorded
        ? MyPlanRoutingResult.updated
        : MyPlanRoutingResult.localFailed;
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
      final latest =
          ref.read(profilesProvider).getProfile(matched.id) ?? resetProfile;
      await _recordProfileBaseline(latest, remoteUpdatedAt);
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
      if (next != null &&
          next != previous &&
          (widget.section == null || widget.section == PageLabel.myPlan)) {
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
    final section = widget.section;
    final workspace = section != null && ref.watch(horizonWorkspaceProvider);
    final advanced = workspace && ref.watch(horizonAdvancedProvider);
    final allowOther =
        workspace &&
        section == PageLabel.myPlan &&
        ref.watch(activeTrialProvider).value == null;
    if (workspace && section == PageLabel.horizonRoutes) {
      _routingDraft = ref.watch(workspaceDraftProvider);
    }
    if (workspace && section == PageLabel.myPlan && session != null) {
      final action = ref.watch(accountCommandProvider);
      if (action != null) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (!_activeSession(session) ||
              ref.read(accountCommandProvider) != action) {
            return;
          }
          ref.read(accountCommandProvider.notifier).send(null);
          unawaited(_performAccountAction(action, session));
        });
      }
    }
    if (workspace && section == PageLabel.horizonSettings && !advanced) {
      return Scaffold(
        title: localizations.settings,
        body: Builder(
          builder: (body) => ListView(
            padding: EdgeInsets.fromLTRB(
              16,
              body.contentTopPadding,
              16,
              80 + body.bottomInset,
            ),
            children: const [BasicSettings()],
          ),
        ),
      );
    }
    if (section == null &&
        session != null &&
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
      title: workspace
          ? horizonPageTitle(context, ref, section)
          : myPlanL10n.myPlan,
      actions: workspace
          ? [
              if (advanced &&
                  section == PageLabel.myPlan &&
                  !ref.watch(isMobileViewProvider))
                const HorizonAddSubscriptionButton(),
              if (ref.watch(isMobileViewProvider) &&
                  section == PageLabel.myPlan)
                const HorizonAccountButton(),
            ]
          : null,
      iconActions: session == null || workspace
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
              error: (_, _) {
                final error = MyPlanLoadErrorView(
                  onRetry: () =>
                      ref.invalidate(myPlanDashboardProvider(session)),
                  onSignOut: _signOut,
                );
                if (!allowOther) return error;
                return Column(
                  children: [
                    Expanded(child: error),
                    Padding(
                      padding: EdgeInsets.fromLTRB(
                        16,
                        0,
                        16,
                        16 + bodyContext.bottomInset,
                      ),
                      child: const HorizonOtherSubscriptionsRow(),
                    ),
                  ],
                );
              },
              loading: () => const SizedBox.shrink(),
            );
          },
        ),
      ),
    );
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
    final section = connected ? widget.section : null;
    final subscriptions = section == PageLabel.myPlan;
    final effectiveTab =
        section == PageLabel.horizonSettings && _activeTab != MyPlanTab.privacy
        ? MyPlanTab.device
        : _visibleTab(isAdvancedMode, connected);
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

    final tabs = switch (section) {
      PageLabel.horizonRoutes => const SizedBox.shrink(),
      PageLabel.horizonSettings => Align(
        alignment: AlignmentDirectional.centerStart,
        child: SizedBox(
          width: 190,
          child: SegmentedControl<MyPlanTab>(
            segments: [
              (MyPlanTab.device, routingStrings.isZh ? '本机' : 'Device'),
              (MyPlanTab.privacy, routingStrings.isZh ? '隐私' : 'Privacy'),
            ],
            value: effectiveTab,
            onChanged: (tab) => setState(() => _activeTab = tab),
          ),
        ),
      ),
      _ => _tabs(isAdvancedMode, connected),
    };
    return Center(
      child: ConstrainedBox(
        constraints: BoxConstraints(maxWidth: subscriptions ? 780 : 1120),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (section == null || subscriptions)
              MyPlanSummaryHeader(
                embedded: subscriptions,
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
                subscriptionUrl:
                    hasRecovery || integrityReport?.hasIssue == true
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
                    : subscriptions && matchedProfile != null
                    ? () => unawaited(_syncAll(session, subscriptionUrl))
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
            if (!trialActive && subscriptions) ...[
              const SizedBox(height: 16),
              _subscriptionLinks(session, isAdvancedMode, routingStrings.isZh),
              HorizonOtherSubscriptionsRow(
                showAdd: isAdvancedMode && ref.watch(isMobileViewProvider),
              ),
            ],
            if (!trialActive && !subscriptions) ...[
              if (section == null) const SizedBox(height: 16),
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
        final result = await _syncMatchedProfile(
          session,
          existing,
          remoteUpdatedAt: remoteUpdatedAt,
        );
        if (result != MyPlanRoutingResult.updated && _activeSession(session)) {
          setState(() => _syncError = context.myPlanL10n.syncChangesFailed);
        }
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
        await _recordProfileBaseline(matched, remoteUpdatedAt);
      }
    } catch (_) {
      if (_activeSession(session)) {
        setState(() => _syncError = context.myPlanL10n.syncChangesFailed);
      }
    } finally {
      if (_activeSession(session)) setState(() => _isAddingProfile = false);
    }
  }
}
