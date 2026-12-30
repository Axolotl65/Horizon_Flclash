import 'package:fl_clash/enum/enum.dart';
import 'package:fl_clash/providers/providers.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'state.dart';
import 'managed_surface.dart';

class PlanRouteFocus {
  const PlanRouteFocus(this.scene, this.part);
  final String scene;
  final String? part;
}

class _RouteFocus extends Notifier<PlanRouteFocus?> {
  @override
  PlanRouteFocus? build() {
    ref.watch(myPlanSessionProvider);
    ref.watch(currentProfileIdProvider);
    return null;
  }

  void select(PlanRouteFocus? focus) => state = focus;
}

final planRouteFocusProvider = NotifierProvider<_RouteFocus, PlanRouteFocus?>(
  _RouteFocus.new,
);

void openPlanRoute(WidgetRef ref, {String scene = 'Default', String? part}) {
  ref.read(planRouteFocusProvider.notifier).select(PlanRouteFocus(scene, part));
  ref
      .read(currentPageLabelProvider.notifier)
      .toPage(
        ref.read(horizonWorkspaceProvider) && ref.read(horizonAdvancedProvider)
            ? PageLabel.horizonRoutes
            : PageLabel.myPlan,
      );
}
