import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:localsend_app/update/update_models.dart';
import 'package:localsend_app/update/update_version.dart';

/// Describes a metadata URL candidate to query when checking for updates.
class UpdateMetadataCandidate {
  final Uri uri;
  final bool applyMirrorToAssets;

  const UpdateMetadataCandidate({
    required this.uri,
    this.applyMirrorToAssets = false,
  });
}

/// Platform and architecture metadata used to select the right release installer.
class UpdatePlatformTarget {
  final TargetPlatform platform;
  final String arch;
  final bool isPortable;
  final List<String> androidAbis;
  final bool isAppImage;
  final bool hasDpkg;

  const UpdatePlatformTarget({
    required this.platform,
    required this.arch,
    this.isPortable = false,
    this.androidAbis = const [],
    this.isAppImage = false,
    this.hasDpkg = false,
  });

  /// Detects desktop/host architecture from [Platform.version] (e.g. `x64`, `arm64`).
  static String detectHostArch([String? platformVersion]) {
    final raw = (platformVersion ?? Platform.version).toLowerCase();
    if (raw.contains('arm64') || raw.contains('aarch64')) {
      return 'arm64';
    }
    if (raw.contains('x64') || raw.contains('x86_64') || raw.contains('amd64')) {
      return 'x64';
    }
    if (raw.contains('ia32') || raw.contains('x86')) {
      return 'x86';
    }
    return 'x64';
  }
}

/// Normalizes a GitHub repository input such as `Redns/localsend` or
/// `https://github.com/Redns/localsend.git` into `owner/repo`.
String normalizeGithubRepo(String raw) {
  var value = raw.trim();
  if (value.isEmpty) {
    return defaultUpdateGithubRepoSlug;
  }

  final uri = Uri.tryParse(value);
  if (uri != null && uri.hasScheme && uri.host.isNotEmpty) {
    final segments = uri.pathSegments.where((s) => s.isNotEmpty).toList();
    if (segments.length >= 2) {
      value = '${segments[0]}/${segments[1]}';
    }
  }

  value = value.replaceAll(RegExp(r'^/+|/+$'), '');
  if (value.endsWith('.git')) {
    value = value.substring(0, value.length - 4);
  }

  final parts = value.split('/');
  if (parts.length != 2 || parts[0].isEmpty || parts[1].isEmpty) {
    throw UpdateException('Invalid GitHub repository: $raw');
  }
  final validSegment = RegExp(r'^[A-Za-z0-9._-]+$');
  if (!validSegment.hasMatch(parts[0]) || !validSegment.hasMatch(parts[1])) {
    throw UpdateException('Invalid GitHub repository: $raw');
  }
  return '${parts[0]}/${parts[1]}';
}

/// Rewrites [targetUri] through a GitHub mirror/proxy base URL or template.
///
/// Supports:
/// - `{url}` placeholder (raw URL substitution)
/// - `{encoded_url}` placeholder (URL-encoded substitution)
/// - Prefix style (e.g. `https://ghfast.top/` -> `https://ghfast.top/https://github.com/...`)
Uri applyMirrorUrl(String mirrorTemplate, Uri targetUri) {
  final trimmed = mirrorTemplate.trim();
  if (trimmed.isEmpty) {
    return targetUri;
  }

  final parsedMirror = Uri.tryParse(trimmed.replaceAll('{url}', 'https://example.com').replaceAll('{encoded_url}', 'https%3A%2F%2Fexample.com'));
  if (parsedMirror == null || !(parsedMirror.isScheme('http') || parsedMirror.isScheme('https')) || parsedMirror.host.isEmpty) {
    throw UpdateException('Invalid mirror URL: $mirrorTemplate');
  }

  final targetString = targetUri.toString();
  if (trimmed.contains('{encoded_url}') || trimmed.contains('{url}')) {
    final replaced = trimmed.replaceAll('{encoded_url}', Uri.encodeComponent(targetString)).replaceAll('{url}', targetString);
    return Uri.parse(replaced);
  }

  final prefix = trimmed.endsWith('/') ? trimmed : '$trimmed/';
  if (targetString.startsWith(prefix)) {
    return targetUri;
  }
  return Uri.parse('$prefix$targetString');
}

