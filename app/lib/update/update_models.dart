import 'package:collection/collection.dart';

const String defaultUpdateGithubRepoSlug = 'Redns/localsend';
const String defaultUpdateGithubRepo = 'https://github.com/$defaultUpdateGithubRepoSlug';

/// Formats a GitHub repository value as a full `https://github.com/owner/repo` URL
/// for display in settings inputs while preserving custom URLs.
String formatGithubRepoUrl(String raw) {
  var value = raw.trim();
  if (value.isEmpty) {
    return defaultUpdateGithubRepo;
  }
  final uri = Uri.tryParse(value);
  if (uri != null && (uri.isScheme('http') || uri.isScheme('https')) && uri.host.isNotEmpty) {
    value = value.replaceAll(RegExp(r'/+$'), '');
    if (value.endsWith('.git')) {
      value = value.substring(0, value.length - 4);
    }
    return value;
  }
  final cleaned = value.replaceAll(RegExp(r'^/+|/+$'), '').replaceFirst(RegExp(r'\.git$'), '');
  final parts = cleaned.split('/');
  if (parts.length == 2 && parts[0].isNotEmpty && parts[1].isNotEmpty) {
    return 'https://github.com/${parts[0]}/${parts[1]}';
  }
  return value;
}

/// Supported update distribution backends.
enum UpdateSourceType {
  /// Official GitHub Releases (`github.com` / `api.github.com`).
  github,

  /// GitHub Releases accelerated through a mirror / proxy prefix or `{url}` template.
  githubMirror,

  /// Custom JSON manifest or Cloudflare R2 / Worker / static mirror URL.
  custom,
}

/// Persisted user configuration for application updates.
class UpdateSettingsState {
  final UpdateSourceType sourceType;
  final String githubRepo;
  final String githubMirrorUrl;
  final String customManifestUrl;
  final bool autoCheck;
  final bool autoDownload;
  final String downloadDirectory;
  final bool autoDeleteInstaller;
  final bool loaded;

  const UpdateSettingsState({
    this.sourceType = UpdateSourceType.github,
    this.githubRepo = defaultUpdateGithubRepo,
    this.githubMirrorUrl = '',
    this.customManifestUrl = '',
    this.autoCheck = false,
    this.autoDownload = false,
    this.downloadDirectory = '',
    this.autoDeleteInstaller = false,
    this.loaded = false,
  });

  String get effectiveGithubRepo {
    final trimmed = githubRepo.trim();
    return trimmed.isEmpty ? defaultUpdateGithubRepo : trimmed;
  }

  UpdateSettingsState copyWith({
    UpdateSourceType? sourceType,
    String? githubRepo,
    String? githubMirrorUrl,
    String? customManifestUrl,
    bool? autoCheck,
    bool? autoDownload,
    String? downloadDirectory,
    bool? autoDeleteInstaller,
    bool? loaded,
  }) {
    return UpdateSettingsState(
      sourceType: sourceType ?? this.sourceType,
      githubRepo: githubRepo ?? this.githubRepo,
      githubMirrorUrl: githubMirrorUrl ?? this.githubMirrorUrl,
      customManifestUrl: customManifestUrl ?? this.customManifestUrl,
      autoCheck: autoCheck ?? this.autoCheck,
      autoDownload: autoDownload ?? this.autoDownload,
      downloadDirectory: downloadDirectory ?? this.downloadDirectory,
      autoDeleteInstaller: autoDeleteInstaller ?? this.autoDeleteInstaller,
      loaded: loaded ?? this.loaded,
    );
  }

  @override
  bool operator ==(Object other) {
    return identical(this, other) ||
        other is UpdateSettingsState &&
            runtimeType == other.runtimeType &&
            sourceType == other.sourceType &&
            githubRepo == other.githubRepo &&
            githubMirrorUrl == other.githubMirrorUrl &&
            customManifestUrl == other.customManifestUrl &&
            autoCheck == other.autoCheck &&
            autoDownload == other.autoDownload &&
            downloadDirectory == other.downloadDirectory &&
            autoDeleteInstaller == other.autoDeleteInstaller &&
            loaded == other.loaded;
  }

  @override
  int get hashCode => Object.hash(
    sourceType,
    githubRepo,
    githubMirrorUrl,
    customManifestUrl,
    autoCheck,
    autoDownload,
    downloadDirectory,
    autoDeleteInstaller,
    loaded,
  );
}

/// Persisted record of a downloaded installer awaiting cleanup once the
/// target version is installed and running.
class PendingInstallerCleanup {
  final String filePath;
  final String targetVersion;

  const PendingInstallerCleanup({
    required this.filePath,
    required this.targetVersion,
  });

  @override
  bool operator ==(Object other) {
    return identical(this, other) ||
        other is PendingInstallerCleanup && runtimeType == other.runtimeType && filePath == other.filePath && targetVersion == other.targetVersion;
  }

  @override
  int get hashCode => Object.hash(filePath, targetVersion);
}

