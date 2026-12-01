import 'dart:convert';

import 'package:http/http.dart' as http;
import 'package:supabase_flutter/supabase_flutter.dart';

import '../domain/app_release.dart';

typedef DownloadTarget = ({Uri url, Map<String, String> headers});

/// Somewhere the newest build can be found.
abstract class ReleaseSourceClient {
  ReleaseSource get kind;

  /// The newest release, or null when there is none or it cannot be read.
  /// Never throws.
  Future<AppRelease?> latest();

  /// A URL the APK can be downloaded from right now (plus headers if needed).
  Future<DownloadTarget?> downloadTarget(AppRelease release);
}

/// Private Supabase storage: signed-in users only. Tried first.
class SupabaseReleaseSource implements ReleaseSourceClient {
  const SupabaseReleaseSource();

  static const String table = 'app_releases';
  static const String bucket = 'app-releases';

  @override
  ReleaseSource get kind => ReleaseSource.supabase;

  @override
  Future<AppRelease?> latest() async {
    try {
      final rows = await Supabase.instance.client
          .from(table)
          .select(
              'version_name,build_number,sha256,size_bytes,notes,storage_path')
          .eq('platform', 'android')
          .order('build_number', ascending: false)
          .limit(1)
          .timeout(const Duration(seconds: 10));
      if (rows.isEmpty) return null;
      final m = Map<String, dynamic>.from(rows.first);
      final sha = cleanSha256(m['sha256']?.toString());
      final path = m['storage_path']?.toString() ?? '';
      final build = int.tryParse(m['build_number']?.toString() ?? '');
      if (sha == null || path.isEmpty || build == null) return null;
      return AppRelease(
        versionName: m['version_name']?.toString() ?? '',
        buildNumber: build,
        sha256: sha,
        source: ReleaseSource.supabase,
        sizeBytes: int.tryParse(m['size_bytes']?.toString() ?? ''),
        notes: m['notes']?.toString() ?? '',
        storagePath: path,
      );
    } catch (_) {
      return null;
    }
  }

  @override
  Future<DownloadTarget?> downloadTarget(AppRelease release) async {
    try {
      final signed = await Supabase.instance.client.storage
          .from(bucket)
          .createSignedUrl(release.storagePath!, 600);
      return (url: Uri.parse(signed), headers: const <String, String>{});
    } catch (_) {
      return null;
    }
  }
}

/// The public GitHub release of this repository. Used when Supabase has
/// nothing newer or cannot be reached.
class GithubReleaseSource implements ReleaseSourceClient {
  GithubReleaseSource({http.Client? client, this.repo = defaultRepo})
      : _http = client ?? http.Client();

  static const String defaultRepo = 'devartblake/volt_core';

  final http.Client _http;
  final String repo;

  @override
  ReleaseSource get kind => ReleaseSource.github;

  @override
  Future<AppRelease?> latest() async {
    try {
      final res = await _http
          .get(
            Uri.parse('https://api.github.com/repos/$repo/releases/latest'),
            headers: const {'Accept': 'application/vnd.github+json'},
          )
          .timeout(const Duration(seconds: 10));
      if (res.statusCode != 200) return null;
      return await parseGithubRelease(
        jsonDecode(res.body) as Map<String, dynamic>,
        fetchText: _fetchText,
      );
    } catch (_) {
      return null;
    }
  }

  Future<String?> _fetchText(String url) async {
    try {
      final r = await _http
          .get(Uri.parse(url))
          .timeout(const Duration(seconds: 10));
      return r.statusCode == 200 ? r.body : null;
    } catch (_) {
      return null;
    }
  }

  @override
  Future<DownloadTarget?> downloadTarget(AppRelease release) async {
    final u = release.downloadUrl;
    if (u == null) return null;
    return (url: Uri.parse(u), headers: const <String, String>{});
  }
}

/// Reads a GitHub "latest release" JSON: the `voltcore-X.Y.Z+N.apk` asset plus
/// its `.sha256` companion. Null when either is missing, so a release without
/// a checksum is never offered.
Future<AppRelease?> parseGithubRelease(
  Map<String, dynamic> json, {
  required Future<String?> Function(String url) fetchText,
}) async {
  if (json['draft'] == true || json['prerelease'] == true) return null;
  final assets = (json['assets'] as List? ?? const [])
      .map((a) => Map<String, dynamic>.from(a as Map))
      .toList();
  for (final a in assets) {
    final name = a['name']?.toString() ?? '';
    final parsed = parseApkName(name);
    if (parsed == null) continue;
    final url = a['browser_download_url']?.toString();
    if (url == null) continue;
    final shaAsset = assets.where((s) => s['name'] == '$name.sha256');
    if (shaAsset.isEmpty) return null;
    final shaUrl = shaAsset.first['browser_download_url']?.toString();
    if (shaUrl == null) return null;
    final sha = cleanSha256(await fetchText(shaUrl));
    if (sha == null) return null;
    return AppRelease(
      versionName: parsed.version,
      buildNumber: parsed.build,
      sha256: sha,
      source: ReleaseSource.github,
      sizeBytes: int.tryParse(a['size']?.toString() ?? ''),
      notes: json['body']?.toString() ?? '',
      downloadUrl: url,
    );
  }
  return null;
}
