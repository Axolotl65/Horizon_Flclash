import 'dart:async';

import 'package:fl_clash/common/app_update.dart';
import 'package:fl_clash/common/request.dart';
import 'package:fl_clash/enum/enum.dart';
import 'package:fl_clash/models/profile.dart';
import 'package:fl_clash/providers/providers.dart';
import 'package:fl_clash/state.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'cf_auto_selection.dart';
import 'cf_optimizer.dart';
import 'cf_selection.dart';
import 'device_trust.dart';
import 'managed_surface.dart';
import 'models.dart';
import 'port_state.dart';
import 'ports.dart';
import 'state.dart';
import 'subscription_sync.dart';
import 'profile_integrity.dart';
import 'update_bridge.dart';

Future<void> myPlanBootstrap(ProviderContainer container) async {
  final ports = await loadMyPlanPortSettings();
  container.read(myPlanPortSettingsProvider.notifier).hydrate(ports);

  await wipeUntrustedMyPlanProfilesWithContainer(
    container,
    skipCoreEffect: true,
  );

  if (!container.read(safeModeProvider)) {
    final login = container.read(myPlanSessionProvider.notifier);
    await login.restoreConnectedSession(MyPlanDeviceTrustStore.instance);
  }
  await container.read(myPlanProfileIntegrityStoreProvider).allProfileIds();
  container.listen(myPlanManagedActiveProvider, (_, active) {
    if (active &&
        container.read(currentPageLabelProvider) == PageLabel.proxies) {
      container
          .read(currentPageLabelProvider.notifier)
          .toPage(PageLabel.dashboard);
    }
  }, fireImmediately: true);

  onProfileResponseHeaders = _handleProfileResponseHeaders;

  final updateBridge = HorizonUpdateBridge(container: container);
  request.updateSource = updateBridge;
  openReleasePageOverride = updateBridge.openReleasePage;

  registerMyPlanListeners(container);
  registerCfAutoSelection(container);
}

