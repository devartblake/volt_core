import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:http/http.dart' as http;
import 'package:open_filex/open_filex.dart';
import 'package:path_provider/path_provider.dart';
import 'package:permission_handler/permission_handler.dart';

import '../../../core/app_version.dart';
import '../domain/app_release.dart';
import 'release_sources.dart';

class UpdateException implements Exception {
  const UpdateException(this.message);
  final String message;
  @override
  String toString() => message;
}

/// The part that talks to Android, replaceable in tests.
abstract class ApkInstaller {
  Future<bool> canInstall();
  Future<void> requestPermission();
  Future<void> open(String path);
}

class _OpenFileInstaller implements ApkInstaller {
  const _OpenFileInstaller();

  @override
  Future<bool> canInstall() => Permission.requestInstallPackages.isGranted;

  @override
  Future<void> requestPermission() async {
    await Permission.requestInstallPackages.request();
  }

  @override
  Future<void> open(String path) async {
    final r = await OpenFilex.open(path,
        type: 'application/vnd.android.package-archive');
    if (r.type != ResultType.done) {
      throw UpdateException('Could not start the installer: ${r.message}');
    }
  }
}

class _DigestSink implements Sink<Digest> {
  Digest? value;
  @override
  void add(Digest data) => value = data;
  @override
  void close() {}
}

/// Finds, downloads, verifies and installs a newer build.
///
/// Supabase private storage is tried first, then the public GitHub release. A
/// download is installed only if its SHA-256 matches the published one.
class AppUpdater {
  AppUpdater({
    required this.sources,
    Future<Directory> Function()? tempDir,
    this.installer = const _OpenFileInstaller(),
    http.Client? client,
  })  : _tempDir = tempDir ?? getTemporaryDirectory,
        _http = client ?? http.Client();

  final List<ReleaseSourceClient> sources;
  final Future<Directory> Function() _tempDir;
  final ApkInstaller installer;
  final http.Client _http;

  /// Every release newer than [installedBuild], best (highest build) first,
  /// one per source. A source that is down or empty is skipped.
  Future<List<AppRelease>> check({required int installedBuild}) async {
    final found = <AppRelease>[];
    for (final s in sources) {
      final r = await s.latest();
      if (r == null) continue;
      if (isNewerBuild(installedBuild: installedBuild, candidate: r.buildNumber)) {
        found.add(r);
      }
    }
    found.sort((a, b) => b.buildNumber.compareTo(a.buildNumber));
    return found;
  }

  /// Downloads the first release in [offers] that works (so a Supabase
  /// failure falls back to GitHub) and returns the verified file.
  Future<File> download(
    List<AppRelease> offers, {
    void Function(double)? onProgress,
  }) async {
    Object? last;
    for (final r in offers) {
      final src = sources.where((s) => s.kind == r.source);
      if (src.isEmpty) continue;
      try {
        return await _downloadFrom(src.first, r, onProgress);
      } catch (e) {
        last = e;
      }
    }
    if (last is UpdateException) throw last;
    throw const UpdateException(
        'Could not download the update. Check your connection and try again.');
  }

  Future<File> _downloadFrom(ReleaseSourceClient src, AppRelease r,
      void Function(double)? onProgress) async {
    final target = await src.downloadTarget(r);
    if (target == null) {
      throw const UpdateException('The update file is not available.');
    }
    final dir = await _tempDir();
    final file = File('${dir.path}${Platform.pathSeparator}${r.fileName}');
    if (await file.exists()) await file.delete();

    final req = http.Request('GET', target.url)..headers.addAll(target.headers);
    final res = await _http.send(req).timeout(const Duration(seconds: 30));
    if (res.statusCode != 200) {
      throw UpdateException('The download failed (${res.statusCode}).');
    }
    final total = res.contentLength ?? r.sizeBytes ?? 0;
    var got = 0;
    final sink = file.openWrite();
    final digestSink = _DigestSink();
    final hasher = sha256.startChunkedConversion(digestSink);
    try {
      await for (final chunk in res.stream) {
        sink.add(chunk);
        hasher.add(chunk);
        got += chunk.length;
        if (total > 0) onProgress?.call((got / total).clamp(0, 1).toDouble());
      }
    } finally {
      await sink.close();
    }
    hasher.close();
    if (digestSink.value?.toString() != r.sha256) {
      await file.delete();
      throw const UpdateException(
          'The downloaded file did not match its checksum, so it was discarded.');
    }
    return file;
  }

  /// Asks Android to install a verified file; Android shows its own confirm
  /// screen. Returns false when the "install unknown apps" switch is off (the
  /// settings page is opened so it can be turned on).
  Future<bool> install(File apk) async {
    if (!await installer.canInstall()) {
      await installer.requestPermission();
      if (!await installer.canInstall()) return false;
    }
    await installer.open(apk.path);
    return true;
  }
}

final appUpdaterProvider = Provider<AppUpdater>((ref) => AppUpdater(
      sources: [const SupabaseReleaseSource(), GithubReleaseSource()],
    ));

/// Newer builds on offer (empty when up to date), checked once per session and
/// again when invalidated. Android only; never throws.
final availableUpdatesProvider = FutureProvider<List<AppRelease>>((ref) async {
  if (!Platform.isAndroid) return const [];
  final v = await ref.watch(appVersionProvider.future);
  final installed = int.tryParse(v.build);
  if (installed == null) return const [];
  try {
    return await ref.read(appUpdaterProvider).check(installedBuild: installed);
  } catch (_) {
    return const [];
  }
});
