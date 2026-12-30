import 'dart:async';

import 'package:fl_clash/enum/enum.dart';
import 'package:fl_clash/models/models.dart';
import 'package:fl_clash/providers/providers.dart';
import 'package:fl_clash/common/common.dart';
import 'package:fl_clash/common/window.dart';
import 'package:fl_clash/ui/ui.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:url_launcher/url_launcher.dart';

import 'cf_optimizer.dart';
import 'connect_access.dart';
import 'connect_protocol.dart';
import 'connect_pairing.dart';
import 'device_trust.dart';
import 'managed_surface.dart';
import 'models.dart';
import 'profile_integrity.dart';
import 'state.dart';
import 'subscription_sync.dart';

Future<void> openSubscriptionService(
  BuildContext context,
  WidgetRef ref, {
  bool legacy = false,
}) async {
  final zh = Localizations.localeOf(context).languageCode == 'zh';
  ConnectIntent parse(String input) {
    final host = input.trim().replaceFirst(RegExp(r'/app/?$|/$'), '');
    return ConnectIntent.manual(host.contains('://') ? host : 'https://$host');
  }

  final origin = await showFloatingDialog<String>(
    context: context,
    child: InputDialog(
      title: zh ? 'Horizon 服务地址' : 'Horizon service address',
      value: '',
      keyboardType: TextInputType.url,
      validator: (text) {
        try {
          parse(text ?? '');
          return null;
        } on FormatException {
          return zh
              ? '请输入 HTTPS 服务地址或登录首页网址'
              : 'Enter the HTTPS service or sign-in URL';
        }
      },
    ),
  );
  if (!context.mounted || origin == null) return;
  final intent = parse(origin);
  if (legacy) return _connect(ref, intent);
  final opened = await launchUrl(
    Uri.parse(intent.issuer).replace(path: '/app/'),
    mode: LaunchMode.externalApplication,
  );
  if (!opened && context.mounted) {
    await dialogs.showAlert(
      message: TextSpan(
        text: zh ? '无法打开登录网页' : 'Could not open the sign-in page',
      ),
    );
  }
}

Future<void> handleSubscriptionLink(
  BuildContext context,
  WidgetRef ref,
  Uri uri,
) async {
  final intent = ConnectIntent.tryParse(uri);
  if (intent == null) {
    await dialogs.showMessage(
      title: '无效的连接请求',
      message: const TextSpan(text: '请在网页重新发起连接。'),
    );
    return;
  }
  await _connect(ref, intent);
}

bool _connecting = false;
GlobalKey<ConnectPairingDialogState>? _pairingDialog;

// An expired web request has already been consumed. A user-initiated retry
// starts a new transaction on the confirmed issuer with fresh PKCE material.
Future<ConnectTokens?> authorizeWithRetry(
  ConnectClient client,
  ConnectIntent intent, {
  required Future<bool> Function(String) retry,
}) async {
  if (intent.pairing) throw const ConnectException('invalid_request');
  while (true) {
    try {
      return await client.authorize(intent);
    } on ConnectException catch (error) {
      if (error.code == 'cancelled' || error.code == 'access_denied') rethrow;
      if (!await retry(error.code)) return null;
      intent = ConnectIntent.manual(intent.issuer);
    }
  }
}

// Keep manual and pre-pairing links until the legacy browser flow retires.
Future<ConnectTokens?> _legacyAuthorization(
  ConnectClient client,
  ConnectIntent intent,
) async {
  final fromWeb = intent.request?.startsWith('tab_') == true;
  final allowed = await dialogs.showMessage(
    title: '确认订阅服务',
    message: TextSpan(text: intent.issuer),
    confirmText: fromWeb ? '继续，返回原网页确认' : '前往浏览器授权',
  );
  if (allowed != true) return null;
  void waiting() => dialogs.showBanner(
    fromWeb ? '请回到刚才的网页允许连接，点此取消' : '等待浏览器授权，点此取消',
    onTap: client.cancel,
  );
  waiting();
  return authorizeWithRetry(
    client,
    intent,
    retry: (code) async {
      unawaited(window?.show());
      final reason = switch (code) {
        'timeout' || 'invalid_grant' => '授权已超时或失效',
        'browser_failed' => '无法打开浏览器',
        'request_failed' => '暂时无法访问订阅服务',
        _ => '授权未完成',
      };
      final again = await dialogs.showMessage(
        title: reason,
        message: TextSpan(text: '将在 ${intent.issuer} 重新发起授权。'),
        confirmText: '重新连接',
      );
      if (again == true) waiting();
      return again == true;
    },
  );
}

