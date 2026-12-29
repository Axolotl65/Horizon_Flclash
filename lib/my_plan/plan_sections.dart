import 'dart:async';

import 'package:fl_clash/common/common.dart';
import 'package:fl_clash/features/form/form.dart';
import 'package:fl_clash/models/models.dart';
import 'package:fl_clash/providers/providers.dart';
import 'package:fl_clash/ui/icons/icons.dart';
import 'package:fl_clash/ui/ui.dart';
import 'package:fl_clash/widgets/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

import 'l10n.dart';
import 'models.dart';
import 'port_state.dart';
import 'ports.dart';
import 'privacy_probe.dart';
import 'routing_strings.dart';
import 'privacy_schedule.dart';
import 'subscription_sync.dart';

enum MyPlanTab { routing, rules, privacy, device }

class MyPlanSummaryHeader extends StatelessWidget {
  final MyPlanSession session;
  final MyPlanDashboard dashboard;
  final bool isAdvancedMode;
  final bool isSyncing;
  final bool isAddingProfile;
  final bool hasMatchedProfile;
  final Widget? subscriptionStatus;
  final Uri? subscriptionUrl;
  final VoidCallback onOpenNodes;
  final VoidCallback? onOpenTrafficBreakdown;
  final VoidCallback? onToggleWorkspaceMode;
  final VoidCallback? onAddOrSyncProfile;
  final VoidCallback onSignOut;

  const MyPlanSummaryHeader({
    super.key,
    required this.session,
    required this.dashboard,
    required this.isAdvancedMode,
    required this.isSyncing,
    required this.isAddingProfile,
    required this.hasMatchedProfile,
    this.subscriptionStatus,
    required this.subscriptionUrl,
    required this.onOpenNodes,
    this.onOpenTrafficBreakdown,
    required this.onToggleWorkspaceMode,
    required this.onAddOrSyncProfile,
    required this.onSignOut,
  });

