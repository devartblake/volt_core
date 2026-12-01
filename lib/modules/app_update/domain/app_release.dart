/// A published build of the app that can be downloaded and installed.
class AppRelease {
  const AppRelease({
    required this.versionName,
    required this.buildNumber,
    required this.sha256,
    required this.source,
    this.sizeBytes,
    this.notes = '',
    this.storagePath,
    this.downloadUrl,
  });

  final String versionName;
  final int buildNumber;

  /// Lower-case hex SHA-256 of the APK. The download is refused if it differs.
  final String sha256;
  final ReleaseSource source;
  final int? sizeBytes;
  final String notes;

  /// Supabase: object path inside the private `app-releases` bucket.
  final String? storagePath;

  /// GitHub: direct asset URL.
  final String? downloadUrl;

  String get label => '$versionName ($buildNumber)';

  /// Used for the downloaded file, e.g. `voltcore-0.9.1+101.apk`.
  String get fileName => 'voltcore-$versionName+$buildNumber.apk';
}

enum ReleaseSource { supabase, github }

/// True when [candidate] should be offered to a device on [installedBuild].
/// Only the build number decides: it goes up with every release.
bool isNewerBuild({required int installedBuild, required int candidate}) =>
    candidate > installedBuild;

final RegExp _sha = RegExp(r'^[0-9a-f]{64}$');

/// A valid lower-case hex SHA-256 (also from `<hash>  file.apk` text), or null.
String? cleanSha256(String? raw) {
  final v = (raw ?? '').trim().toLowerCase();
  if (v.isEmpty) return null;
  final first = v.split(RegExp(r'\s+')).first;
  return _sha.hasMatch(first) ? first : null;
}

/// Parses `voltcore-0.9.1+101.apk` into its version and build number.
({String version, int build})? parseApkName(String name) {
  final m = RegExp(r'^voltcore-(\d+\.\d+\.\d+)\+(\d+)\.apk$').firstMatch(name);
  if (m == null) return null;
  return (version: m.group(1)!, build: int.parse(m.group(2)!));
}
