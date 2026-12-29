import 'package:fl_clash/my_plan/cf_snapshot.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test(
    'expanded domains share deadlines with static addresses without truncating them',
    () {
      const key = 'x-horizon-cf-candidates';
      const later = '2099-01-01T00:00:00Z';
      final data = {
        'revision': 'edge',
        'domains': [
          {'name': 'edge.example', 'expires_at': later},
        ],
        'addresses': <Map<String, String>>[],
      };
      final empty = CfSnapshot.fromConfig({key: data});
      expect(empty.hasDomains, isTrue);
      expect(empty.active, isEmpty);
      data['addresses'] = [
        {'ip': '2001:db8::1', 'expires_at': later},
        for (int i = 1; i <= 72; i++) {'ip': '192.0.2.$i', 'expires_at': later},
        {'ip': '2001:db8::1', 'expires_at': '2000-01-01T00:00:00Z'},
      ];
      final snapshot = CfSnapshot.fromConfig({key: data});
      expect(snapshot.active, hasLength(73));
      expect(snapshot.allows('192.0.2.72', '2001:db8::1'), isTrue);
      expect(snapshot.firstExpiry(null, '2001:db8::1'), DateTime.parse(later));
    },
  );
}
