import 'package:collection/collection.dart';
import 'package:dio/dio.dart';

import 'routing_tree_models.dart';

enum MyPlanRoutingResult {
  rejected,
  unknown,
  different,
  importNeeded,
  modified,
  localFailed,
  updated,
}

class MyPlanRoutingSync {
  ({MyPlanRoutingTree tree, bool conflict})? _pending;
  MyPlanRoutingResult? result;

  Future<void> save(
    MyPlanRoutingTree next, {
    required Future<MyPlanRoutingTree> Function() write,
    required Future<MyPlanRoutingTree> Function() read,
    required void Function(MyPlanRoutingTree) accept,
    required Future<MyPlanRoutingResult> Function() updateLocal,
  }) async {
    result = null;
    MyPlanRoutingTree saved;
    try {
      saved = await write();
    } catch (error) {
      final status = error is DioException ? error.response?.statusCode : null;
      if (status != null &&
          status >= 400 &&
          status < 500 &&
          status != 408 &&
          status != 409) {
        result = MyPlanRoutingResult.rejected;
        return;
      }
      _pending = (tree: next, conflict: status == 409);
      await retry(read: read, accept: accept, updateLocal: updateLocal);
      return;
    }
    accept(saved);
    await _updateLocal(updateLocal);
  }

  // 版本冲突只刷新草稿基线。只有写入结果未知时才核对是否已经保存。
  Future<void> retry({
    required Future<MyPlanRoutingTree> Function() read,
    required void Function(MyPlanRoutingTree) accept,
    required Future<MyPlanRoutingResult> Function() updateLocal,
  }) async {
    final pending = _pending;
    if (pending != null) {
      MyPlanRoutingTree current;
      try {
        current = await read();
      } catch (_) {
        result = MyPlanRoutingResult.unknown;
        return;
      }
      _pending = null;
      accept(current);
      final patch = pending.tree.preferencePatch!;
      const eq = DeepCollectionEquality();
      final confirmed =
          !pending.conflict &&
          current.preferences!.confirms(patch) &&
          (!patch.containsKey('custom_rule_groups') ||
              eq.equals(
                current.customRuleGroups,
                pending.tree.customRuleGroups,
              ));
      if (!confirmed) {
        result = MyPlanRoutingResult.different;
        return;
      }
    }
    await _updateLocal(updateLocal);
  }

  Future<void> _updateLocal(
    Future<MyPlanRoutingResult> Function() update,
  ) async {
    try {
      result = await update();
    } catch (_) {
      result = MyPlanRoutingResult.localFailed;
    }
  }
}
