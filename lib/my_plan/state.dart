import 'dart:async';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:fl_clash/providers/providers.dart' show appVisibleProvider;
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'api.dart';
import 'cf_optimizer.dart';
import 'device_trust.dart';
import 'models.dart';
import 'privacy_probe.dart';
import 'profile_api.dart';
import 'routing_tree_models.dart';

final myPlanRepositoryProvider = Provider<MyPlanRepository>((ref) {
  final grant = ref.watch(myPlanSessionProvider.select((s) => s?.grant));
  if (grant == null) throw StateError('Device authorization required');
  return MyPlanApi(grant.dio);
});

final myPlanProfileCacheStoreProvider = Provider<MyPlanProfileCacheStore>(
  (ref) => const SharedPreferencesProfileCacheStore(),
);

final myPlanProfileRepositoryProvider = Provider<MyPlanProfileRepository>((
  ref,
) {
  final grant = ref.watch(myPlanSessionProvider.select((s) => s?.grant));
  if (grant == null) throw StateError('Device authorization required');
  return MyPlanProfileApi(
    grant.dio,
    cacheStore: ref.watch(myPlanProfileCacheStoreProvider),
  );
});

class MyPlanSessionNotifier extends Notifier<MyPlanSession?> {
  @override
  MyPlanSession? build() => null;

  MyPlanSession? _restored;
  MyPlanSession? get restoredSession => _restored;
  bool _canRestore = true;

  void cancelRestore() {
    _restored = null;
    _canRestore = false;
  }

  Future<void> restoreConnectedSession(MyPlanDeviceTrustStore store) async {
    if (!_canRestore) return;
    final saved = await store.restoreConnectedSession();
    if (!_canRestore || !ref.mounted || saved == null) return;
    signIn(saved);
    _restored = saved;
  }

  void signIn(MyPlanSession session) {
    cancelRestore();
    session.grant?.onExpired = () {
      if (ref.mounted && state == session) {
        ref.read(myPlanLocalWorkspaceModeProvider.notifier).clear();
        signOut(session);
      }
    };
    state = session;
  }

  void signOut([MyPlanSession? expectedSession]) {
    final session = state;
    if (expectedSession != null && session != expectedSession) {
      return;
    }
    cancelRestore();
    final grant = session?.grant;
    if (grant != null) {
      grant.onExpired = null;
      // A provisional grant is still needed to roll back a failed activation.
      if (grant.onCredentialsChanged != null) unawaited(grant.closeLocal());
    }
    state = null;
  }
}

final myPlanSessionProvider =
    NotifierProvider<MyPlanSessionNotifier, MyPlanSession?>(
      MyPlanSessionNotifier.new,
    );

class MyPlanLocalWorkspaceModeNotifier extends Notifier<String?> {
  @override
  String? build() => null;

  void setMode(String? mode) {
    if (mode == 'basic' || mode == 'advanced') {
      state = mode;
    } else {
      state = null;
    }
  }

  void clear() {
    state = null;
  }
}

final myPlanLocalWorkspaceModeProvider =
    NotifierProvider<MyPlanLocalWorkspaceModeNotifier, String?>(
      MyPlanLocalWorkspaceModeNotifier.new,
    );

class _SubscriptionSource extends Notifier<Uri?> {
  @override
  Uri? build() {
    ref.watch(myPlanSessionProvider);
    return null;
  }

  void accept(Uri? url) => state = url;
}

final myPlanSubscriptionSourceProvider =
    NotifierProvider<_SubscriptionSource, Uri?>(_SubscriptionSource.new);

final myPlanDashboardProvider = FutureProvider.autoDispose
    .family<MyPlanDashboard, MyPlanSession>((ref, session) {
      final cancelToken = CancelToken();
      ref.onDispose(cancelToken.cancel);
      // Refresh the shared dashboard only while in use. Keep routing drafts
      // and the applied subscription independent from traffic observations.
      if (session.grant != null) {
        var due = false;
        final timer = Timer(const Duration(minutes: 1), () {
          due = true;
          if (ref.read(appVisibleProvider)) ref.invalidateSelf();
        });
        ref.onDispose(timer.cancel);
        ref.listen(appVisibleProvider, (_, visible) {
          if (visible && due) ref.invalidateSelf();
        });
      }
      return ref
          .watch(myPlanRepositoryProvider)
          .dashboard(session, cancelToken: cancelToken)
          .then((dashboard) {
            if (ref.mounted && ref.read(myPlanSessionProvider) == session) {
              ref
                  .read(myPlanSubscriptionSourceProvider.notifier)
                  .accept(dashboard.mihomoSubscriptionUrl);
            }
            return dashboard;
          });
    }, retry: (_, _) => null);