  Future<void> _openAccount(BuildContext context) async {
    final zh = myPlanRoutingStrings(context).isZh;
    final strings = context.myPlanL10n;
    final action = await showFormSheet<VoidCallback>(
      context: context,
      builder: (sheet) => Scaffold(
        title: context.appLocalizations.account,
        body: Builder(
          builder: (body) => ListView(
            shrinkWrap: true,
            padding: EdgeInsets.fromLTRB(
              16,
              body.contentTopPadding,
              16,
              16 + body.bottomInset,
            ),
            children: [
              generateSection(
                items: [
                  DecorationListItem(
                    leading: const GlyphIcon(AppGlyphs.account),
                    title: Text(session.username),
                    subtitle: Text(session.server.origin),
                  ),
                  if (session.grant == null) ...[
                    DecorationListItem(
                      title: Text(
                        session.plan?.label ?? strings.planNotConfigured,
                      ),
                      subtitle: session.plan == null
                          ? null
                          : Text(session.plan!.id),
                    ),
                    DecorationListItem(
                      key: const Key('my_plan_check_update'),
                      title: Text(context.appLocalizations.checkUpdate),
                      trailing: const GlyphIcon(AppGlyphs.chevronForward),
                      onPressed: () => Navigator.of(sheet).pop(
                        () => ProviderScope.containerOf(context, listen: false)
                            .read(commonActionProvider.notifier)
                            .checkForUpdates(context),
                      ),
                    ),
                    Consumer(
                      builder: (context, ref, _) => ListItem.toggle(
                        title: Text(context.appLocalizations.autoCheckUpdate),
                        value: ref.watch(
                          appSettingProvider.select((s) => s.autoCheckUpdate),
                        ),
                        onChanged: (value) => ref
                            .read(appSettingProvider.notifier)
                            .update((s) => s.copyWith(autoCheckUpdate: value)),
                      ),
                    ),
                  ],
                  DecorationListItem(
                    key: const ValueKey('my_plan_workspace_mode_setting'),
                    title: Text(zh ? '使用模式' : 'Mode'),
                    trailing: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text(
                          isAdvancedMode
                              ? (zh ? '进阶模式' : 'Advanced')
                              : (zh ? '普通模式' : 'Basic'),
                        ),
                        if (!isSyncing && onToggleWorkspaceMode != null)
                          const GlyphIcon(AppGlyphs.chevronForward),
                      ],
                    ),
                    onPressed: isSyncing || onToggleWorkspaceMode == null
                        ? null
                        : () => Navigator.of(sheet).pop(onToggleWorkspaceMode),
                  ),
                ],
              ),
              generateSection(
                last: true,
                items: [
                  DecorationListItem(
                    title: Text(
                      strings.signOut,
                      style: TextStyle(color: body.colorScheme.error),
                    ),
                    onPressed: () => Navigator.of(sheet).pop(onSignOut),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
    if (context.mounted) action?.call();
  }

  @override
  Widget build(BuildContext context) {
    final localizations = context.appLocalizations;
    final myPlanL10n = context.myPlanL10n;
    final cs = context.colorScheme;
    final usage = dashboard.usage;
    final quota =
        usage.periodQuotaBillableBytes ?? session.plan?.periodQuotaBytes;
    final totalNodes = dashboard.nodes.length;
    final onlineCount = dashboard.nodes.where((n) => n.isHealthy).length;
    final nodeTone = totalNodes == 0
        ? cs.onSurfaceVariant
        : (onlineCount == totalNodes ? cs.success : cs.warning);
    final nodeBg = totalNodes == 0
        ? cs.surfaceContainerHighest
        : nodeTone.withValues(alpha: 0.16);
    final isZh = myPlanRoutingStrings(context).isZh;
    final progress = (quota != null && quota > 0)
        ? (usage.periodUsedBillableBytes / quota).clamp(0.0, 1.0)
        : null;
    final amount = quota != null && quota > 0
        ? "${isZh ? '剩余' : 'Remaining'} ${(quota - usage.periodUsedBillableBytes).clamp(0, quota).traffic.show}"
        : "${isZh ? '已用' : 'Used'} ${usage.periodUsedBillableBytes.traffic.show}";
    final barColor = progress == null
        ? SurfaceLevel.block.colorOf(cs)
        : (progress >= 0.9 ? cs.warning : cs.primary);

    final usageLabel = progress == null
        ? quota == null
              ? myPlanL10n.planNotConfigured
              : (isZh ? '未限额' : 'No quota')
        : "${isZh ? '已用' : 'Used'} ${(progress * 100).round()}%";
    final caption = AppTextStyle.footnote.of(context).toTabular;
    final heading = Wrap(
      spacing: 8,
      runSpacing: 4,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: [
        Text(
          amount,
          style: AppTextStyle.headline.of(context, emphasized: true).toTabular,
        ),
        TonalChip(
          label: myPlanL10n.nodeStatusSummary(onlineCount, totalNodes),
          color: nodeBg,
          foregroundColor: nodeTone,
          onPressed: onOpenNodes,
        ),
      ],
    );
    return LayoutBuilder(
      builder: (context, bounds) {
        final wide = bounds.maxWidth >= 760;
        final compact = bounds.maxWidth < 460;
        final status = subscriptionStatus;
        final actions = Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (subscriptionUrl != null)
              if (compact && hasMatchedProfile)
                IconButton(
                  key: const Key('my_plan_sync_action'),
                  tooltip: isZh ? '同步' : 'Sync',
                  icon: const GlyphIcon(AppGlyphs.sync),
                  onPressed: isAddingProfile || isSyncing
                      ? null
                      : onAddOrSyncProfile,
                )
              else
                TonalButton(
                  key: const Key('my_plan_sync_action'),
                  size: TonalButtonSize.compact,
                  glyph: hasMatchedProfile
                      ? AppGlyphs.sync
                      : AppGlyphs.addCircle,
                  label: hasMatchedProfile
                      ? (isZh ? '同步' : 'Sync')
                      : (isZh ? '导入订阅' : 'Import'),
                  onPressed: isAddingProfile || isSyncing
                      ? null
                      : onAddOrSyncProfile,
                ),
            IconButton(
              key: const ValueKey('my_plan_account_menu'),
              tooltip: localizations.account,
              icon: const GlyphIcon(AppGlyphs.more),
              onPressed: () => _openAccount(context),
            ),
          ],
        );
        final traffic = PressSurface(
          key: const ValueKey('my_plan_traffic_breakdown_entry'),
          onPressed: onOpenTrafficBreakdown,
          shape: AppShape.sm,
          fill: const Color(0x00000000),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            mainAxisSize: MainAxisSize.min,
            spacing: 5,
            children: [
              if (wide)
                heading
              else
                Row(
                  children: [
                    Expanded(child: heading),
                    actions,
                  ],
                ),
              ClipRRect(
                borderRadius: BorderRadius.circular(999),
                child: Theme(
                  data: Theme.of(
                    context,
                  ).copyWith(colorScheme: cs.copyWith(primary: barColor)),
                  child: LinearProgressIndicator(
                    key: const ValueKey('my_plan_traffic_progress_bar'),
                    value: progress ?? 0.0,
                    minHeight: 4,
                    backgroundColor: SurfaceLevel.block.colorOf(cs),
                  ),
                ),
              ),
              Wrap(
                spacing: 8,
                runSpacing: 2,
                alignment: WrapAlignment.spaceBetween,
                children: [
                  Text(
                    usageLabel,
                    style: progress != null && progress >= .9
                        ? caption.copyWith(color: cs.warning)
                        : caption.toLighter,
                  ),
                  Text(
                    "${isZh ? '本期至' : 'Period ends'} ${usage.periodEnd.show}",
                    style: caption.toLighter,
                  ),
                ],
              ),
            ],
          ),
        );

        return generateGroup([
          DecorationListItem(
            key: const ValueKey('my_plan_summary_header'),
            separated: false,
            title: wide
                ? Row(
                    spacing: 20,
                    children: [
                      SizedBox(width: bounds.maxWidth * .32, child: traffic),
                      if (status != null)
                        Expanded(child: status)
                      else
                        const Spacer(),
                      actions,
                    ],
                  )
                : Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    spacing: 6,
                    children: [traffic, ?status],
                  ),
          ),
        ]);
      },
    );
  }
}

class MyPlanSegmentedTabBar extends StatelessWidget {
  final bool readOnly;
  final MyPlanTab activeTab;
  final bool isAdvancedMode;
  final ValueChanged<MyPlanTab> onSelectTab;

  const MyPlanSegmentedTabBar({
    super.key,
    this.readOnly = false,
    required this.activeTab,
    required this.isAdvancedMode,
    required this.onSelectTab,
  });

  @override
  Widget build(BuildContext context) {
    final zh = myPlanRoutingStrings(context).isZh;
    final segments = <(MyPlanTab, String)>[
      (MyPlanTab.routing, zh ? '概览' : 'Overview'),
      if (isAdvancedMode) ...[
        if (!readOnly) (MyPlanTab.rules, zh ? '规则' : 'Rules'),
        (MyPlanTab.privacy, zh ? '隐私' : 'Privacy'),
      ],
      (MyPlanTab.device, zh ? '本机' : 'Device'),
    ];
    return Align(
      alignment: AlignmentDirectional.centerStart,
      child: ConstrainedBox(
        constraints: BoxConstraints(maxWidth: isAdvancedMode ? 420 : 240),
        child: SegmentedControl<MyPlanTab>(
          key: const ValueKey('my_plan_segmented_tabs'),
          segments: segments,
          value: activeTab,
          onChanged: onSelectTab,
        ),
      ),
    );
  }
}

class MyPlanAuthStrings {
  final bool isZh;

  const MyPlanAuthStrings._({required this.isZh});

  factory MyPlanAuthStrings.of(BuildContext context) {
    final languageCode =
        Localizations.maybeLocaleOf(context)?.languageCode ?? '';
    return MyPlanAuthStrings._(isZh: languageCode.toLowerCase() == 'zh');
  }

  String get mfaSectionTitle => isZh ? '二次验证' : 'Two-Factor Authentication';

  String get mfaCodeLabel => isZh ? '验证码' : 'Verification Code';

  String get mfaCodeHint =>
      isZh ? '6 位数字或恢复码' : '6-digit code or recovery code';

  String mfaInstruction({required bool supportsRecoveryCode}) {
    if (isZh) {
      return supportsRecoveryCode
          ? '输入验证器的 6 位验证码或恢复码 (XXXX-XXXX)。'
          : '输入验证器的 6 位验证码。';
    }
    return supportsRecoveryCode
        ? 'Enter the 6-digit code from your authenticator app or a one-time recovery code (XXXX-XXXX).'
        : 'Enter the 6-digit code from your authenticator app.';
  }

  String get mfaVerifyAndSignIn => isZh ? '验证并登录' : 'Verify and Sign In';

  String get mfaBackToSignIn => isZh ? '返回登录' : 'Back to Password Sign In';

  String get mfaCodeRequired =>
      isZh ? '请输入验证码或恢复码' : 'Enter a verification code or recovery code';

  String get invalidTotpCode => isZh
      ? '验证码或恢复码有误，请重试'
      : 'Invalid verification code or recovery code. Please try again.';

  String get mfaChallengeExpired => isZh
      ? '验证已过期，请重新登录'
      : 'Two-factor challenge expired or invalid. Please go back and sign in again.';

  String get rateLimited => isZh
      ? '尝试次数过多，请 5 分钟后再试'
      : 'Too many attempts. Please try again in 5 minutes.';

  String get networkOrServerError => isZh
      ? '网络异常或服务暂不可用，请稍后重试'
      : 'Network or server error. Please try again later.';

  String get trustDeviceTitle =>
      isZh ? '信任本设备，今后自动登录' : 'Trust this device (auto sign-in)';

  String get trustDeviceSubtitle => isZh
      ? '未开启时，退出应用或下次启动会删除本机配置文件。'
      : 'When off, local config files are wiped on exit or next launch';
}

class MyPlanSignInSection extends StatelessWidget {
  final TextEditingController serverController;
  final TextEditingController usernameController;
  final TextEditingController passwordController;
  final String? errorMessage;
  final bool serverInvalid;
  final bool isSigningIn;
  final bool trustDevice;
  final ValueChanged<bool>? onTrustDeviceChanged;
  final VoidCallback onClearServerInvalid;
  final VoidCallback onSignIn;

  const MyPlanSignInSection({
    super.key,
    required this.serverController,
    required this.usernameController,
    required this.passwordController,
    required this.errorMessage,
    required this.serverInvalid,
    required this.isSigningIn,
    this.trustDevice = false,
    this.onTrustDeviceChanged,
    required this.onClearServerInvalid,
    required this.onSignIn,
  });

  @override
  Widget build(BuildContext context) {
    final localizations = context.appLocalizations;
    final authStrings = MyPlanAuthStrings.of(context);
    final onTrustChanged = isSigningIn ? null : onTrustDeviceChanged;
    return Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 540),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            ErrorBanner(message: errorMessage),
            generateSection(
              title: localizations.account,
              items: [
                FormRow(
                  title: localizations.server,
                  invalid: serverInvalid,
                  trailing: FormRowTextField(
                    controller: serverController,
                    hintText: 'https://',
                    keyboardType: TextInputType.url,
                    textInputAction: TextInputAction.next,
                    autocorrect: false,
                    onChanged: (_) {
                      if (serverInvalid) {
                        onClearServerInvalid();
                      }
                    },
                  ),
                ),
                FormRow(
                  title: localizations.username,
                  trailing: FormRowTextField(
                    controller: usernameController,
                    textInputAction: TextInputAction.next,
                    autocorrect: false,
                  ),
                ),
                FormRow(
                  title: localizations.password,
                  trailing: FormRowSecretTextField(
                    controller: passwordController,
                    textInputAction: TextInputAction.done,
                    onFieldSubmitted: (_) => onSignIn(),
                  ),
                ),
                DecorationListItem(
                  contentPadding: const EdgeInsets.only(left: 16, right: 8),
                  onPressed: onTrustChanged == null
                      ? null
                      : () => onTrustChanged(!trustDevice),
                  title: Text(authStrings.trustDeviceTitle),
                  subtitle: Text(authStrings.trustDeviceSubtitle),
                  trailing: Switch(
                    key: const Key('my_plan_trust_device_switch'),
                    value: trustDevice,
                    onChanged: onTrustChanged,
                  ),
                ),
              ],
            ),
            Padding(
              padding: const EdgeInsetsDirectional.only(top: 16),
              child: TonalButton(
                size: TonalButtonSize.bar,
                label: context.myPlanL10n.signIn,
                onPressed: isSigningIn ? null : onSignIn,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class MyPlanTwoFactorSection extends StatelessWidget {
  final MyPlanMfaChallenge challenge;
  final TextEditingController totpCodeController;
  final String? errorMessage;
  final bool codeInvalid;
  final bool isSigningIn;
  final VoidCallback onClearCodeInvalid;
  final VoidCallback onVerify;
  final VoidCallback onBackToCredentials;

  const MyPlanTwoFactorSection({
    super.key,
    required this.challenge,
    required this.totpCodeController,
    required this.errorMessage,
    required this.codeInvalid,
    required this.isSigningIn,
    required this.onClearCodeInvalid,
    required this.onVerify,
    required this.onBackToCredentials,
  });

  @override
  Widget build(BuildContext context) {
    final localizations = context.appLocalizations;
    final authStrings = MyPlanAuthStrings.of(context);
    return Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 540),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            ErrorBanner(message: errorMessage),
            generateSection(
              title: authStrings.mfaSectionTitle,
              footer: authStrings.mfaInstruction(
                supportsRecoveryCode: challenge.supportsRecoveryCode,
              ),
              last: true,
              items: [
                DecorationListItem(
                  title: Text(localizations.username),
                  subtitle: TooltipLabel(challenge.username),
                ),
                FormRow(
                  title: authStrings.mfaCodeLabel,
                  invalid: codeInvalid,
                  trailing: FormRowTextField(
                    key: const ValueKey('my_plan_totp_code_input'),
                    controller: totpCodeController,
                    hintText: authStrings.mfaCodeHint,
                    keyboardType: TextInputType.text,
                    textInputAction: TextInputAction.done,
                    autofocus: true,
                    autocorrect: false,
                    enableSuggestions: false,
                    onChanged: (_) {
                      if (codeInvalid) {
                        onClearCodeInvalid();
                      }
                    },
                    onFieldSubmitted: (_) {
                      if (!isSigningIn) {
                        onVerify();
                      }
                    },
                  ),
                ),
              ],
            ),
            Padding(
              padding: const EdgeInsetsDirectional.only(top: 16),
              child: TonalButton(
                key: const ValueKey('my_plan_mfa_verify_btn'),
                size: TonalButtonSize.bar,
                label: authStrings.mfaVerifyAndSignIn,
                onPressed: isSigningIn ? null : onVerify,
              ),
            ),
            Padding(
              padding: const EdgeInsetsDirectional.only(top: 8),
              child: OutlinedButton(
                key: const ValueKey('my_plan_mfa_back_btn'),
                style: ButtonStyle.from(
                  minimumSize: Size.fromHeight(TonalButtonSize.bar.button),
                  shape: AppShape.full,
                ),
                onPressed: onBackToCredentials,
                child: Text(authStrings.mfaBackToSignIn),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class MyPlanLoadErrorView extends StatelessWidget {
  final VoidCallback onRetry;
  final VoidCallback onSignOut;

  const MyPlanLoadErrorView({
    super.key,
    required this.onRetry,
    required this.onSignOut,
  });

  @override
  Widget build(BuildContext context) {
    final myPlanL10n = context.myPlanL10n;
    return NullStatus(
      label: myPlanL10n.planLoadFailed,
      illustration: NullStatusIllustration.error,
      action: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        spacing: 8,
        children: [
          TonalButton(
            size: TonalButtonSize.bar,
            glyph: AppGlyphs.sync,
            label: context.appLocalizations.retry,
            onPressed: onRetry,
          ),
          TonalButton(
            size: TonalButtonSize.bar,
            label: myPlanL10n.signOut,
            onPressed: onSignOut,
          ),
        ],
      ),
    );
  }
}

class MyPlanExclusivePortsSection extends ConsumerStatefulWidget {
  final MyPlanPortSettings ports;
  final void Function(MyPlanPortKind kind, bool enabled) onToggle;
  final bool isAdvancedMode;

  const MyPlanExclusivePortsSection({
    super.key,
    required this.ports,
    required this.onToggle,
    this.isAdvancedMode = false,
  });

  @override
  ConsumerState<MyPlanExclusivePortsSection> createState() =>
      _MyPlanExclusivePortsSectionState();
}

class _MyPlanExclusivePortsSectionState
    extends ConsumerState<MyPlanExclusivePortsSection> {
  String? _portError;

  String _portLabel(MyPlanL10n myPlanL10n, MyPlanPortKind kind) {
    return switch (kind) {
      MyPlanPortKind.global => myPlanL10n.exclusivePortGlobal,
      MyPlanPortKind.rule => myPlanL10n.exclusivePortRule,
      MyPlanPortKind.direct => myPlanL10n.exclusivePortDirect,
    };
  }

  int _defaultPortOf(MyPlanPortKind kind) {
    return switch (kind) {
      MyPlanPortKind.global => defaultMyPlanGlobalPort,
      MyPlanPortKind.rule => defaultMyPlanRulePort,
      MyPlanPortKind.direct => defaultMyPlanDirectPort,
    };
  }

  Future<void> _editMixedPort() async {
    final localizations = context.appLocalizations;
    final routingStrings = myPlanRoutingStrings(context);
    final label = routingStrings.isZh ? '规则端口' : 'Rule Port';
    final currentMixed = ref.read(patchClashConfigProvider).mixedPort;

    String? validateInput(String? raw) {
      final trimmed = (raw ?? '').trim();
      if (trimmed.isEmpty) {
        return localizations.emptyTip(label);
      }
      final parsed = int.tryParse(trimmed);
      if (parsed == null) {
        return localizations.numberTip(label);
      }
      if (parsed < 1 || parsed > 65535) {
        return routingStrings.isZh
            ? '$label 必须在 1 到 65535 之间'
            : '$label must be between 1 and 65535';
      }
      final ports = ref.read(myPlanPortSettingsProvider);
      final clash = ref.read(patchClashConfigProvider);
      final otherCorePorts = {
        clash.port,
        clash.socksPort,
        clash.redirPort,
        clash.tproxyPort,
      }.where((p) => p > 0);
      if (parsed == ports.globalPort ||
          parsed == ports.directPort ||
          otherCorePorts.contains(parsed)) {
        return localizations.portConflictTip;
      }
      return null;
    }

    final nextText = await showFloatingDialog<String>(
      context: context,
      child: InputDialog(
        title: label,
        value: '$currentMixed',
        resetValue: '7890',
        keyboardType: TextInputType.number,
        inputFormatters: TextInputLimits.digitsOnly(TextInputLimits.port),
        selectAll: true,
        validator: validateInput,
      ),
    );
    if (!mounted || nextText == null) {
      return;
    }
    final issue = validateInput(nextText);
    if (issue != null) {
      setState(() => _portError = issue);
      return;
    }
    final parsed = int.tryParse(nextText.trim());
    if (parsed == null) {
      return;
    }
    if (_portError != null) {
      setState(() => _portError = null);
    }
    if (parsed == currentMixed) {
      return;
    }
    ref
        .read(patchClashConfigProvider.notifier)
        .update((state) => state.copyWith(mixedPort: parsed));
  }

  Future<void> _editExclusivePort(MyPlanPortKind kind) async {
    final localizations = context.appLocalizations;
    final myPlanL10n = context.myPlanL10n;
    final ports = ref.read(myPlanPortSettingsProvider);
    final labels = <MyPlanPortKind, String>{
      for (final item in MyPlanPortKind.values)
        item: _portLabel(myPlanL10n, item),
    };
    final label = labels[kind]!;
    final port = ports.portOf(kind);
    final defaultPort = _defaultPortOf(kind);

    String? validateInput(String? raw) {
      final current = ref.read(myPlanPortSettingsProvider);
      final issues = validateMyPlanPorts(
        inputs: {
          MyPlanPortKind.global: kind == MyPlanPortKind.global
              ? (raw ?? '')
              : '${current.globalPort}',
          MyPlanPortKind.rule: current.ruleEnabled
              ? '${current.rulePort}'
              : '0',
          MyPlanPortKind.direct: kind == MyPlanPortKind.direct
              ? (raw ?? '')
              : '${current.directPort}',
        },
        labels: labels,
        clashConfig: ref.read(patchClashConfigProvider),
        appLocalizations: localizations,
      );
      return issues[kind];
    }

    final nextText = await showFloatingDialog<String>(
      context: context,
      child: InputDialog(
        title: label,
        value: '$port',
        resetValue: '$defaultPort',
        keyboardType: TextInputType.number,
        inputFormatters: TextInputLimits.digitsOnly(TextInputLimits.port),
        selectAll: true,
        validator: validateInput,
      ),
    );
    if (!mounted || nextText == null) {
      return;
    }
    final issue = validateInput(nextText);
    if (issue != null) {
      setState(() => _portError = issue);
      return;
    }
    final parsed = int.tryParse(nextText.trim());
    if (parsed == null) {
      return;
    }
    if (_portError != null) {
      setState(() => _portError = null);
    }
    if (parsed == port) {
      return;
    }
    ref.read(myPlanPortSettingsProvider.notifier).update((state) {
      return switch (kind) {
        MyPlanPortKind.global => state.copyWith(globalPort: parsed),
        MyPlanPortKind.rule => state.copyWith(rulePort: parsed),
        MyPlanPortKind.direct => state.copyWith(directPort: parsed),
      };
    });
  }

  Widget _buildMixedPortRow(
    BuildContext context, {
    required MyPlanRoutingStrings routingStrings,
    required int mixedPort,
  }) {
    return ListItem(
      key: const Key('exclusive_port_row_mixed'),
      leading: const GlyphIcon(AppGlyphs.rules),
      title: Text(routingStrings.isZh ? '规则端口' : 'Rule Port'),
      subtitle: Text(
        '127.0.0.1:$mixedPort',
        style: AppTextStyle.footnote.of(context).toTabular,
      ),
      trailing: const GlyphIcon(AppGlyphs.chevronForward),
      onTap: () => unawaited(_editMixedPort()),
    );
  }

  Widget _buildPortRow(
    BuildContext context, {
    required MyPlanPortKind kind,
    required MyPlanPortSettings ports,
  }) {
    final myPlanL10n = context.myPlanL10n;
    final label = _portLabel(myPlanL10n, kind);
    final enabled = ports.isEnabled(kind);
    final port = ports.portOf(kind);
    return ListItem(
      key: Key('exclusive_port_row_${kind.name}'),
      padding: const EdgeInsets.only(left: 16, right: 8),
      leading: GlyphIcon(switch (kind) {
        MyPlanPortKind.global => AppGlyphs.proxies,
        MyPlanPortKind.rule => AppGlyphs.rules,
        MyPlanPortKind.direct => AppGlyphs.send,
      }),
      title: Text(label),
      subtitle: Text(
        enabled ? '127.0.0.1:$port' : '${myPlanL10n.exclusivePortsOff} / $port',
        style: AppTextStyle.footnote.of(context).toTabular,
      ),
      trailing: Switch(
        key: Key('exclusive_port_switch_${kind.name}'),
        value: enabled,
        onChanged: (value) {
          if (_portError != null) {
            setState(() => _portError = null);
          }
          widget.onToggle(kind, value);
        },
      ),
      onTap: () => unawaited(_editExclusivePort(kind)),
    );
  }

  @override
  Widget build(BuildContext context) {
    final myPlanL10n = context.myPlanL10n;
    final routingStrings = myPlanRoutingStrings(context);
    final mixedPort = ref.watch(
      patchClashConfigProvider.select((s) => s.mixedPort),
    );
    final ports = widget.ports;
    final footerText = routingStrings.isZh
        ? '强制端口跳过分流规则。全局走默认线路，直连走本地网络。'
        : 'Forced ports bypass rules. Global uses the default route. Direct uses the local network.';
    final section = generateSection(
      title: myPlanL10n.exclusivePorts,
      footer: footerText,
      last: true,
      items: [
        _buildMixedPortRow(
          context,
          routingStrings: routingStrings,
          mixedPort: mixedPort,
        ),
        _buildPortRow(context, kind: MyPlanPortKind.global, ports: ports),
        _buildPortRow(context, kind: MyPlanPortKind.direct, ports: ports),
      ],
    );
    if (_portError == null) {
      return section;
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        ErrorBanner(message: _portError),
        section,
      ],
    );
  }
}

class MyPlanAdvancedPrivacySection extends ConsumerStatefulWidget {
  final MyPlanSession session;
  final MyPlanSmartRouting routing;
  final MyPlanPrivacyAuditReport? latestAudit;
  final Future<bool> Function(MyPlanSmartRouting nextRouting) onSaveRouting;

  const MyPlanAdvancedPrivacySection({
    super.key,
    required this.session,
    required this.routing,
    this.latestAudit,
    required this.onSaveRouting,
  });

  @override
  ConsumerState<MyPlanAdvancedPrivacySection> createState() =>
      _MyPlanAdvancedPrivacySectionState();
}

class _MyPlanAdvancedPrivacySectionState
    extends ConsumerState<MyPlanAdvancedPrivacySection> {
  bool _showDetails = false;
  bool _savingSetting = false;
  String? _error;

  Future<void> _updateRouting(MyPlanSmartRouting nextRouting) async {
    if (_savingSetting) {
      return;
    }
    setState(() {
      _savingSetting = true;
      _error = null;
    });
    final ok = await widget.onSaveRouting(nextRouting);
    if (!mounted) {
      return;
    }
    setState(() {
      _savingSetting = false;
      if (!ok) {
        _error = context.myPlanL10n.syncChangesFailed;
      }
    });
  }

  Color _statusColor(BuildContext context, String status) {
    final cs = context.colorScheme;
    return switch (status) {
      'pass' => cs.success,
      'fail' => cs.error,
      'warn' => cs.warning,
      _ => cs.onSurfaceVariant,
    };
  }

  String _formatTimestamp(DateTime dt) {
    final local = dt.toLocal();
    String two(int v) => v.toString().padLeft(2, '0');
    return '${local.year}-${two(local.month)}-${two(local.day)} '
        '${two(local.hour)}:${two(local.minute)}:${two(local.second)}';
  }

  @override
  Widget build(BuildContext context) {
    final strings = myPlanRoutingStrings(context);
    final zh = strings.isZh;
    final cs = context.colorScheme;
    final routing = widget.routing;
    final schedule = privacyScheduleFor(
      widget.session,
      routing,
      applied: widget.session.grant == null
          ? null
          : ref.watch(myPlanAppliedSubscriptionProvider),
    );
    final probe = ref.watch(schedule);
    final report = probe.report;
    final audit = report?.serverAudit ?? widget.latestAudit;
    final auditTime = DateTime.tryParse(audit?.checkedAt ?? '');
    final footnote = AppTextStyle.footnote
        .of(context)
        .toTabular
        .copyWith(color: cs.onSurfaceVariant);
    final stale =
        report != null &&
        (report.stunPolicy != routing.stunPolicy ||
            report.clientIpv6Enabled != routing.clientIpv6Enabled ||
            PrivacyProbeScheduler.isDue(
              intervalHours: routing.privacyCheckIntervalHours,
              lastCheckedAt: report.checkedAt,
            ));
    final auditFromHistory =
        report?.serverAudit == null && audit?.hasReport == true;
    final auditDue =
        audit != null &&
        audit.hasReport &&
        PrivacyProbeScheduler.isDue(
          intervalHours: audit.intervalHours,
          lastCheckedAt: auditTime,
        );

    Widget observation(
      String key,
      String title,
      String status,
      String detail, {
      String? notice,
    }) {
      return DecorationListItem(
        key: ValueKey('my_plan_probe_$key'),
        separated: false,
        title: Text(title, style: AppTextStyle.subheadline.of(context)),
        subtitle: _showDetails && detail.isNotEmpty || notice != null
            ? Text(
                [
                  ?notice,
                  if (_showDetails && detail.isNotEmpty) detail,
                ].join('\n'),
                style: footnote,
              )
            : null,
        trailing: Text(
          strings.privacyStatusLabel(status),
          style: AppTextStyle.subheadline
              .of(context)
              .copyWith(color: _statusColor(context, status)),
        ),
      );
    }

    final dns = report?.dnsLeakCheck;
    final upstream = dns?.dnsLeakApi;
    final incomplete =
        report?.status == PrivacyProbeStatus.pass &&
        (report?.overseasIpv6Stun == null ||
            report?.serverAudit?.hasReport != true ||
            audit?.overallStatus != 'pass' ||
            auditDue ||
            upstream?.status != PrivacyProbeStatus.pass);
    final checks = <Widget>[
      if (report != null) ...[
        if (_showDetails ||
            report.domesticStun.status != PrivacyProbeStatus.pass)
          observation(
            'domestic_stun',
            strings.privacyProbeDomesticStunTitle,
            report.domesticStun.status.wireName,
            report.domesticStun.summary,
          ),
        if (_showDetails ||
            report.overseasStun.status != PrivacyProbeStatus.pass)
          observation(
            'overseas_stun',
            strings.privacyProbeOverseasStunTitle,
            report.overseasStun.status.wireName,
            report.overseasStun.summary,
          ),
        if (_showDetails ||
            report.overseasIpv6Stun?.status != PrivacyProbeStatus.pass)
          observation(
            'overseas_ipv6_stun',
            strings.privacyProbeOverseasIpv6StunTitle,
            report.overseasIpv6Stun?.status.wireName ?? 'none',
            report.overseasIpv6Stun?.summary ?? '',
          ),
      ],
      if (dns != null &&
          (_showDetails || dns.status != PrivacyProbeStatus.pass))
        observation(
          'dns_check',
          strings.privacyProbeDnsTitle,
          dns.status.wireName,
          dns.ipv4Summary.isEmpty && dns.ipv6Summary.isEmpty
              ? dns.summary
              : [
                  if (dns.ipv4Summary.isNotEmpty) dns.ipv4Summary,
                  if (dns.ipv6Summary.isNotEmpty) dns.ipv6Summary,
                ].join('\n'),
        ),
      if (report != null &&
          (_showDetails || upstream?.status != PrivacyProbeStatus.pass))
        observation(
          'upstream_dns',
          zh ? '上游 DNS' : 'Upstream DNS',
          upstream?.status.wireName ?? 'none',
          upstream?.summary ?? '',
        ),
      if (audit != null && audit.hasReport) ...[
        if (_showDetails ||
            audit.overallStatus != 'pass' ||
            auditFromHistory ||
            auditDue)
          observation(
            'server_audit',
            strings.privacyProbeServerAuditTitle,
            audit.overallStatus,
            zh
                ? '${audit.checks.length} 项 / ${audit.nodeCount} 个节点'
                : '${audit.checks.length} checks / ${audit.nodeCount} nodes',
            notice: auditFromHistory || auditDue
                ? [
                    zh ? '上次审计' : 'Last audit',
                    if (auditTime != null) _formatTimestamp(auditTime),
                    if (auditDue && auditTime != null)
                      zh ? '已过期' : 'Out of date',
                    if (auditTime == null) zh ? '时间未知' : 'Time unknown',
                  ].join(' ')
                : null,
          ),
      ] else if (report != null)
        observation(
          'server_audit',
          strings.privacyProbeServerAuditTitle,
          'none',
          '',
        ),
    ];

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        ErrorBanner(
          message:
              _error ??
              (probe.manualFailed
                  ? (zh ? '检测失败，请重试' : 'Check failed. Try again.')
                  : null),
        ),
        generateSection(
          title: strings.privacyProbeSectionTitle,
          atTop: true,
          items: [
            if (report == null)
              DecorationListItem(
                key: const ValueKey('my_plan_probe_empty'),
                leading: const GlyphIcon(AppGlyphs.info),
                title: Text(strings.privacyProbeNeverRun),
              )
            else
              DecorationListItem(
                key: const ValueKey('my_plan_probe_overall'),
                separated: false,
                leading: GlyphIcon(
                  stale || incomplete
                      ? AppGlyphs.info
                      : report.status == PrivacyProbeStatus.pass
                      ? AppGlyphs.checkCircle
                      : AppGlyphs.warning,
                  color: stale || incomplete
                      ? cs.warning
                      : _statusColor(context, report.status.wireName),
                ),
                title: Text(
                  [
                    if (incomplete)
                      zh ? '检测结果不完整' : 'Incomplete check'
                    else
                      strings.privacyStatusLabel(report.status.wireName),
                    if (stale) zh ? '结果已过期' : 'Out of date',
                  ].join(' / '),
                  style: AppTextStyle.headline.of(context),
                ),
                subtitle: Text(
                  '${strings.privacyProbeLastCheckedTitle}  ${_formatTimestamp(report.checkedAt)}',
                  style: footnote,
                ),
              ),
            if (report != null || auditFromHistory)
              DecorationListItem(
                key: const ValueKey('my_plan_probe_details'),
                separated: false,
                title: Text(zh ? '检测详情' : 'Check details'),
                subtitle: _showDetails && report != null
                    ? Text(
                        zh
                            ? 'STUN 标注探测目标，返回地址可能使用不同的 IP 版本。'
                            : 'STUN labels identify the target. The returned address may use a different IP version.',
                        style: footnote,
                      )
                    : null,
                trailing: GlyphIcon(
                  _showDetails ? AppGlyphs.chevronUp : AppGlyphs.chevronDown,
                ),
                onPressed: () => setState(() => _showDetails = !_showDetails),
              ),
            ...checks,
          ],
        ),
        Padding(
          padding: const EdgeInsets.only(top: 12),
          child: TonalButton(
            key: const ValueKey('my_plan_privacy_probe_btn'),
            size: TonalButtonSize.bar,
            glyph: AppGlyphs.sync,
            label: probe.running
                ? strings.privacyProbeRunningLabel
                : strings.privacyProbeRunNowButton,
            onPressed: probe.running
                ? null
                : () =>
                      unawaited(ref.read(schedule.notifier).run(manual: true)),
          ),
        ),
        if (widget.session.grant == null)
          generateSection(
            title: strings.advancedPrivacySectionTitle,
            footer: strings.privacyPolicyFooter,
            last: true,
            items: [
              PopupAnchor(
                targetBuilder: (open) => DecorationListItem(
                  key: const ValueKey('my_plan_adv_stun_policy'),
                  separated: false,
                  title: Text(strings.stunPolicyTitle),
                  subtitle: Text(
                    strings.stunPolicyDescription(routing.stunPolicy),
                  ),
                  trailing: const GlyphIcon(AppGlyphs.chevronDown),
                  onPressed: open,
                ),
                popupBuilder: (_) => PopupMenu(
                  items: [
                    for (final policy in myPlanStunPolicies)
                      PopupMenuItem(
                        label: strings.stunPolicyDescription(policy),
                        checked: policy == routing.stunPolicy,
                        onPressed: () => unawaited(
                          _updateRouting(routing.copyWith(stunPolicy: policy)),
                        ),
                      ),
                  ],
                ),
              ),
              ListItem<String>.options(
                key: const ValueKey('my_plan_adv_cn_geoip_mode'),
                title: Text(strings.cnGeoipModeTitle),
                options: myPlanCnGeoipModes,
                value: routing.cnGeoipMode,
                textBuilder: strings.cnGeoipModeLabel,
                onChanged: (mode) => unawaited(
                  _updateRouting(routing.copyWith(cnGeoipMode: mode)),
                ),
              ),
              ListItem.toggle(
                key: const ValueKey('my_plan_adv_client_ipv6_toggle'),
                title: Text(strings.clientIpv6EnabledTitle),
                value: ref.watch(
                  patchClashConfigProvider.select((c) => c.ipv6),
                ),
                onChanged: (enabled) {
                  ref
                      .read(patchClashConfigProvider.notifier)
                      .update((state) => state.copyWith(ipv6: enabled));
                  unawaited(
                    _updateRouting(
                      routing.copyWith(clientIpv6Enabled: enabled),
                    ),
                  );
                },
              ),
              ListItem<int>.options(
                key: const ValueKey('my_plan_adv_privacy_interval'),
                title: Text(strings.privacyCheckIntervalTitle),
                options: myPlanPrivacyCheckIntervals,
                value: routing.privacyCheckIntervalHours,
                textBuilder: strings.privacyCheckIntervalLabel,
                onChanged: (hours) => unawaited(
                  _updateRouting(
                    routing.copyWith(privacyCheckIntervalHours: hours),
                  ),
                ),
              ),
              ListItem<String>.options(
                key: const ValueKey('my_plan_adv_isp_preference'),
                title: Text(strings.ispPreferenceTitle),
                options: myPlanIspPreferences,
                value: routing.ispPreference,
                textBuilder: strings.ispPreferenceLabel,
                onChanged: (isp) => unawaited(
                  _updateRouting(routing.copyWith(ispPreference: isp)),
                ),
              ),
            ],
          ),
      ],
    );
  }
}

class MyPlanTrafficProtectionBadge extends StatelessWidget {
  final String label;

  const MyPlanTrafficProtectionBadge({super.key, required this.label});

  @override
  Widget build(BuildContext context) {
    final cs = context.colorScheme;
    return DecoratedBox(
      decoration: ShapeDecoration(
        color: cs.error.withValues(alpha: 0.14),
        shape: AppShape.sm,
      ),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 1),
        child: Text(
          label,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: AppTextStyle.caption2
              .of(context, emphasized: true)
              .copyWith(color: cs.error),
        ),
      ),
    );
  }
}

class MyPlanNodeTelemetryText extends StatelessWidget {
  final MyPlanNodeSummary node;
  final TextStyle? style;
  final bool isZh;

  const MyPlanNodeTelemetryText({
    super.key,
    required this.node,
    this.style,
    required this.isZh,
  });

  @override
  Widget build(BuildContext context) {
    final cs = context.colorScheme;
    final baseStyle = (style ?? AppTextStyle.caption1.of(context)).toTabular;
    final baseColor = style?.color ?? cs.onSurfaceVariant;
    final tier = MyPlanTrafficThreshold.tierOfNode(node);
    final trafficColor = MyPlanTrafficThreshold.colorForTier(tier, cs);
    final pingPart = node.formatPingPart(isZh: isZh);
    final trafficPart = node.formatTrafficPart(isZh: isZh);
    final protection = node.protectionStatusLabel(isZh: isZh);

    final richText = Text.rich(
      TextSpan(
        style: baseStyle.copyWith(color: baseColor),
        children: [
          TextSpan(text: '$pingPart / '),
          TextSpan(
            text: trafficPart,
            style: baseStyle.copyWith(
              color: trafficColor,
              fontWeight: tier == MyPlanTrafficTier.normal
                  ? baseStyle.fontWeight
                  : FontWeight.w600,
            ),
          ),
        ],
      ),
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
    );

    if (protection == null) {
      return richText;
    }

    return Wrap(
      spacing: 6,
      runSpacing: 2,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: [
        richText,
        MyPlanTrafficProtectionBadge(label: protection),
      ],
    );
  }
}