/// A downloadable installer/package asset belonging to a release.
class UpdateAsset {
  final String name;
  final Uri downloadUrl;
  final int? size;
  final String? sha256;

  const UpdateAsset({
    required this.name,
    required this.downloadUrl,
    this.size,
    this.sha256,
  });

  @override
  bool operator ==(Object other) {
    return identical(this, other) ||
        other is UpdateAsset &&
            runtimeType == other.runtimeType &&
            name == other.name &&
            downloadUrl == other.downloadUrl &&
            size == other.size &&
            sha256 == other.sha256;
  }

  @override
  int get hashCode => Object.hash(name, downloadUrl, size, sha256);
}

/// Parsed release metadata returned by GitHub Releases API or a custom manifest.
class UpdateReleaseInfo {
  /// Normalized release version (e.g. `1.19.2-tailscale.3`).
  final String version;

  /// Raw tag name if present (e.g. `v1.19.2-tailscale.3`).
  final String tagName;

  final DateTime? publishedAt;
  final String notes;
  final Uri? htmlUrl;
  final List<UpdateAsset> assets;

  const UpdateReleaseInfo({
    required this.version,
    required this.tagName,
    required this.publishedAt,
    required this.notes,
    required this.htmlUrl,
    required this.assets,
  });

  @override
  bool operator ==(Object other) {
    return identical(this, other) ||
        other is UpdateReleaseInfo &&
            runtimeType == other.runtimeType &&
            version == other.version &&
            tagName == other.tagName &&
            publishedAt == other.publishedAt &&
            notes == other.notes &&
            htmlUrl == other.htmlUrl &&
            const ListEquality<UpdateAsset>().equals(assets, other.assets);
  }

  @override
  int get hashCode => Object.hash(
    version,
    tagName,
    publishedAt,
    notes,
    htmlUrl,
    const ListEquality<UpdateAsset>().hash(assets),
  );
}

enum UpdateStatus {
  idle,
  checking,
  upToDate,
  available,
  downloading,
  downloaded,
  error,
}

/// Live runtime state of the updater shown in Settings, UpdateDialog, and banner.
class UpdateRuntimeState {
  final UpdateStatus status;
  final String currentVersion;
  final UpdateReleaseInfo? latestRelease;
  final UpdateAsset? matchedAsset;
  final int downloadedBytes;
  final int? totalBytes;
  final String? downloadedFilePath;
  final String? errorMessage;
  final DateTime? lastCheckedAt;
  final bool bannerDismissed;

  const UpdateRuntimeState({
    this.status = UpdateStatus.idle,
    this.currentVersion = '',
    this.latestRelease,
    this.matchedAsset,
    this.downloadedBytes = 0,
    this.totalBytes,
    this.downloadedFilePath,
    this.errorMessage,
    this.lastCheckedAt,
    this.bannerDismissed = false,
  });

  double? get progress {
    final total = totalBytes;
    if (total == null || total <= 0) {
      return null;
    }
    final ratio = downloadedBytes / total;
    if (ratio < 0) return 0;
    if (ratio > 1) return 1;
    return ratio;
  }

  bool get hasUpdate => status == UpdateStatus.available || status == UpdateStatus.downloading || status == UpdateStatus.downloaded;

  static const _sentinel = Object();

  UpdateRuntimeState copyWith({
    UpdateStatus? status,
    String? currentVersion,
    Object? latestRelease = _sentinel,
    Object? matchedAsset = _sentinel,
    int? downloadedBytes,
    Object? totalBytes = _sentinel,
    Object? downloadedFilePath = _sentinel,
    Object? errorMessage = _sentinel,
    Object? lastCheckedAt = _sentinel,
    bool? bannerDismissed,
  }) {
    return UpdateRuntimeState(
      status: status ?? this.status,
      currentVersion: currentVersion ?? this.currentVersion,
      latestRelease: identical(latestRelease, _sentinel) ? this.latestRelease : latestRelease as UpdateReleaseInfo?,
      matchedAsset: identical(matchedAsset, _sentinel) ? this.matchedAsset : matchedAsset as UpdateAsset?,
      downloadedBytes: downloadedBytes ?? this.downloadedBytes,
      totalBytes: identical(totalBytes, _sentinel) ? this.totalBytes : totalBytes as int?,
      downloadedFilePath: identical(downloadedFilePath, _sentinel) ? this.downloadedFilePath : downloadedFilePath as String?,
      errorMessage: identical(errorMessage, _sentinel) ? this.errorMessage : errorMessage as String?,
      lastCheckedAt: identical(lastCheckedAt, _sentinel) ? this.lastCheckedAt : lastCheckedAt as DateTime?,
      bannerDismissed: bannerDismissed ?? this.bannerDismissed,
    );
  }
}

/// Exception thrown when checking or downloading an application update fails.
class UpdateException implements Exception {
  final String message;
  final int? statusCode;

  const UpdateException(this.message, {this.statusCode});

  @override
  String toString() => message;
}
