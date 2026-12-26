import 'package:fl_clash/my_plan/profile_integrity.dart';
import 'package:fl_clash/my_plan/managed_surface.dart';
import 'package:fl_clash/models/models.dart';
import 'package:fl_clash/enum/enum.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test(
    'ownership requires a matching profile and source, stale evidence cannot authorize writing',
    () {
      const profile = Profile(
        type: ProfileType.url,
        id: 4,
        label: 'Horizon',
        url: 'https://panel.example.test/sub/a',
        autoUpdateDuration: Duration.zero,
      );
      const baseline = MyPlanProfileBaseline(
        profileId: 4,
        url: 'https://panel.example.test/sub/a',
        label: 'Old label',
        yamlSha256: '',
        metaDigest: '',
        syncedAtIso: '',
        accountKey: 'owner',
      );
      HorizonOwnership check(
        Profile p,
        String? account, {
        String? source,
        MyPlanProfileBaseline? stored = baseline,
        bool hint = true,
      }) => horizonOwnership(
        profile: p,
        baseline: stored,
        account: account,
        subscription: source,
        hint: hint,
      );
      expect(check(profile, 'owner'), HorizonOwnership.current);
      expect(
        check(profile, 'other', source: profile.url),
        HorizonOwnership.bound,
      );
      expect(check(profile, null), HorizonOwnership.bound);
      expect(
        check(
          profile.copyWith(url: 'https://panel.example.test/sub/b'),
          'owner',
        ),
        HorizonOwnership.unverified,
      );
      expect(
        check(profile, 'owner', stored: null, hint: false),
        HorizonOwnership.ordinary,
      );
      expect(
        check(profile, 'owner', stored: null, source: profile.url),
        HorizonOwnership.current,
      );
    },
  );

  test(
    'isHorizonManagedProfile detects Horizon profiles and excludes third-party profiles',
    () {
      expect(
        isHorizonManagedProfile(
          profileId: 10,
          profileUrl: 'https://panel.example.test/api/sub/token',
          sessionServerHost: 'panel.example.test',
          managedProfileIds: const {},
          appliedProfileId: null,
          hasHorizonCfHeader: false,
        ),
        isTrue,
      );
      expect(
        isHorizonManagedProfile(
          profileId: 11,
          profileUrl: 'https://other.example.net/sub/abc',
          sessionServerHost: 'panel.example.test',
          managedProfileIds: const {11},
          appliedProfileId: null,
          hasHorizonCfHeader: false,
        ),
        isTrue,
      );
      expect(
        isHorizonManagedProfile(
          profileId: 12,
          profileUrl: 'https://other.example.net/config.yaml',
          sessionServerHost: 'panel.example.test',
          managedProfileIds: const {11},
          appliedProfileId: 11,
          hasHorizonCfHeader: true,
        ),
        isTrue,
      );
      expect(
        isHorizonManagedProfile(
          profileId: 99,
          profileUrl: 'https://thirdparty.example.org/clash.yaml',
          sessionServerHost: 'panel.example.test',
          managedProfileIds: const {10, 11},
          appliedProfileId: 10,
          hasHorizonCfHeader: false,
        ),
        isFalse,
      );
    },
  );
}
