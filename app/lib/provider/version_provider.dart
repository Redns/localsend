import 'package:localsend_app/update/update_version.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:refena_flutter/refena_flutter.dart';

class VersionData {
  /// Upstream base semver from pubspec (e.g. `1.19.2`), used for changelog lookup.
  final String version;

  /// Fork release version with Tailscale suffix (e.g. `1.19.2-tailscale.2`).
  final String displayVersion;

  final String buildNumber;
  final String combinedString;

  VersionData({
    required this.version,
    required this.buildNumber,
    String? displayVersion,
  }) : displayVersion = displayVersion ?? resolveAppDisplayVersion(packageVersion: version),
       combinedString = '${displayVersion ?? resolveAppDisplayVersion(packageVersion: version)} ($buildNumber)';
}

final versionProvider = FutureProvider((ref) async {
  final info = await PackageInfo.fromPlatform();
  return VersionData(
    version: info.version,
    buildNumber: info.buildNumber,
  );
}, debugLabel: 'VersionProvider');
