part of 'view.dart';

extension _WorkspaceActions on _MyPlanViewState {
  Widget _subscriptionLinks(MyPlanSession session, bool advanced, bool zh) {
    final profile = ref.watch(currentProfileProvider);
    final plan = profile == null
        ? null
        : ref
              .watch(myPlanProfileIntegrityStoreProvider)
              .cached(profile.id)
              ?.devicePlan;
    return generateSection(
      items: [
        ListItem(
          leading: const GlyphIcon(AppGlyphs.split),
          title: Text(zh ? '线路方案' : 'Routing plan'),
          subtitle: Text(
            advanced && plan != null
                ? plan.name
                : (zh ? '跟随管理员设置' : 'Administrator settings'),
          ),
          trailing: advanced ? const GlyphIcon(AppGlyphs.chevronForward) : null,
          onTap: advanced
              ? () => ref
                    .read(currentPageLabelProvider.notifier)
                    .toPage(PageLabel.horizonRoutes)
              : null,
        ),
        ListItem(
          leading: const GlyphIcon(AppGlyphs.devices),
          title: Text(zh ? '我的设备' : 'My devices'),
          trailing: const GlyphIcon(AppGlyphs.chevronForward),
          onTap: () => openWorkspace(session, 'subscription'),
        ),
        ListItem(
          leading: const GlyphIcon(AppGlyphs.account),
          title: Text(zh ? '账号与套餐' : 'Account and plan'),
          subtitle: Text(session.username),
          trailing: const GlyphIcon(AppGlyphs.chevronForward),
          onTap: () => openWorkspace(session, 'account'),
        ),
      ],
    );
  }

  Future<void> _performAccountAction(
    AccountAction action,
    MyPlanSession session,
  ) async {
    final grant = session.grant!;
    final zh = myPlanRoutingStrings(context).isZh;
    final profile = ref.read(currentProfileProvider);
    bool current() =>
        _activeSession(session) &&
        ref.read(horizonWorkspaceProvider) &&
        ref.read(currentProfileIdProvider) == profile?.id;
    if (action == AccountAction.signOut) {
      final ok = await dialogs.showMessage(
        title: zh ? '退出登录？' : 'Sign out?',
        message: TextSpan(
          text: zh ? '将撤销此设备的授权。' : 'Revoke access for this device.',
        ),
        confirmText: zh ? '退出登录' : 'Sign out',
      );
      if (ok == true && current()) _signOut();
      return;
    }
    if (_isSyncing || _isAddingProfile || profile == null) return;
    final url = Uri.parse(grant.profileUrl);
    if (action == AccountAction.sync) {
      await _syncAll(session, url);
      return;
    }
    final advanced = action == AccountAction.advanced;
    if (ref.read(horizonAdvancedProvider) == advanced) return;
    final mode = advanced ? 'advanced' : 'basic';
    final target = advanced
        ? (zh ? '进阶模式' : 'Advanced')
        : (zh ? '普通模式' : 'Basic');
    final draft = ref.read(workspaceDraftProvider);
    if (draft.edits.isNotEmpty) {
      _accountStatus(
        error: zh ? '请先保存或撤销线路修改' : 'Save or undo route changes first.',
      );
      return;
    }
    final ok = await dialogs.showMessage(
      title: zh ? '切换到$target？' : 'Switch to $target?',
      message: TextSpan(
        text: zh
            ? '仅更换本机方案，保留原方案并同步订阅。'
            : 'Only this device will switch and sync. Your previous plan is kept.',
      ),
      confirmText: zh ? '切换' : 'Switch',
    );
    if (ok != true || !current() || _isSyncing || _isAddingProfile) return;
    _accountStatus(busy: true);
    final tree = myPlanRoutingTreeProvider(session);
    var accepted = false;
    final check = zh
        ? '请先同步订阅并确认本机配置'
        : 'Sync and check your local subscription first.';
    try {
      final trial = await ref.read(activeTrialProvider.future);
      if (!current()) return;
      if (trial != null) {
        _accountStatus(error: zh ? '请先结束线路测试' : 'End the trial first.');
        return;
      }
      final snapshot = await ref.read(tree.future);
      if (!current()) return;
      final version = snapshot.devicePlanVersion;
      final report = await ref.refresh(
        myPlanProfileIntegrityProvider((
          profile: profile,
          remoteUpdatedAt: snapshot.updatedAt,
          isZh: zh,
        )).future,
      );
      if (!current()) return;
      if (version == null ||
          report.hasIssue ||
          report.currentYamlSha256.isEmpty ||
          report.baseline?.devicePlan == null ||
          draft.edits.isNotEmpty ||
          ref.read(currentProfileProvider) != profile) {
        _accountStatus(error: check);
        return;
      }
      await grant.switchDeviceMode(mode: mode, version: version);
      accepted = true;
      if (!current()) return;
      _accountStatus();
      await _syncAll(session, url);
      if (!current()) return;
      if (ref
                  .read(myPlanProfileIntegrityStoreProvider)
                  .cached(profile.id)
                  ?.devicePlan
                  ?.mode !=
              mode ||
          _syncError != null) {
        _accountStatus(
          error: zh
              ? '本机方案已更换，请重新同步订阅'
              : 'Device plan changed. Sync your subscription again.',
        );
      }
    } catch (error) {
      if (!current()) return;
      ref.invalidate(tree);
      _accountStatus(
        error: switch (error) {
          ConnectException(code: 'unsupported') =>
            zh ? '服务端暂不支持切换模式' : 'The server does not support mode switching.',
          ConnectException(code: 'version_conflict') =>
            zh ? '方案已变更，请先同步订阅' : 'Plan changed. Sync your subscription first.',
          _ when accepted => zh ? '方案已更换，请重新同步' : 'Plan changed. Sync again.',
          _ =>
            zh
                ? '切换结果待确认，请同步订阅'
                : 'Switch unconfirmed. Sync to check your plan.',
        },
      );
    } finally {
      if (_activeSession(session) && _isSyncing) {
        _accountStatus(error: _syncError);
      }
    }
  }
}
