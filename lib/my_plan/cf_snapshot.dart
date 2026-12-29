import 'dart:io';

/// Absent allows normal DNS discovery. An explicit empty or unusable snapshot
/// retires all managed automatic choices, without touching manual pins.
class CfSnapshot {
  final Map<String, DateTime>? _addresses;

  // The core expands managed domains on the physical network. Refresh before
  // a new screening round so the trial sees the same batch of DNS answers.
  final bool hasDomains;
  final String? revision;

  const CfSnapshot._(this._addresses, [this.hasDomains = false, this.revision]);

  static String? _key(String value) {
    final ip = InternetAddress.tryParse(value);
    return ip == null
        ? null
        : InternetAddress.fromRawAddress(ip.rawAddress).address;
  }

  factory CfSnapshot.fromConfig(Map raw) {
    const key = 'x-horizon-cf-candidates';
    if (!raw.containsKey(key)) return const CfSnapshot._(null);
    final data = raw[key];
    final eligible = <String, DateTime>{};
    final hasDomains =
        data is Map &&
        data['domains'] is List &&
        (data['domains'] as List).isNotEmpty;
    if (data is Map &&
        data['revision'] is String &&
        (data['revision'] as String).isNotEmpty &&
        data['addresses'] is List) {
      for (final row in (data['addresses'] as List).take(
        hasDomains ? 144 : 72,
      )) {
        if (row is! Map ||
            row['ip'] is! String ||
            row['expires_at'] is! String) {
          continue;
        }
        final ip = _key(row['ip']);
        final expiry = DateTime.tryParse(row['expires_at']);
        if (ip != null &&
            expiry != null &&
            expiry.isUtc &&
            (eligible[ip] == null || expiry.isAfter(eligible[ip]!))) {
          eligible[ip] = expiry;
        }
      }
    }
    return CfSnapshot._(
      eligible,
      hasDomains,
      data is Map && data['revision'] is String
          ? data['revision'] as String
          : null,
    );
  }

  List<String>? get active {
    final now = DateTime.now();
    return _addresses?.entries
        .where((e) => e.value.isAfter(now))
        .map((e) => e.key)
        .toList();
  }

  bool allows(String? upload, String? download) {
    final now = DateTime.now();
    return _addresses == null ||
        [
          upload,
          download,
        ].nonNulls.every((ip) => _addresses[_key(ip)]?.isAfter(now) == true);
  }

  DateTime? firstExpiry(String? upload, String? download) {
    final times = [
      for (final ip in [upload, download].nonNulls) ?_addresses?[_key(ip)],
    ]..sort();
    return times.firstOrNull;
  }
}