final myPlanPreferencesProvider = FutureProvider.autoDispose
    .family<MyPlanWorkspacePreference, MyPlanSession>((ref, session) {
      final cancelToken = CancelToken();
      ref.onDispose(cancelToken.cancel);
      return ref
          .watch(myPlanRepositoryProvider)
          .preferences(session, cancelToken: cancelToken);
    }, retry: (_, _) => null);

final myPlanClientChainProvider = FutureProvider.autoDispose
    .family<MyPlanClientChain, MyPlanSession>((ref, session) {
      final cancelToken = CancelToken();
      ref.onDispose(cancelToken.cancel);
      return ref
          .watch(myPlanRepositoryProvider)
          .clientChain(session, cancelToken: cancelToken);
    }, retry: (_, _) => null);

final myPlanConnectionMethodsProvider = FutureProvider.autoDispose
    .family<List<MyPlanNodePlans>, MyPlanSession>((ref, session) {
      final cancelToken = CancelToken();
      ref.onDispose(cancelToken.cancel);
      return ref
          .watch(myPlanRepositoryProvider)
          .connectionMethods(session, cancelToken: cancelToken);
    }, retry: (_, _) => null);

final myPlanSmartRoutingProvider = FutureProvider.autoDispose
    .family<MyPlanSmartRouting, MyPlanSession>((ref, session) {
      final cancelToken = CancelToken();
      ref.onDispose(cancelToken.cancel);
      return ref
          .watch(myPlanRepositoryProvider)
          .smartRouting(session, cancelToken: cancelToken);
    }, retry: (_, _) => null);

class MyPlanRoutingTreeNotifier extends AsyncNotifier<MyPlanRoutingTree> {
  MyPlanRoutingTreeNotifier(this.session);

  final MyPlanSession session;

  @override
  Future<MyPlanRoutingTree> build() {
    final cancelToken = CancelToken();
    ref.onDispose(cancelToken.cancel);
    return ref
        .watch(myPlanRepositoryProvider)
        .routingTree(session, cancelToken: cancelToken);
  }

  void accept(MyPlanRoutingTree tree) => state = AsyncData(tree);
}

final myPlanRoutingTreeProvider = AsyncNotifierProvider.autoDispose
    .family<MyPlanRoutingTreeNotifier, MyPlanRoutingTree, MyPlanSession>(
      MyPlanRoutingTreeNotifier.new,
      retry: (_, _) => null,
    );

final myPlanExternalNodesProvider = FutureProvider.autoDispose
    .family<List<MyPlanExternalNode>, MyPlanSession>((ref, session) {
      final cancelToken = CancelToken();
      ref.onDispose(cancelToken.cancel);
      return ref
          .watch(myPlanRepositoryProvider)
          .listExternalNodes(session, cancelToken: cancelToken);
    }, retry: (_, _) => null);

final myPlanCfHeaderMetaProvider = FutureProvider.autoDispose
    .family<MyPlanCfSubscriptionMetadata?, ({int profileId, String? url})>((
      ref,
      key,
    ) {
      return MyPlanCfHeaderCache.instance.load(key.profileId, url: key.url);
    });

final myPlanRoutingProfilesProvider = FutureProvider.autoDispose
    .family<MyPlanProfileListResult, MyPlanSession>((ref, session) {
      final cancelToken = CancelToken();
      ref.onDispose(cancelToken.cancel);
      return ref
          .watch(myPlanProfileRepositoryProvider)
          .listProfiles(session, cancelToken: cancelToken);
    }, retry: (_, _) => null);

final myPlanPrivacyAuditProvider = FutureProvider.autoDispose
    .family<MyPlanPrivacyAuditReport, MyPlanSession>((ref, session) {
      final cancelToken = CancelToken();
      ref.onDispose(cancelToken.cancel);
      return ref
          .watch(myPlanRepositoryProvider)
          .latestPrivacyAudit(session, cancelToken: cancelToken);
    }, retry: (_, _) => null);

final myPlanPrivacyProbeRunnerProvider = Provider<MyPlanPrivacyProbeRunner>(
  (ref) => const MyPlanPrivacyProbeRunner(),
);

final myPlanPrivacyProbeAutoStartProvider = Provider<bool>(
  (ref) => !Platform.environment.containsKey('FLUTTER_TEST'),
);
