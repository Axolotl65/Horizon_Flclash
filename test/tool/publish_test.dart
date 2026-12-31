import 'dart:io';

import 'package:test/test.dart';
import 'package:yaml/yaml.dart';

import '../../tool/src/publish/prune.dart';
import '../../tool/src/publish/telegram.dart';

Map<String, dynamic> _release(
  String tag, {
  bool? prerelease,
  bool draft = false,
}) {
  return {
    'tag_name': tag,
    'prerelease': prerelease ?? tag.contains('-'),
    'draft': draft,
  };
}

void main() {
  group('prereleasesToPrune', () {
    final releases = [
      _release('v1.2.0-pre.3'),
      _release('v1.1.0'),
      _release('v1.2.0-pre.1'),
      _release('v1.2.0-rs.4'),
      _release('v1.2.0-pre.2+1'),
      _release('v1.2.0-rs.1'),
      _release('v1.2.0-pre.2'),
      _release('v1.0.0'),
      _release('v1.2.0-rs.3'),
    ];

    test('keeps the newest two prereleases of the published line', () {
      expect(prereleasesToPrune(releases, 'v1.2.0-pre.3'), [
        'v1.2.0-pre.2',
        'v1.2.0-pre.1',
      ]);
      expect(prereleasesToPrune(releases, 'v1.2.0-rs.4'), ['v1.2.0-rs.1']);
    });

    test('never deletes a stable release', () {
      final everything = [
        for (final tag in ['v1.2.0-pre.3', 'v1.2.0-rs.4', 'v1.2.0'])
          ...prereleasesToPrune([...releases, _release('v1.2.0')], tag),
      ];

      expect(everything, isNot(anyOf(contains('v1.1.0'), contains('v1.0.0'))));
      expect(everything, isNot(contains('v1.2.0')));
    });

    test('leaves a release GitHub does not flag as a prerelease', () {
      expect(
        prereleasesToPrune([
          _release('v1.2.0-pre.9', prerelease: false),
          _release('v1.2.0-pre.3'),
          _release('v1.2.0-pre.2'),
          _release('v1.2.0-pre.1'),
        ], 'v1.2.0-pre.3'),
        ['v1.2.0-pre.1'],
      );
    });

    test('leaves drafts and tags that are no release', () {
      expect(
        prereleasesToPrune([
          _release('v1.2.0-pre.3'),
          _release('v1.2.0-pre.2'),
          _release('v1.2.0-pre.1', draft: true),
          _release('nightly-pre', prerelease: true),
        ], 'v1.2.0-pre.3'),
        isEmpty,
      );
    });

    test('a stable release removes the prereleases below it', () {
      expect(
        prereleasesToPrune([
          ...releases,
          _release('v1.2.0'),
          _release('v1.2.1-pre.1'),
        ], 'v1.2.0'),
        ['v1.2.0-pre.3', 'v1.2.0-pre.2+1', 'v1.2.0-pre.2', 'v1.2.0-pre.1'],
      );
    });

    test('a stable release keeps the newer prereleases within the two', () {
      expect(
        prereleasesToPrune([
          _release('v1.3.0-pre.2'),
          _release('v1.3.0-pre.1'),
          _release('v1.2.1'),
        ], 'v1.2.1'),
        isEmpty,
      );
    });

    test('any prune removes the prereleases below a listed stable release', () {
      final late = [
        _release('v1.2.0'),
        _release('v1.2.0-pre.2'),
        _release('v1.2.0-pre.1'),
      ];

      expect(prereleasesToPrune(late, 'v1.2.0-pre.2'), ['v1.2.0-pre.1']);
      expect(
        prereleasesToPrune([...late, _release('v1.3.0-pre.1')], 'v1.3.0-pre.1'),
        ['v1.2.0-pre.2', 'v1.2.0-pre.1'],
      );
      expect(
        prereleasesToPrune([...late, _release('v1.2.0-rs.1')], 'v1.2.0-rs.1'),
        isEmpty,
      );
    });

    test('never deletes the release it was run for', () {
      expect(
        prereleasesToPrune([
          _release('v1.2.0-pre.5'),
          _release('v1.2.0-pre.4'),
          _release('v1.2.0-pre.3'),
        ], 'v1.2.0-pre.3'),
        isNot(contains('v1.2.0-pre.3')),
      );
    });

    test('refuses a tag that is no release', () {
      expect(() => prereleasesToPrune(releases, 'main'), throwsArgumentError);
    });
  });

  test('a release that cannot be deleted leaves the rest to be', () async {
    final tried = <String>[];

    final failed = await deleteReleases(['a', 'b', 'c'], (tag) async {
      tried.add(tag);
      return tag == 'b' ? 'release not found' : null;
    });

    expect(tried, ['a', 'b', 'c']);
    expect(failed, {'b': 'release not found'});
  });

  test('the Telegram post is a title and the release page alone', () {
    expect(telegramReleaseMessage('owner/repo', 'v1.2.0-pre.2+1'), {
      'chat_id': telegramChannel,
      'text':
          'FlClash v1.2.0-pre.2+1\n'
          'https://github.com/owner/repo/releases/tag/v1.2.0-pre.2+1',
    });
  });

  group('postToTelegram', () {
    late HttpServer server;
    HttpOverrides? overrides;

    setUp(() async {
      // A widget test in the same isolate leaves flutter_test's overrides,
      // which answer every request with 400.
      overrides = HttpOverrides.current;
      HttpOverrides.global = null;
      server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    });

    tearDown(() async {
      HttpOverrides.global = overrides;
      await server.close(force: true);
    });

    Uri api() => Uri.http('127.0.0.1:${server.port}');

    test('posts to the bot and takes an ok answer', () async {
      String? path;
      server.listen((request) async {
        path = request.uri.path;
        request.response.write('{"ok":true}');
        await request.response.close();
      });

      expect(await postToTelegram({'text': 'hi'}, '1:token', api: api()), null);
      expect(path, '/bot1:token/sendMessage');
    });

    test('gives up on a bot that never answers', () async {
      server.listen((_) {});

      expect(
        await postToTelegram(
          {'text': 'hi'},
          '1:token',
          api: api(),
          timeout: const Duration(milliseconds: 200),
        ),
        startsWith('Telegram could not be reached'),
      );
    }, timeout: const Timeout(Duration(seconds: 10)));

    test('reports a dropped connection without the token', () async {
      server.listen((request) async {
        final socket = await request.response.detachSocket(writeHeaders: false);
        socket.destroy();
      });

      final problem = await postToTelegram(
        {'text': 'hi'},
        '1:secret',
        api: api(),
      );

      expect(problem, startsWith('Telegram could not be reached'));
      expect(problem, isNot(contains('secret')));
    });
  });

  test('Validated tags fan out to Ubuntu and Codemagic before Windows', () {
    final workflow =
        loadYaml(File('.github/workflows/build.yaml').readAsStringSync())
            as YamlMap;
    expect(workflow['on'], {
      'push': {
        'tags': ['v[0-9]+.[0-9]+.[0-9]+-horizon.[0-9]+'],
      },
    });
    expect(workflow['env']['TAG'], r'${{ github.ref_name }}');
    final jobs = workflow['jobs'] as YamlMap;
    expect(jobs['windows']['with']['tag'], r'${{ github.ref_name }}');
    expect(
      jobs['windows']['with']['build_number'],
      r'${{ needs.build.outputs.build_number }}',
    );
    expect(jobs.keys, ['prepare', 'build', 'macos', 'windows']);
    expect(jobs['build']['needs'], 'prepare');
    final mac = jobs['macos'];
    expect(mac['needs'], 'prepare');
    expect(mac['environment']['name'], 'codemagic');
    expect(mac['steps'].last['with']['name'], 'macos-arm64');
    final bridge = mac['steps'].singleWhere(
      (step) =>
          (step['run'] as String?)?.contains('codemagic_macos.py') == true,
    );
    expect(
      bridge['env']['BUILD_NUMBER'],
      r'${{ needs.prepare.outputs.build_number }}',
    );
    expect(
      bridge['env']['CODEMAGIC_API_TOKEN'],
      r'${{ secrets.CODEMAGIC_API_TOKEN }}',
    );
    expect(jobs['windows']['needs'], 'build');
    expect(jobs['windows']['uses'], './.github/workflows/windows.yaml');
    expect(jobs['windows']['with']['input_run'], r'${{ github.run_id }}');
    expect(
      jobs['windows']['with']['core_sha256'],
      r'${{ needs.build.outputs.core_sha256 }}',
    );
    final native =
        loadYaml(File('.github/workflows/windows.yaml').readAsStringSync())
            as YamlMap;
    for (final config in [workflow, native]) {
      expect(config['permissions'], {'contents': 'read', 'actions': 'read'});
    }
    final manual = native['on']['workflow_dispatch']['inputs'];
    expect(manual['candidate_sha256']['required'], isTrue);
    final steps = native['jobs']['native']['steps'] as YamlList;
    final assembly = steps.singleWhere(
      (step) =>
          (step['run'] as String?)?.contains('tool/package.dart windows') ==
          true,
    );
    expect(assembly['if'], "github.event_name == 'push'");
    expect(jobs['build']['runs-on'], startsWith('ubuntu-'));
    expect(jobs['build']['strategy'], isNull);
    expect(
      [
        for (final step in jobs['build']['steps'] as YamlList)
          if ((step['uses'] as String?)?.startsWith(
                'actions/upload-artifact@',
              ) ==
              true)
            step['with']['name'],
      ],
      ['linux-amd64', 'android-arm64-unsigned', 'windows-amd64-inputs'],
    );
  });
}
