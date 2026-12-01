import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:voltcore/modules/app_update/domain/app_release.dart';
import 'package:voltcore/modules/app_update/infra/app_updater.dart';
import 'package:voltcore/modules/app_update/infra/release_sources.dart';

class _Source implements ReleaseSourceClient {
  _Source(this.kind, this.release, {this.url = 'https://example.test/a.apk'});

  @override
  final ReleaseSource kind;
  final AppRelease? release;
  final String? url;

  @override
  Future<AppRelease?> latest() async => release;

  @override
  Future<DownloadTarget?> downloadTarget(AppRelease r) async => url == null
      ? null
      : (url: Uri.parse(url!), headers: const <String, String>{});
}

class _Installer implements ApkInstaller {
  _Installer({this.allowed = true});
  bool allowed;
  bool asked = false;
  String? opened;

  @override
  Future<bool> canInstall() async => allowed;
  @override
  Future<void> requestPermission() async => asked = true;
  @override
  Future<void> open(String path) async => opened = path;
}

AppRelease _rel(ReleaseSource s, int build, String sha) => AppRelease(
      versionName: '0.9.1',
      buildNumber: build,
      sha256: sha,
      source: s,
    );

String _sha(List<int> b) => sha256.convert(b).toString();

void main() {
  late Directory tmp;
  final bytes = utf8.encode('pretend this is an apk');

  setUp(() => tmp = Directory.systemTemp.createTempSync('upd'));
  tearDown(() => tmp.deleteSync(recursive: true));

  AppUpdater updater(List<ReleaseSourceClient> s, http.Client c,
          {ApkInstaller? installer}) =>
      AppUpdater(
        sources: s,
        client: c,
        tempDir: () async => tmp,
        installer: installer ?? _Installer(),
      );

  group('helpers', () {
    test('newer build only', () {
      expect(isNewerBuild(installedBuild: 5, candidate: 6), isTrue);
      expect(isNewerBuild(installedBuild: 5, candidate: 5), isFalse);
      expect(isNewerBuild(installedBuild: 5, candidate: 4), isFalse);
    });

    test('cleanSha256 accepts hash and "hash  file" text only', () {
      final h = 'a' * 64;
      expect(cleanSha256(h.toUpperCase()), h);
      expect(cleanSha256('$h  voltcore-0.9.1+101.apk\n'), h);
      expect(cleanSha256('nope'), isNull);
      expect(cleanSha256(null), isNull);
      expect(cleanSha256(''), isNull);
    });

    test('parseApkName', () {
      final p = parseApkName('voltcore-0.9.1+101.apk')!;
      expect(p.version, '0.9.1');
      expect(p.build, 101);
      expect(parseApkName('app-release.apk'), isNull);
    });
  });

  group('GitHub release parsing', () {
    Map<String, dynamic> json({bool withSha = true, bool draft = false}) => {
          'draft': draft,
          'prerelease': false,
          'body': 'Fixes',
          'assets': [
            {
              'name': 'voltcore-0.9.1+101.apk',
              'browser_download_url': 'https://gh.test/a.apk',
              'size': 10,
            },
            if (withSha)
              {
                'name': 'voltcore-0.9.1+101.apk.sha256',
                'browser_download_url': 'https://gh.test/a.sha',
              },
          ],
        };

    test('reads the apk and its checksum', () async {
      final r = await parseGithubRelease(json(),
          fetchText: (_) async => '${'b' * 64}  voltcore-0.9.1+101.apk');
      expect(r!.buildNumber, 101);
      expect(r.sha256, 'b' * 64);
      expect(r.source, ReleaseSource.github);
      expect(r.downloadUrl, 'https://gh.test/a.apk');
    });

    test('no checksum asset, bad checksum or a draft means no offer',
        () async {
      Future<String?> good(String _) async => 'b' * 64;
      expect(await parseGithubRelease(json(withSha: false), fetchText: good),
          isNull);
      expect(await parseGithubRelease(json(), fetchText: (_) async => 'junk'),
          isNull);
      expect(await parseGithubRelease(json(draft: true), fetchText: good),
          isNull);
    });
  });

  group('check', () {
    test('offers only newer builds, best first, skipping empty sources',
        () async {
      final u = updater([
        _Source(ReleaseSource.supabase, _rel(ReleaseSource.supabase, 101, 'x')),
        _Source(ReleaseSource.github, _rel(ReleaseSource.github, 102, 'x')),
      ], MockClient((_) async => http.Response('', 404)));
      final offers = await u.check(installedBuild: 100);
      expect(offers.map((o) => o.buildNumber), [102, 101]);
      expect(await u.check(installedBuild: 102), isEmpty);
      final none = updater([_Source(ReleaseSource.supabase, null)],
          MockClient((_) async => http.Response('', 404)));
      expect(await none.check(installedBuild: 1), isEmpty);
    });
  });

  group('download', () {
    test('saves the file when the checksum matches', () async {
      final u = updater(
        [_Source(ReleaseSource.supabase, null)],
        MockClient((_) async => http.Response.bytes(bytes, 200)),
      );
      final seen = <double>[];
      final f = await u.download(
          [_rel(ReleaseSource.supabase, 101, _sha(bytes))],
          onProgress: seen.add);
      expect(f.readAsBytesSync(), bytes);
      expect(seen.last, 1);
    });

    test('a wrong checksum deletes the file and is refused', () async {
      final u = updater(
        [_Source(ReleaseSource.supabase, null)],
        MockClient((_) async => http.Response.bytes(bytes, 200)),
      );
      await expectLater(
        u.download([_rel(ReleaseSource.supabase, 101, 'c' * 64)]),
        throwsA(isA<UpdateException>()),
      );
      expect(tmp.listSync(), isEmpty);
    });

    test('falls back to GitHub when the Supabase download fails', () async {
      final u = updater(
        [
          _Source(ReleaseSource.supabase, null, url: 'https://sb.test/a.apk'),
          _Source(ReleaseSource.github, null, url: 'https://gh.test/a.apk'),
        ],
        MockClient((req) async => req.url.host == 'sb.test'
            ? http.Response('nope', 500)
            : http.Response.bytes(bytes, 200)),
      );
      final f = await u.download([
        _rel(ReleaseSource.supabase, 101, _sha(bytes)),
        _rel(ReleaseSource.github, 101, _sha(bytes)),
      ]);
      expect(f.readAsBytesSync(), bytes);
    });

    test('fails with a clear message when every source fails', () async {
      final u = updater(
        [_Source(ReleaseSource.supabase, null)],
        MockClient((_) async => http.Response('', 500)),
      );
      await expectLater(
        u.download([_rel(ReleaseSource.supabase, 101, _sha(bytes))]),
        throwsA(isA<UpdateException>()),
      );
    });
  });

  group('install', () {
    test('opens the installer when allowed', () async {
      final inst = _Installer();
      final u = updater([], MockClient((_) async => http.Response('', 200)),
          installer: inst);
      final f = File('${tmp.path}/x.apk')..writeAsBytesSync(bytes);
      expect(await u.install(f), isTrue);
      expect(inst.opened, f.path);
    });

    test('asks for the permission and does not install while it is off',
        () async {
      final inst = _Installer(allowed: false);
      final u = updater([], MockClient((_) async => http.Response('', 200)),
          installer: inst);
      final f = File('${tmp.path}/x.apk')..writeAsBytesSync(bytes);
      expect(await u.install(f), isFalse);
      expect(inst.asked, isTrue);
      expect(inst.opened, isNull);
    });
  });
}