/// Builds the ordered list of metadata endpoints to try for [settings].
List<UpdateMetadataCandidate> buildMetadataCandidates(UpdateSettingsState settings) {
  switch (settings.sourceType) {
    case UpdateSourceType.github:
      final repo = normalizeGithubRepo(settings.effectiveGithubRepo);
      return [
        // Prefer release-attached latest.json first: avoids api.github.com's
        // 60 req/hr unauthenticated rate limit (common 403 on shared VPN/proxy IPs)
        // and includes SHA-256 checksums.
        UpdateMetadataCandidate(
          uri: Uri.https('github.com', '/$repo/releases/latest/download/latest.json'),
        ),
        // Fallback to GitHub Releases API for older releases or repos without latest.json.
        UpdateMetadataCandidate(
          uri: Uri.https('api.github.com', '/repos/$repo/releases/latest'),
        ),
      ];

    case UpdateSourceType.githubMirror:
      final repo = normalizeGithubRepo(settings.effectiveGithubRepo);
      final mirror = settings.githubMirrorUrl.trim();
      if (mirror.isEmpty) {
        throw const UpdateException('Mirror URL is required for GitHub Mirror source.');
      }
      final manifestTarget = Uri.https('github.com', '/$repo/releases/latest/download/latest.json');
      final apiTarget = Uri.https('api.github.com', '/repos/$repo/releases/latest');
      return [
        // Works with all standard ghproxy-style mirrors without hitting api.github.com rate limits.
        UpdateMetadataCandidate(
          uri: applyMirrorUrl(mirror, manifestTarget),
          applyMirrorToAssets: true,
        ),
        // Works with Cloudflare Workers or mirrors that proxy api.github.com.
        UpdateMetadataCandidate(
          uri: applyMirrorUrl(mirror, apiTarget),
          applyMirrorToAssets: true,
        ),
        // Fallback: fetch release metadata directly from GitHub API, then download installers via the mirror.
        UpdateMetadataCandidate(
          uri: apiTarget,
          applyMirrorToAssets: true,
        ),
      ];

    case UpdateSourceType.custom:
      final raw = settings.customManifestUrl.trim();
      if (raw.isEmpty) {
        throw const UpdateException('Custom update URL is required.');
      }
      final uri = Uri.tryParse(raw);
      if (uri == null || !(uri.isScheme('http') || uri.isScheme('https')) || uri.host.isEmpty) {
        throw UpdateException('Invalid custom update URL: $raw');
      }

      final pathLower = uri.path.toLowerCase();
      if (pathLower.endsWith('.json') || uri.hasQuery) {
        return [UpdateMetadataCandidate(uri: uri)];
      }

      // Support both direct Worker API routes (e.g. `https://worker.example.com/latest`)
      // and static R2/CDN directories (e.g. `https://r2.example.com/localsend` -> `.../latest.json`).
      final normalizedPath = uri.path.endsWith('/') ? '${uri.path}latest.json' : '${uri.path}/latest.json';
      final manifestUri = uri.replace(path: normalizedPath);
      return [
        UpdateMetadataCandidate(uri: uri),
        UpdateMetadataCandidate(uri: manifestUri),
      ];
  }
}

