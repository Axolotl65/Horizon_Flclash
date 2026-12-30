part of 'view.dart';

extension _WorkspaceSections on _MyPlanViewState {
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
}