void registerMyPlanListeners(
  ProviderContainer container, {
  VoidCallback? onSessionAutoCheck,
}) {
  container.listen<MyPlanPortSettings>(myPlanPortSettingsProvider, (
    prev,
    next,
  ) {
    if (prev == next || container.read(safeModeProvider)) {
      return;
    }
    // The optimizer awaits applyProfile itself to distinguish failure and success.
    if (prev?.copyWith(cfPreferences: next.cfPreferences) == next) return;
    final setupAction = container.read(setupActionProvider.notifier);
    setupAction.applyProfileDebounce(silence: true);
    final prevForceRule =
        prev != null &&
        (prev.hasAnyEnabled ||
            prev.localRouting.hasActiveAndroidGlobalOverride);
    final nextForceRule =
        next.hasAnyEnabled || next.localRouting.hasActiveAndroidGlobalOverride;
    if (prevForceRule != nextForceRule) {
      unawaited(setupAction.updateConfigDebounce());
    }
  });

  void modeChanged(Mode? prev, Mode next) {
    if (prev == next || container.read(safeModeProvider)) {
      return;
    }
    final ports = container.read(myPlanPortSettingsProvider);
    final forceRuleMode =
        container.read(myPlanManagedActiveProvider) ||
        ports.hasAnyEnabled ||
        ports.localRouting.hasActiveAndroidGlobalOverride;
    if (forceRuleMode) {
      container
          .read(setupActionProvider.notifier)
          .applyProfileDebounce(silence: true);
    }
  }

  container.listen(
    patchClashConfigProvider.select((state) => state.mode),
    modeChanged,
  );
  container.listen(horizonModeProvider, modeChanged);

  container.listen(cfNetworkEpochProvider, (_, _) {
    final ports = container.read(myPlanPortSettingsProvider);
    final keep = ports.cfPreferences
        .where((c) => c.mode != CfMode.auto)
        .toList();
    if (keep.length == ports.cfPreferences.length) return;
    container
        .read(myPlanPortSettingsProvider.notifier)
        .update((state) => state.copyWith(cfPreferences: keep));
    if (!container.read(safeModeProvider)) {
      container
          .read(setupActionProvider.notifier)
          .applyProfileDebounce(silence: true);
    }
  });

  container.listen<List<Profile>>(profilesProvider, (prev, next) {
    if (prev == null) {
      return;
    }
    final nextUrls = {for (final profile in next) profile.id: profile.url};
    final removed = {
      for (final profile in prev)
        if (nextUrls[profile.id] != profile.url) profile.id,
    };
    if (removed.isEmpty) return;
    for (final id in removed) {
      container.read(myPlanSubscriptionSyncProvider.notifier).forget(id);
      unawaited(container.read(myPlanProfileIntegrityStoreProvider).remove(id));
      unawaited(MyPlanCfHeaderCache.instance.remove(id));
    }
    container
        .read(myPlanPortSettingsProvider.notifier)
        .update(
          (state) => state.copyWith(
            cfPreferences: state.cfPreferences
                .where((c) => !removed.contains(c.profileId))
                .toList(),
          ),
        );
  });

  var lastCheck = DateTime.now();
  container.listen(appVisibleProvider, (_, visible) {
    if (!visible ||
        container.read(myPlanSessionProvider) == null ||
        container.read(myPlanSessionProvider)?.grant != null ||
        !container.read(appSettingProvider).autoCheckUpdate ||
        DateTime.now().difference(lastCheck) < const Duration(hours: 6)) {
      return;
    }
    lastCheck = DateTime.now();
    unawaited(container.read(commonActionProvider.notifier).autoCheckUpdate());
  });

  var checkedSessionKey = '';
  container.listen<MyPlanSession?>(myPlanSessionProvider, (prev, next) {
    if (next == null || next.grant != null) {
      checkedSessionKey = '';
      return;
    }
    final sessionKey =
        '${next.server}|${next.username}|${next.userAccessToken}';
    final isNewSession =
        prev == null ||
        prev.server != next.server ||
        prev.username != next.username;
    if (!isNewSession || sessionKey == checkedSessionKey) {
      return;
    }
    if (!container.read(appSettingProvider).autoCheckUpdate) {
      return;
    }
    lastCheck = DateTime.now();
    checkedSessionKey = sessionKey;
    if (onSessionAutoCheck != null) {
      onSessionAutoCheck();
      return;
    }
    void runAutoCheck() {
      if (globalState.navigatorKey.currentContext != null) {
        unawaited(
          container.read(commonActionProvider.notifier).autoCheckUpdate(),
        );
      }
    }

    if (globalState.navigatorKey.currentContext != null) {
      runAutoCheck();
    } else {
      WidgetsBinding.instance.addPostFrameCallback((_) => runAutoCheck());
    }
  });
}

Future<void> _handleProfileResponseHeaders(
  int profileId,
  String url,
  Map<String, List<String>> headers,
) async {
  String? headerFirst(String targetName) {
    for (final entry in headers.entries) {
      if (entry.key.toLowerCase() == targetName && entry.value.isNotEmpty) {
        return entry.value.first;
      }
    }
    return null;
  }

  List<String>? headerAll(String targetName) {
    for (final entry in headers.entries) {
      if (entry.key.toLowerCase() == targetName) {
        return entry.value;
      }
    }
    return null;
  }

  final cfModeRaw = headerFirst(myPlanCfModeHeader);
  final cfProxiesRaw = headerAll(myPlanCfProxiesHeader);
  if (cfModeRaw != null || cfProxiesRaw != null) {
    await MyPlanCfHeaderCache.instance.save(
      profileId: profileId,
      url: url,
      metadata: MyPlanCfSubscriptionMetadata(
        mode: MyPlanCfSubscriptionMetadata.normalizeMode(cfModeRaw),
        proxies: MyPlanCfSubscriptionMetadata.parseProxyHeader(cfProxiesRaw),
        customCidrs: MyPlanCfSubscriptionMetadata.parseProxyHeader(
          headerAll(myPlanCfCidrsHeader),
        ),
      ),
    );
  } else {
    await MyPlanCfHeaderCache.instance.remove(profileId);
  }
}