/// Parses either a GitHub Releases API JSON payload or a lightweight custom
/// `latest.json` manifest (e.g. served from Cloudflare R2 / Worker / CDN).
UpdateReleaseInfo parseReleasePayload(
  Object? decoded, {
  required Uri baseUri,
  String? mirrorUrl,
  bool applyMirrorToAssets = false,
}) {
  final Map<String, dynamic> map;
  if (decoded is Map<String, dynamic>) {
    map = decoded;
  } else if (decoded is List) {
    final firstValid = decoded.whereType<Map<String, dynamic>>().firstWhere(
      (entry) => entry['draft'] != true,
      orElse: () => const <String, dynamic>{},
    );
    if (firstValid.isEmpty) {
      throw const UpdateException('No published releases found in response.');
    }
    map = firstValid;
  } else {
    throw const UpdateException('Unexpected update metadata format.');
  }

  final rawVersion = _firstNonEmptyString([
    map['version'],
    map['tag_name'],
    map['tagName'],
    map['name'],
  ]);
  if (rawVersion == null) {
    throw const UpdateException('Update metadata is missing a version or tag_name field.');
  }

  final tagName =
      _firstNonEmptyString([
        map['tag_name'],
        map['tagName'],
        map['version'],
        map['name'],
      ]) ??
      rawVersion;

  final normalizedVersion = normalizeVersionString(rawVersion);
  if (normalizedVersion.isEmpty) {
    throw const UpdateException('Update metadata version is empty.');
  }

  final notes =
      _firstNonEmptyString([
        map['notes'],
        map['body'],
        map['release_notes'],
        map['changelog'],
      ]) ??
      '';

  final publishedRaw = _firstNonEmptyString([
    map['published_at'],
    map['publishedAt'],
    map['created_at'],
    map['pub_date'],
  ]);
  final publishedAt = publishedRaw != null ? DateTime.tryParse(publishedRaw)?.toUtc() : null;

  final htmlUrlRaw = _firstNonEmptyString([
    map['html_url'],
    map['htmlUrl'],
    map['release_url'],
  ]);
  final htmlUrl = htmlUrlRaw != null ? _resolveUri(baseUri, htmlUrlRaw) : null;

  final downloadBaseRaw = _firstNonEmptyString([
    map['download_base_url'],
    map['downloadBaseUrl'],
    map['base_url'],
  ]);
  final assetBaseUri = downloadBaseRaw != null ? (_resolveUri(baseUri, downloadBaseRaw) ?? baseUri) : baseUri;

  final assets = <UpdateAsset>[];
  final rawAssets = map['assets'] ?? map['platforms'];
  if (rawAssets is List) {
    for (final item in rawAssets) {
      if (item is Map<String, dynamic>) {
        final asset = _parseAssetObject(
          item,
          baseUri: assetBaseUri,
          mirrorUrl: mirrorUrl,
          applyMirror: applyMirrorToAssets,
        );
        if (asset != null) {
          assets.add(asset);
        }
      }
    }
  } else if (rawAssets is Map<String, dynamic>) {
    for (final entry in rawAssets.entries) {
      final value = entry.value;
      if (value is Map<String, dynamic>) {
        final asset = _parseAssetObject(
          value,
          fallbackName: entry.key,
          baseUri: assetBaseUri,
          mirrorUrl: mirrorUrl,
          applyMirror: applyMirrorToAssets,
        );
        if (asset != null) {
          assets.add(asset);
        }
      } else if (value is String && value.trim().isNotEmpty) {
        final resolved = _resolveAssetUri(
          value.trim(),
          baseUri: assetBaseUri,
          mirrorUrl: mirrorUrl,
          applyMirror: applyMirrorToAssets,
        );
        if (resolved != null) {
          final derivedName = resolved.pathSegments.where((s) => s.isNotEmpty).lastOrNull ?? entry.key;
          assets.add(UpdateAsset(name: derivedName, downloadUrl: resolved));
        }
      }
    }
  }

  return UpdateReleaseInfo(
    version: normalizedVersion,
    tagName: tagName,
    publishedAt: publishedAt,
    notes: notes,
    htmlUrl: htmlUrl,
    assets: assets,
  );
}

UpdateAsset? _parseAssetObject(
  Map<String, dynamic> json, {
  String? fallbackName,
  required Uri baseUri,
  String? mirrorUrl,
  required bool applyMirror,
}) {
  final rawUrl = _firstNonEmptyString([
    json['browser_download_url'],
    json['download_url'],
    json['downloadUrl'],
    json['url'],
  ]);
  final rawName = _firstNonEmptyString([
    json['name'],
    json['file_name'],
    json['fileName'],
    fallbackName,
  ]);

  final urlCandidate = rawUrl ?? rawName;
  if (urlCandidate == null) {
    return null;
  }

  final downloadUrl = _resolveAssetUri(
    urlCandidate,
    baseUri: baseUri,
    mirrorUrl: mirrorUrl,
    applyMirror: applyMirror,
  );
  if (downloadUrl == null) {
    return null;
  }

  final name = rawName ?? downloadUrl.pathSegments.where((s) => s.isNotEmpty).lastOrNull ?? 'installer';
  final sizeRaw = json['size'];
  final size = switch (sizeRaw) {
    final int s when s >= 0 => s,
    final num s when s >= 0 => s.toInt(),
    final String s => int.tryParse(s),
    _ => null,
  };
  final sha256Raw = _extractSha256(json);

  return UpdateAsset(
    name: name,
    downloadUrl: downloadUrl,
    size: size,
    sha256: sha256Raw,
  );
}

String? _extractSha256(Map<String, dynamic> json) {
  final direct = _firstNonEmptyString([json['sha256'], json['sha_256']]);
  if (direct != null) {
    return direct.toLowerCase();
  }
  final digest = _firstNonEmptyString([json['digest']]);
  if (digest != null && digest.toLowerCase().startsWith('sha256:')) {
    final hex = digest.substring('sha256:'.length).trim();
    if (hex.isNotEmpty) {
      return hex.toLowerCase();
    }
  }
  return null;
}

