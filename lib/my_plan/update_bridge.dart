import 'package:dio/dio.dart';
import 'package:fl_clash/common/release_version.dart';

const horizonRepository = 'Axolotl65/Horizon_Flclash';

// Only official Horizon tags can become links. The API's URLs, assets and
// release notes never reach the dialog.
final class HorizonRelease {
  const HorizonRelease._(this.tag);

  final String tag;
  Uri get page =>
      Uri.https('github.com', '/$horizonRepository/releases/tag/$tag');

  static final _official = RegExp(
    r'^v(0|[1-9]\d*)\.(0|[1-9]\d*)\.(0|[1-9]\d*)-horizon\.([1-9]\d*)$',
  );

  static Future<HorizonRelease?> check(
    Dio client,
    ReleaseVersion installed,
  ) async {
    final response = await client.getUri<Object?>(
      Uri.https('api.github.com', '/repos/$horizonRepository/releases/latest'),
      options: Options(
        followRedirects: false,
        responseType: ResponseType.json,
        validateStatus: (status) => status == 200,
      ),
    );
    if (response.data case {
      'draft': false,
      'prerelease': false,
      'tag_name': final String tag,
    } when _official.hasMatch(tag)) {
      final remote = ReleaseVersion.tryParse(tag)!;
      return remote > installed ? HorizonRelease._(tag) : null;
    }
    throw const FormatException('Invalid Horizon release');
  }
}
