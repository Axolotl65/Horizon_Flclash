import 'dart:io';

import 'package:flutter/services.dart';

/// No network names or addresses cross the channel. A platform without a
/// reliable path-cost signal always gets the smaller budget.
typedef CfNetworkCost = ({int epoch, bool unmetered});

const cfPathChannel = MethodChannel('fl_clash/cf_path');

Future<CfNetworkCost?> cfNetworkCost() async {
  if (!Platform.isMacOS) return null;
  try {
    final path = await cfPathChannel.invokeMapMethod<String, Object?>('cost');
    if (path case {
      'epoch': final int epoch,
      'unmetered': final bool unmetered,
    }) {
      return (epoch: epoch, unmetered: unmetered);
    }
    return null;
  } on MissingPluginException {
    return null;
  } on PlatformException {
    return null;
  }
}

class CfTrialBudget {
  CfTrialBudget({
    required bool first,
    required this.network,
    this.stalled = false,
  }) : large = first && network?.unmetered == true;

  final CfNetworkCost? network;
  final bool large;
  final bool stalled;
  int _read = 0;
  int get remaining => (large ? 25000000 : 448 * 1024) - _read;

  // At most 112 edge observations (two requests each) and 16 chain samples.
  int get screenRequests => large
      ? 224
      : stalled
      ? 12
      : 48;

  void charge(int bytes, int reserved) {
    if (bytes < 0 || bytes > reserved || reserved > remaining) {
      throw const FormatException('Invalid CF probe body accounting');
    }
    _read += bytes;
  }
}