Uri? _resolveAssetUri(
  String rawUrl, {
  required Uri baseUri,
  String? mirrorUrl,
  required bool applyMirror,
}) {
  final resolved = _resolveUri(baseUri, rawUrl);
  if (resolved == null) {
    return null;
  }

  if (applyMirror && mirrorUrl != null && mirrorUrl.trim().isNotEmpty && _isGithubDownloadHost(resolved.host)) {
    return applyMirrorUrl(mirrorUrl, resolved);
  }
  return resolved;
}

Uri? _resolveUri(Uri baseUri, String raw) {
  final trimmed = raw.trim();
  if (trimmed.isEmpty) {
    return null;
  }
  final parsed = Uri.tryParse(trimmed);
  if (parsed == null) {
    return null;
  }
  final resolved = parsed.hasScheme ? parsed : baseUri.resolveUri(parsed);
  if (!(resolved.isScheme('http') || resolved.isScheme('https'))) {
    return null;
  }
  return resolved;
}

bool _isGithubDownloadHost(String host) {
  final lower = host.toLowerCase();
  return lower == 'github.com' || lower.endsWith('.github.com') || lower.endsWith('.githubusercontent.com');
}

String? _firstNonEmptyString(List<Object?> candidates) {
  for (final candidate in candidates) {
    if (candidate is String) {
      final trimmed = candidate.trim();
      if (trimmed.isNotEmpty) {
        return trimmed;
      }
    }
  }
  return null;
}

/// Selects the most appropriate downloadable installer asset for [target].
///
/// Returns `null` when no compatible asset exists (or on iOS, where direct
/// sideloading is unsupported).
UpdateAsset? selectBestAsset(List<UpdateAsset> assets, UpdatePlatformTarget target) {
  if (assets.isEmpty || target.platform == TargetPlatform.iOS) {
    return null;
  }

  final installable = assets.where((asset) => !_isMetadataAsset(asset.name)).toList();
  if (installable.isEmpty) {
    return null;
  }

  UpdateAsset? best;
  int bestScore = 0;

  for (final asset in installable) {
    final score = _scoreAsset(asset.name.toLowerCase(), target);
    if (score > bestScore) {
      bestScore = score;
      best = asset;
    }
  }

  return best;
}

bool _isMetadataAsset(String name) {
  final lower = name.toLowerCase();
  return lower == 'latest.json' ||
      lower.endsWith('.json') ||
      lower.endsWith('.zsync') ||
      lower.endsWith('.sha256') ||
      lower.endsWith('.sha256sum') ||
      lower.endsWith('.sig') ||
      lower.endsWith('.asc') ||
      lower.endsWith('.txt');
}

