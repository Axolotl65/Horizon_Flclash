import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:fl_clash/common/common.dart';
import 'package:fl_clash/enum/enum.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:shared_preferences_platform_interface/method_channel_shared_preferences.dart';
import 'package:shared_preferences_platform_interface/shared_preferences_platform_interface.dart';

import 'ports.dart';

Future<SharedPreferences?> _safePortPreferences() async {
  if (Platform.environment.containsKey('FLUTTER_TEST') &&
      SharedPreferencesStorePlatform.instance
          is MethodChannelSharedPreferencesStore) {
    return null;
  }
  try {
    return await SharedPreferences.getInstance();
  } catch (_) {
    return null;
  }
}

const _optimizerPrefix = '${myPlanPortsPreferenceKey}_device_';

Future<MyPlanPortSettings> loadMyPlanPortSettings() async {
  try {
    final prefs = await _safePortPreferences();
    final raw = prefs?.getString(myPlanPortsPreferenceKey);
    if (raw == null) {
      return const MyPlanPortSettings();
    }
    final decoded = json.decode(raw);
    if (decoded is Map) {
      return MyPlanPortSettings.fromJson(
        Map<String, Object?>.from(decoded),
      ).copyWith(
        deviceOptimizers: {
          for (final key in prefs!.getKeys().where(
            (key) => key.startsWith(_optimizerPrefix),
          ))
            ?int.tryParse(key.substring(_optimizerPrefix.length)):
                CfOptimizerSettings.fromJson(jsonDecode(prefs.getString(key)!)),
        },
      );
    }
    return const MyPlanPortSettings();
  } catch (e) {
    commonPrint.log(
      'loadMyPlanPortSettings error ${e.toString()}',
      logLevel: LogLevel.warning,
    );
    return const MyPlanPortSettings();
  }
}

Future<void> saveMyPlanPortSettings(
  MyPlanPortSettings settings, {
  MyPlanPortSettings? previous,
}) async {
  try {
    final prefs = await _safePortPreferences();
    if (prefs == null) return;
    final writes = <Future<bool>>[];
    for (final id in {
      ...?previous?.deviceOptimizers.keys,
      ...settings.deviceOptimizers.keys,
    }) {
      final next = settings.deviceOptimizers[id];
      if (previous?.deviceOptimizers[id] == next) continue;
      final key = '$_optimizerPrefix$id';
      if (next == null) {
        writes.add(prefs.remove(key));
      } else {
        writes.add(prefs.setString(key, jsonEncode(next.toJson())));
      }
    }
    writes.add(
      prefs.setString(myPlanPortsPreferenceKey, json.encode(settings.toJson())),
    );
    await Future.wait(writes);
  } catch (e) {
    commonPrint.log(
      'saveMyPlanPortSettings error ${e.toString()}',
      logLevel: LogLevel.warning,
    );
  }
}

class MyPlanPortSettingsNotifier extends Notifier<MyPlanPortSettings> {
  final MyPlanPortSettings _initial;

  MyPlanPortSettingsNotifier([this._initial = const MyPlanPortSettings()]);

  @override
  MyPlanPortSettings build() => _initial;

  void hydrate(MyPlanPortSettings settings) {
    if (settings == state) {
      return;
    }
    state = settings;
  }

  void update(MyPlanPortSettings Function(MyPlanPortSettings) builder) {
    final next = builder(state);
    if (next == state) {
      return;
    }
    final previous = state;
    state = next;
    unawaited(saveMyPlanPortSettings(next, previous: previous));
  }
}

final myPlanPortSettingsProvider =
    NotifierProvider<MyPlanPortSettingsNotifier, MyPlanPortSettings>(
      MyPlanPortSettingsNotifier.new,
    );