Future<void> _connect(WidgetRef ref, ConnectIntent intent) async {
  if (ref.read(safeModeProvider)) return;
  if (_connecting) {
    if (intent.pairing) _pairingDialog?.currentState?.acceptResend(intent);
    return;
  }
  final container = ProviderScope.containerOf(ref.context, listen: false);
  final previous = container.read(myPlanSessionProvider);
  final selected = container.read(currentProfileIdProvider);
  _connecting = true;
  ConnectAccess? pending;
  var failure = '无法完成授权，请重新连接。';
  try {
    final client = ConnectClient();
    final old = previous?.grant;
    final ConnectAccess grant;
    if (intent.pairing && old != null && await old.reusePairing(intent)) {
      grant = old;
    } else {
      final tokens = intent.pairing
          ? await dialogs.showCommonDialog<ConnectTokens>(
              dismissible: false,
              child: ConnectPairingDialog(
                key: _pairingDialog = GlobalKey<ConnectPairingDialogState>(),
                intent: intent,
                client: client,
              ),
            )
          : await _legacyAuthorization(client, intent);
      if (tokens == null) return;
      grant = pending = ConnectAccess(client, tokens);
    }
    unawaited(window?.show());
    final reused = identical(old, grant);
    final prior = old?.closed == true ? null : previous;
    final session = MyPlanSession(
      server: Uri.parse(grant.issuer),
      username: grant.username,
      plan: null,
      grant: grant,
    );
    failure = '订阅下载或校验失败，原配置已保留。';
    final switching =
        previous != null &&
        (previous.server.toString() != grant.issuer ||
            old?.accountId != grant.accountId);
    if (switching || !intent.pairing) {
      final connect = await dialogs.showMessage(
        title: switching ? '切换订阅账号？' : '应用并连接？',
        message: TextSpan(
          text: switching
              ? '当前：${previous.username} · ${previous.server}\n切换到：${grant.username} · ${grant.issuer}\n新配置应用成功后将结束原账号的设备授权。'
              : '${grant.username} · ${grant.issuer}\n将下载此设备的配置并启用代理。原配置会保留。',
        ),
        confirmText: switching ? '切换并连接' : '应用并连接',
      );
      if (connect != true) return;
    }
    bool unchanged() =>
        container.read(myPlanSessionProvider) == prior &&
        container.read(currentProfileIdProvider) == selected;
    if (!unchanged()) throw const ConnectException('changed');
    final profile = container
        .read(profilesProvider.notifier)
        .labeled(
          Profile.normal(
            label: 'Horizon · ${session.server.host}',
            url: grant.profileUrl,
          ),
        );
    final sync = container.read(myPlanSubscriptionSyncProvider.notifier);
    final store = container.read(myPlanProfileIntegrityStoreProvider);
    String? revision;
    var reported = false;
    var activated = false;
    try {
      Future<Profile> fetch() async {
        while (true) {
          if (!unchanged()) throw const ConnectException('changed');
          try {
            final download = await sync.download(
              profile,
              importing: true,
              connecting: session,
              onPending: () => dialogs.showBanner('正在等待节点同步，原配置继续使用'),
              validate: container.read(coreHandlerProvider).validateProfile,
            );
            return download.profile;
          } on ConnectException catch (error) {
            if (error.code != 'nodes_pending' || grant.closed) rethrow;
            if (await dialogs.showMessage(
                  title: '节点尚未就绪',
                  message: const TextSpan(text: '原配置已保留，可以用当前授权重试下载。'),
                  confirmText: '重试下载',
                  cancelText: '放弃连接',
                ) !=
                true) {
              throw const ConnectException('cancelled');
            }
          }
        }
      }

      final downloaded = await fetch();
      revision = store.cached(profile.id)!.downloadedVersion;
      reported = await grant.report('downloaded', revision);
      if (grant.closed) throw const ConnectException('revoked');
      if (!unchanged()) throw const ConnectException('changed');
      failure = '无法启用新配置，请检查代理权限并重试。';
      await activateConnectedProfile(
        container,
        session,
        downloaded,
        prior,
        selected,
        revision,
      );
      activated = true;
      pending = null;
    } finally {
      if (!activated) {
        if (revision != null) await grant.report('failed', revision);
        await container
            .read(profilesActionProvider.notifier)
            .deleteProfile(profile.id);
        await store.remove(profile.id);
        await MyPlanCfHeaderCache.instance.remove(profile.id);
        sync.forget(profile.id);
      }
    }
    failure = '配置已应用，请在网页查看设备状态。';
    final trust = MyPlanDeviceTrustStore.instance;
    final remembered = reused || await trust.saveConnectedSession(grant);
    if (!remembered && !grant.closed) {
      dialogs.showBanner('本次连接有效，重启后需要重新授权。', level: BannerLevel.warning);
    }
    await trust.recordManagedProfileId(profile.id);
    if (!reused && old != null && !old.closed) unawaited(_endGrant(old));
    if (container.read(myPlanSessionProvider) != session) return;
    container
        .read(currentPageLabelProvider.notifier)
        .toPage(PageLabel.dashboard);
    if (reported) reported = await grant.report('applied', revision);
    while (!grant.closed && _ready(container, profile.id, revision)) {
      int? delay;
      try {
        delay =
            (await container
                    .read(coreHandlerProvider)
                    .testDelay(
                      TestDelayParams(
                        proxyName: 'PROXY',
                        testUrl: container.read(realTestUrlProvider(null)),
                        timeout: container
                            .read(appSettingProvider)
                            .delayTestTimeout,
                      ),
                    ))
                .value;
      } catch (_) {
        // A core exception leaves the profile applied and the test retryable.
        delay = null;
      }
      if (grant.closed || !_ready(container, profile.id, revision)) return;
      if (delay != null && delay > 0) {
        if (reported) reported = await grant.report('verified', revision);
        if (grant.closed || !_ready(container, profile.id, revision)) return;
        dialogs.showBanner(
          reported ? '已连接 · $delay ms' : '已连接 · $delay ms，网页状态未同步',
        );
        return;
      }
      if (await dialogs.showMessage(
            title: '配置已应用',
            message: const TextSpan(text: '线路测试未通过，可以稍后在首页重试。'),
            confirmText: '重新检测',
            cancelText: '稍后',
          ) !=
          true) {
        return;
      }
    }
  } on ConnectException catch (e) {
    if (e.code != 'cancelled') {
      dialogs.showBanner(switch (e.code) {
        'unsupported' => '服务暂不支持配对，请在网页选择旧版连接。',
        'request_failed' => '服务连接中断，请在网页核对设备状态后重新连接。',
        'invalid_response' => '无法核实订阅服务响应，请检查网页地址。',
        'access_denied' => '已拒绝授权',
        'timeout' => '授权超时，请重新连接。',
        'nodes_pending' => '节点尚未就绪，原配置已保留。请稍后从网页重新连接。',
        'revoked' => '授权已失效，请重新连接。',
        'changed' => '配置或账号已切换，请重新连接。',
        'rollback_failed' => '原配置恢复未确认，请在配置页检查并重新应用。',
        _ => failure,
      }, level: BannerLevel.warning);
    }
  } catch (_) {
    dialogs.showBanner(failure, level: BannerLevel.warning);
  } finally {
    _pairingDialog = null;
    _connecting = false;
    if (pending != null) await _endGrant(pending);
  }
}