int _scoreAsset(String lowerName, UpdatePlatformTarget target) {
  final arch = target.arch.toLowerCase();
  switch (target.platform) {
    case TargetPlatform.windows:
      final isExe = lowerName.endsWith('.exe');
      final isZip = lowerName.endsWith('.zip');
      final isMsix = lowerName.endsWith('.msix');
      if (!isExe && !isZip && !isMsix) return 0;
      if (!_matchesOsHint(lowerName, expected: 'windows', excluded: const ['linux', 'macos', 'darwin', 'android', 'ios'])) {
        return 0;
      }
      if (lowerName.contains('cli')) return 0;
      if (!_isArchCompatible(lowerName, arch)) return 0;

      int score = 100;
      if (target.isPortable) {
        if (isZip) score += 50;
        if (isExe) score += 20;
      } else {
        if (isExe) score += 50;
        if (isZip) score += 20;
        if (isMsix) score += 10;
      }
      score += _archSpecificityBonus(lowerName, arch);
      return score;

    case TargetPlatform.macOS:
      final isDmg = lowerName.endsWith('.dmg');
      final isPkg = lowerName.endsWith('.pkg');
      final isZip = lowerName.endsWith('.zip');
      if (!isDmg && !isPkg && !isZip) return 0;
      if (!_matchesOsHint(lowerName, expected: 'mac', excluded: const ['windows', 'linux', 'android', 'ios'])) {
        return 0;
      }
      if (!_isArchCompatible(lowerName, arch)) return 0;

      int score = 100;
      if (isDmg) score += 50;
      if (isPkg) score += 30;
      if (isZip) score += 10;
      score += _archSpecificityBonus(lowerName, arch);
      return score;

    case TargetPlatform.android:
      if (!lowerName.endsWith('.apk')) return 0;
      if (!_matchesOsHint(lowerName, expected: 'android', excluded: const ['windows', 'linux', 'macos', 'darwin', 'ios'])) {
        return 0;
      }

      int score = 100;
      final abis = target.androidAbis.map((a) => a.toLowerCase()).toList();
      final isArm64Asset = lowerName.contains('arm64');
      final isArm32Asset = lowerName.contains('arm32') || lowerName.contains('armeabi') || lowerName.contains('v7');
      final isX64Asset = lowerName.contains('x86_64') || lowerName.contains('x86-64') || lowerName.contains('x64');
      final isX86Asset = !isX64Asset && (lowerName.contains('x86') || lowerName.contains('ia32'));
      final isUniversal = !isArm64Asset && !isArm32Asset && !isX64Asset && !isX86Asset;

      if (abis.isEmpty) {
        if (isArm64Asset) return score + 40;
        if (isUniversal) return score + 30;
        return score + 10;
      }

      for (int i = 0; i < abis.length; i++) {
        final abi = abis[i];
        final rankBonus = (abis.length - i) * 20;
        if (abi.contains('arm64') && isArm64Asset) return score + 50 + rankBonus;
        if ((abi.contains('armeabi-v7a') || abi.contains('arm32')) && isArm32Asset) return score + 50 + rankBonus;
        if (abi.contains('x86_64') && isX64Asset) return score + 50 + rankBonus;
        if (abi == 'x86' && isX86Asset) return score + 50 + rankBonus;
      }

      if (isUniversal) {
        return score + 25;
      }
      return 0;

    case TargetPlatform.linux:
      final isAppImage = lowerName.endsWith('.appimage');
      final isDeb = lowerName.endsWith('.deb');
      final isTar = lowerName.endsWith('.tar.gz') || lowerName.endsWith('.tgz');
      final isRpm = lowerName.endsWith('.rpm');
      if (!isAppImage && !isDeb && !isTar && !isRpm) return 0;
      if (!_matchesOsHint(lowerName, expected: 'linux', excluded: const ['windows', 'macos', 'darwin', 'android', 'ios'])) {
        return 0;
      }
      if (lowerName.contains('cli')) return 0;
      if (!_isArchCompatible(lowerName, arch)) return 0;

      int score = 100;
      if (target.isAppImage) {
        if (isAppImage) score += 60;
        if (isTar) score += 30;
        if (isDeb) score += 20;
      } else if (target.hasDpkg) {
        if (isDeb) score += 60;
        if (isAppImage) score += 40;
        if (isTar) score += 20;
      } else {
        if (isAppImage) score += 50;
        if (isTar) score += 35;
        if (isDeb) score += 20;
        if (isRpm) score += 15;
      }
      score += _archSpecificityBonus(lowerName, arch);
      return score;

    case TargetPlatform.iOS:
    case TargetPlatform.fuchsia:
      return 0;
  }
}

bool _matchesOsHint(String lowerName, {required String expected, required List<String> excluded}) {
  for (final bad in excluded) {
    if (lowerName.contains(bad)) {
      return false;
    }
  }
  return true;
}

bool _isArchCompatible(String lowerName, String targetArch) {
  final hasArm64 = lowerName.contains('arm64') || lowerName.contains('aarch64');
  final hasX64 = lowerName.contains('x86-64') || lowerName.contains('x86_64') || lowerName.contains('x64') || lowerName.contains('amd64');
  final hasX86 = !hasX64 && (lowerName.contains('x86') || lowerName.contains('win32') || lowerName.contains('ia32'));

  if (!hasArm64 && !hasX64 && !hasX86) {
    // Architecture-agnostic / universal package (e.g. macOS DMG).
    return true;
  }

  switch (targetArch) {
    case 'arm64':
      return hasArm64;
    case 'x64':
      return hasX64;
    case 'x86':
      return hasX86;
    default:
      return true;
  }
}

int _archSpecificityBonus(String lowerName, String targetArch) {
  final hasArm64 = lowerName.contains('arm64') || lowerName.contains('aarch64');
  final hasX64 = lowerName.contains('x86-64') || lowerName.contains('x86_64') || lowerName.contains('x64') || lowerName.contains('amd64');
  if (targetArch == 'arm64' && hasArm64) return 15;
  if (targetArch == 'x64' && hasX64) return 15;
  return 5;
}
