const String _envAppVersion = String.fromEnvironment('LOCALSEND_APP_VERSION');

/// Default fork suffix applied when the binary was built without
/// `--dart-define=LOCALSEND_APP_VERSION=...`.
const String defaultTailscaleVersionSuffix = 'tailscale.3';

/// Normalizes a version/tag string by trimming whitespace, removing a leading
/// `v`/`V`, and stripping any `+build` metadata suffix.
String normalizeVersionString(String raw) {
  var value = raw.trim();
  if (value.startsWith('v') || value.startsWith('V')) {
    value = value.substring(1).trim();
  }
  final plusIndex = value.indexOf('+');
  if (plusIndex != -1) {
    value = value.substring(0, plusIndex).trim();
  }
  return value;
}

/// Resolves the Tailscale-suffixed display/update version for the running app.
///
/// Precedence:
/// 1. Explicit [envOverride] (defaults to `--dart-define=LOCALSEND_APP_VERSION`).
/// 2. [packageVersion] as-is if it already carries a `-tailscale` suffix.
/// 3. `<packageVersion>-<defaultSuffix>` (e.g. `1.19.2-tailscale.2`).
String resolveAppDisplayVersion({
  required String packageVersion,
  String envOverride = _envAppVersion,
  String defaultSuffix = defaultTailscaleVersionSuffix,
}) {
  final normalizedOverride = normalizeVersionString(envOverride);
  if (normalizedOverride.isNotEmpty) {
    return normalizedOverride;
  }

  final normalizedPackage = normalizeVersionString(packageVersion);
  if (normalizedPackage.isEmpty) {
    return defaultSuffix;
  }

  if (normalizedPackage.toLowerCase().contains('-tailscale')) {
    return normalizedPackage;
  }

  final normalizedSuffix = defaultSuffix.trim().replaceFirst(RegExp(r'^-+'), '');
  if (normalizedSuffix.isEmpty) {
    return normalizedPackage;
  }

  return '$normalizedPackage-$normalizedSuffix';
}

/// Parsed representation of a LocalSend / Tailscale fork version string such as
/// `1.19.2`, `1.19.2-tailscale`, `1.19.2-tailscale.2`, or `v1.20.0-tailscale.10`.
class ParsedAppVersion implements Comparable<ParsedAppVersion> {
  final String normalized;
  final List<int> coreSegments;
  final String? prerelease;
  final bool isTailscaleFork;
  final int? tailscaleRevision;

  const ParsedAppVersion({
    required this.normalized,
    required this.coreSegments,
    required this.prerelease,
    required this.isTailscaleFork,
    required this.tailscaleRevision,
  });

  static final RegExp _tailscaleSuffixPattern = RegExp(r'^tailscale(?:\.(\d+))?$', caseSensitive: false);

  factory ParsedAppVersion.parse(String raw) {
    final normalized = normalizeVersionString(raw);
    final dashIndex = normalized.indexOf('-');
    final corePart = dashIndex == -1 ? normalized : normalized.substring(0, dashIndex);
    final prereleasePart = dashIndex == -1 ? null : normalized.substring(dashIndex + 1).trim();
    final prerelease = (prereleasePart == null || prereleasePart.isEmpty) ? null : prereleasePart;

    final segments = corePart.split('.').where((s) => s.isNotEmpty).map((s) {
      final match = RegExp(r'^\d+').firstMatch(s);
      return match == null ? 0 : (int.tryParse(match.group(0)!) ?? 0);
    }).toList();

    bool isTailscaleFork = false;
    int? tailscaleRevision;
    if (prerelease != null) {
      final tailscaleMatch = _tailscaleSuffixPattern.firstMatch(prerelease);
      if (tailscaleMatch != null) {
        isTailscaleFork = true;
        final revGroup = tailscaleMatch.group(1);
        tailscaleRevision = revGroup == null ? 0 : (int.tryParse(revGroup) ?? 0);
      }
    }

    return ParsedAppVersion(
      normalized: normalized,
      coreSegments: segments.isEmpty ? const [0] : segments,
      prerelease: prerelease,
      isTailscaleFork: isTailscaleFork,
      tailscaleRevision: tailscaleRevision,
    );
  }

  @override
  int compareTo(ParsedAppVersion other) {
    final maxLen = coreSegments.length > other.coreSegments.length ? coreSegments.length : other.coreSegments.length;
    for (int i = 0; i < maxLen; i++) {
      final a = i < coreSegments.length ? coreSegments[i] : 0;
      final b = i < other.coreSegments.length ? other.coreSegments[i] : 0;
      if (a != b) {
        return a.compareTo(b);
      }
    }

    // Both are Tailscale fork builds of the same upstream base version.
    if (isTailscaleFork && other.isTailscaleFork) {
      return (tailscaleRevision ?? 0).compareTo(other.tailscaleRevision ?? 0);
    }

    // In this fork, `1.19.2-tailscale.N` sits on top of upstream `1.19.2`.
    if (isTailscaleFork && other.prerelease == null) {
      return 1;
    }
    if (prerelease == null && other.isTailscaleFork) {
      return -1;
    }

    if (prerelease == null && other.prerelease == null) {
      return 0;
    }
    if (prerelease == null) {
      return 1;
    }
    if (other.prerelease == null) {
      return -1;
    }

    // Standard dot-separated identifier comparison for non-tailscale suffixes.
    final aParts = prerelease!.split('.');
    final bParts = other.prerelease!.split('.');
    final preMax = aParts.length > bParts.length ? aParts.length : bParts.length;
    for (int i = 0; i < preMax; i++) {
      if (i >= aParts.length) return -1;
      if (i >= bParts.length) return 1;
      final aNum = int.tryParse(aParts[i]);
      final bNum = int.tryParse(bParts[i]);
      if (aNum != null && bNum != null) {
        if (aNum != bNum) return aNum.compareTo(bNum);
      } else {
        final cmp = aParts[i].toLowerCase().compareTo(bParts[i].toLowerCase());
        if (cmp != 0) return cmp;
      }
    }
    return 0;
  }
}

/// Compares two version strings (`< 0` if [a] < [b], `0` if equal, `> 0` if [a] > [b]).
int compareAppVersions(String a, String b) {
  return ParsedAppVersion.parse(a).compareTo(ParsedAppVersion.parse(b));
}

/// Returns true when [remoteVersion] is strictly newer than [currentVersion].
bool isRemoteVersionNewer(String remoteVersion, String currentVersion) {
  final remote = normalizeVersionString(remoteVersion);
  final current = normalizeVersionString(currentVersion);
  if (remote.isEmpty) {
    return false;
  }
  if (current.isEmpty) {
    return true;
  }
  return compareAppVersions(remote, current) > 0;
}