Future<void> _endGrant(ConnectAccess grant) async {
  if (!await grant.revoke()) {
    dialogs.showBanner('本机连接已结束，请在网页确认撤销设备。', level: BannerLevel.warning);
  }
}

bool _ready(ProviderContainer c, int id, String revision) =>
    c.read(myPlanAppliedSubscriptionProvider) ==
        (profileId: id, version: revision) &&
    c.read(isStartProvider) &&
    !c.read(suspendProvider) &&
    c.read(effectiveOutboundModeProvider) != Mode.direct;

Future<void> activateConnectedProfile(
  ProviderContainer c,
  MyPlanSession session,
  Profile profile,
  MyPlanSession? previous,
  int? selected,
  String revision,
) async {
  final login = c.read(myPlanSessionProvider.notifier);
  final sync = c.read(myPlanSubscriptionSyncProvider.notifier);
  final setup = c.read(setupActionProvider.notifier);
  final running = c.read(isStartProvider);
  final oldSource = c.read(myPlanSubscriptionSourceProvider);
  try {
    login.signIn(session);
    c
        .read(myPlanSubscriptionSourceProvider.notifier)
        .accept(Uri.parse(profile.url));
    c.read(profilesProvider.notifier).put(profile);
    sync.selectForSetup(profile.id);
    final ok = running
        ? await setup.fullSetup()
        : await setup.setRunning(true, initialize: true);
    if (!ok ||
        !c.read(isStartProvider) ||
        c.read(myPlanAppliedSubscriptionProvider) !=
            (profileId: profile.id, version: revision)) {
      throw const ConnectException('not_applied');
    }
  } catch (_) {
    if (c.read(myPlanSessionProvider) == session) {
      if (previous == null) {
        login.signOut(session);
      } else {
        login.signIn(previous);
      }
      c.read(myPlanSubscriptionSourceProvider.notifier).accept(oldSource);
    }
    if (c.read(currentProfileIdProvider) == profile.id) {
      final old = c.read(profilesProvider).getProfile(selected);
      sync.selectForSetup(old?.id);
      if ((!running || old == null) &&
          c.read(isStartProvider) &&
          !await setup.setRunning(false)) {
        throw const ConnectException('rollback_failed');
      }
      if (old != null && !await setup.fullSetup()) {
        throw const ConnectException('rollback_failed');
      }
    }
    rethrow;
  }

  // Retain rollback files, but only the active copy should follow this device.
  if (session.grant?.profileUrl != profile.url) return;
  final store = c.read(myPlanProfileIntegrityStoreProvider);
  final account = myPlanAccountKey(session);
  for (final other in c.read(profilesProvider)) {
    if (!other.autoUpdate ||
        other.id == profile.id ||
        other.url != profile.url) {
      continue;
    }
    final baseline = store.cached(other.id);
    if (baseline?.url == profile.url && baseline?.accountKey == account) {
      c.read(profilesProvider.notifier).put(other.copyWith(autoUpdate: false));
    }
  }
}
