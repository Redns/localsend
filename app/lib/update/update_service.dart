import 'dart:async';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:device_info_plus/device_info_plus.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:localsend_app/provider/persistence_provider.dart';
import 'package:localsend_app/provider/version_provider.dart';
import 'package:localsend_app/update/update_http_client.dart';
import 'package:localsend_app/update/update_models.dart';
import 'package:localsend_app/update/update_settings_provider.dart';
import 'package:localsend_app/update/update_source_resolver.dart';
import 'package:localsend_app/update/update_version.dart';
import 'package:localsend_app/util/native/directories.dart';
import 'package:localsend_app/util/native/exit_helper.dart';
import 'package:localsend_app/util/native/open_file.dart';
import 'package:localsend_app/util/native/open_folder.dart';
import 'package:localsend_app/util/native/tray_helper.dart';
import 'package:localsend_isolates/model/file_type.dart';
import 'package:logging/logging.dart';
import 'package:open_file/open_file.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:refena_flutter/refena_flutter.dart';
import 'package:url_launcher/url_launcher.dart';

final _logger = Logger('UpdateService');

final updateProvider = NotifierProvider<UpdateService, UpdateRuntimeState>(
  (ref) => UpdateService(),
  debugLabel: 'UpdateProvider',
);

/// Manages checking for updates, downloading installers, checksum verification,
/// and handing off downloaded packages to the OS installer.
class UpdateService extends Notifier<UpdateRuntimeState> {
  final UpdateHttpClient _httpClient;
  final bool _ownsHttpClient;
  final Future<String> Function()? _currentVersionResolver;
  final Future<UpdatePlatformTarget> Function()? _platformTargetResolver;
  final Future<Directory> Function()? _downloadRootResolver;
  final DateTime Function() _clock;

  bool _disposed = false;
  bool _checkingInFlight = false;
  UpdateCancelToken? _downloadCancelToken;
  DateTime? _lastProgressUiUpdate;

  UpdateService({
    UpdateHttpClient? httpClient,
    Future<String> Function()? currentVersionResolver,
    Future<UpdatePlatformTarget> Function()? platformTargetResolver,
    Future<Directory> Function()? downloadRootResolver,
    DateTime Function()? clock,
  }) : _httpClient = httpClient ?? DartIoUpdateHttpClient(),
       _ownsHttpClient = httpClient == null,
       _currentVersionResolver = currentVersionResolver,
       _platformTargetResolver = platformTargetResolver,
       _downloadRootResolver = downloadRootResolver,
       _clock = clock ?? DateTime.now;

  @override
  UpdateRuntimeState init() {
    return const UpdateRuntimeState();
  }

  @override
  void dispose() {
    _disposed = true;
    _downloadCancelToken?.cancel();
    if (_ownsHttpClient) {
      _httpClient.close();
    }
    super.dispose();
  }

  /// Runs startup update housekeeping:
  /// 1. Cleans up a previously downloaded installer if the target version is now
  ///    running and [UpdateSettingsState.autoDeleteInstaller] is enabled.
  /// 2. Checks for new updates when [UpdateSettingsState.autoCheck] is enabled.
  Future<void> runStartupAutoCheck({
    void Function(UpdateRuntimeState state)? onUpdateFound,
  }) async {
    final settings = await ref.notifier(updateSettingsProvider).ensureLoaded();
    unawaited(cleanupPendingInstallerIfInstalled());
    if (!settings.autoCheck) {
      return;
    }
    await checkForUpdates(
      manual: false,
      autoDownloadOverride: settings.autoDownload,
      onUpdateFound: onUpdateFound,
    );
  }

  /// Deletes the previously downloaded installer when the running version has
  /// reached or surpassed the installer's version and auto-delete is enabled.
  ///
  /// Retries briefly on [FileSystemException] because Windows Inno Setup launches
  /// the newly installed app just before the installer executable finishes exiting.
  Future<bool> cleanupPendingInstallerIfInstalled({
    Duration retryDelay = const Duration(seconds: 1),
    int maxAttempts = 10,
  }) async {
    try {
      final settingsService = ref.notifier(updateSettingsProvider);
      final settings = await settingsService.ensureLoaded();
      final pending = await settingsService.loadPendingCleanup();
      if (pending == null) {
        return false;
      }

      final currentVersion = await _resolveCurrentVersion();
      if (compareAppVersions(currentVersion, pending.targetVersion) < 0) {
        // Installation has not completed yet; keep the installer on disk.
        return false;
      }

      if (!settings.autoDeleteInstaller) {
        // User chose to keep installers; clear stale tracking so enabling the
        // setting later does not unexpectedly remove older packages.
        await settingsService.setPendingCleanup(null);
        return false;
      }

      final file = File(pending.filePath);
      final attempts = maxAttempts < 1 ? 1 : maxAttempts;
      for (int attempt = 0; attempt < attempts; attempt++) {
        if (!await file.exists()) {
          await settingsService.setPendingCleanup(null);
          return true;
        }
        try {
          await file.delete();
          await _pruneEmptyDefaultVersionDir(file.parent, pending.targetVersion);
          await settingsService.setPendingCleanup(null);
          _logger.info('Deleted installed update package: ${pending.filePath}');
          return true;
        } on FileSystemException catch (e) {
          if (attempt < attempts - 1) {
            await Future<void>.delayed(retryDelay);
          } else {
            _logger.warning('Could not delete installed update package ${pending.filePath}: $e');
          }
        }
      }
      return false;
    } catch (e, st) {
      _logger.warning('Post-install cleanup failed: $e', e, st);
      return false;
    }
  }

  /// Checks the configured update source for a newer Tailscale-suffixed release.
  ///
  /// When [manual] is `false`, errors are logged quietly without replacing an
  /// active ready-to-install update state with an error banner.
  Future<UpdateRuntimeState> checkForUpdates({
    bool manual = true,
    bool? autoDownloadOverride,
    void Function(UpdateRuntimeState state)? onUpdateFound,
  }) async {
    if (_checkingInFlight || state.status == UpdateStatus.downloading) {
      return state;
    }

    _checkingInFlight = true;
    final settings = await ref.notifier(updateSettingsProvider).ensureLoaded();
    final currentVersion = await _resolveCurrentVersion();
    final shouldAutoDownload = autoDownloadOverride ?? (!manual && settings.autoDownload);

    if (!_disposed) {
      state = state.copyWith(
        status: UpdateStatus.checking,
        currentVersion: currentVersion,
        errorMessage: null,
      );
    }

    try {
      final release = await _fetchLatestRelease(settings);
      final checkedAt = _clock();
      final newer = isRemoteVersionNewer(release.version, currentVersion);

      if (!newer) {
        if (!_disposed) {
          state = state.copyWith(
            status: UpdateStatus.upToDate,
            currentVersion: currentVersion,
            latestRelease: release,
            matchedAsset: null,
            downloadedBytes: 0,
            totalBytes: null,
            downloadedFilePath: null,
            errorMessage: null,
            lastCheckedAt: checkedAt,
          );
        }
        return state;
      }

      final platformTarget = await _resolvePlatformTarget();
      final matchedAsset = selectBestAsset(release.assets, platformTarget);

      String? existingPath;
      if (matchedAsset != null) {
        existingPath = await _findVerifiedLocalInstaller(release.version, matchedAsset, settings);
      }

      if (!_disposed) {
        state = state.copyWith(
          status: existingPath != null ? UpdateStatus.downloaded : UpdateStatus.available,
          currentVersion: currentVersion,
          latestRelease: release,
          matchedAsset: matchedAsset,
          downloadedBytes: existingPath != null ? (matchedAsset?.size ?? 0) : 0,
          totalBytes: matchedAsset?.size,
          downloadedFilePath: existingPath,
          errorMessage: null,
          lastCheckedAt: checkedAt,
          bannerDismissed: false,
        );
        onUpdateFound?.call(state);
      }

      if (existingPath == null && shouldAutoDownload && matchedAsset != null) {
        // Release checking lock before entering download so status reflects downloading cleanly.
        _checkingInFlight = false;
        return await downloadUpdate();
      }

      return state;
    } catch (e, st) {
      final message = e is UpdateException ? e.message : e.toString();
      _logger.warning('Update check failed: $message', e, st);
      if (!_disposed) {
        state = state.copyWith(
          status: manual ? UpdateStatus.error : UpdateStatus.idle,
          currentVersion: currentVersion,
          errorMessage: manual ? message : null,
          lastCheckedAt: _clock(),
        );
      }
      return state;
    } finally {
      _checkingInFlight = false;
    }
  }

  /// Downloads the matched installer for the currently discovered [UpdateRuntimeState.latestRelease].
  Future<UpdateRuntimeState> downloadUpdate() async {
    final release = state.latestRelease;
    final asset = state.matchedAsset;
    if (release == null || asset == null) {
      return state;
    }
    if (state.status == UpdateStatus.downloading) {
      return state;
    }

    final settings = await ref.notifier(updateSettingsProvider).ensureLoaded();
    final existingPath = await _findVerifiedLocalInstaller(release.version, asset, settings);
    if (existingPath != null) {
      await _recordPendingCleanup(existingPath, release.version);
      if (!_disposed) {
        state = state.copyWith(
          status: UpdateStatus.downloaded,
          downloadedFilePath: existingPath,
          errorMessage: null,
        );
      }
      return state;
    }

    final cancelToken = UpdateCancelToken();
    _downloadCancelToken = cancelToken;
    _lastProgressUiUpdate = null;

    if (!_disposed) {
      state = state.copyWith(
        status: UpdateStatus.downloading,
        downloadedBytes: 0,
        totalBytes: asset.size,
        downloadedFilePath: null,
        errorMessage: null,
        bannerDismissed: false,
      );
    }

    try {
      final targetPath = await _resolveInstallerPath(release.version, asset.name, settings);
      final result = await _httpClient.downloadFile(
        asset.downloadUrl,
        destinationPath: targetPath,
        expectedSha256: asset.sha256,
        expectedSize: asset.size,
        cancelToken: cancelToken,
        onProgress: (received, total) {
          if (_disposed || cancelToken.isCancelled) {
            return;
          }
          final now = _clock();
          final last = _lastProgressUiUpdate;
          final finished = total != null && received >= total;
          if (!finished && last != null && now.difference(last) < const Duration(milliseconds: 120)) {
            return;
          }
          _lastProgressUiUpdate = now;
          state = state.copyWith(
            status: UpdateStatus.downloading,
            downloadedBytes: received,
            totalBytes: total ?? asset.size,
          );
        },
      );

      await _ensureWindowsMediumIntegrity(result.filePath);
      await _recordPendingCleanup(result.filePath, release.version);

      if (!_disposed) {
        state = state.copyWith(
          status: UpdateStatus.downloaded,
          downloadedBytes: result.bytesWritten,
          totalBytes: result.bytesWritten,
          downloadedFilePath: result.filePath,
          errorMessage: null,
        );
      }
      return state;
    } catch (e, st) {
      final wasCancelled = cancelToken.isCancelled;
      final message = e is UpdateException ? e.message : e.toString();
      if (!wasCancelled) {
        _logger.warning('Update download failed: $message', e, st);
      }
      if (!_disposed) {
        state = state.copyWith(
          status: wasCancelled ? UpdateStatus.available : UpdateStatus.error,
          downloadedBytes: 0,
          downloadedFilePath: null,
          errorMessage: wasCancelled ? null : message,
        );
      }
      return state;
    } finally {
      if (identical(_downloadCancelToken, cancelToken)) {
        _downloadCancelToken = null;
      }
    }
  }

  /// Cancels an active download and returns to [UpdateStatus.available].
  void cancelDownload() {
    _downloadCancelToken?.cancel();
  }

  /// Hides the floating update banner on ReceiveTab until the next check.
  void dismissBanner() {
    if (!_disposed) {
      state = state.copyWith(bannerDismissed: true);
    }
  }

  /// Launches the downloaded installer or reveals archive packages in the file manager.
  Future<void> installDownloadedUpdate(BuildContext context) async {
    final filePath = state.downloadedFilePath;
    if (filePath == null || filePath.isEmpty) {
      return;
    }
    final file = File(filePath);
    if (!await file.exists()) {
      if (!_disposed) {
        state = state.copyWith(
          status: UpdateStatus.available,
          downloadedFilePath: null,
        );
      }
      return;
    }

    final version = state.latestRelease?.version;
    if (version != null && version.isNotEmpty) {
      await _recordPendingCleanup(filePath, version);
    }

    final lower = filePath.toLowerCase();
    if (defaultTargetPlatform == TargetPlatform.android && lower.endsWith('.apk')) {
      if (context.mounted) {
        await openFile(context, FileType.apk, filePath);
      }
      return;
    }

    if (lower.endsWith('.zip') || lower.endsWith('.tar.gz') || lower.endsWith('.tgz')) {
      await openFolder(
        folderPath: p.dirname(filePath),
        fileName: p.basename(filePath),
      );
      return;
    }

    if (defaultTargetPlatform == TargetPlatform.linux && lower.endsWith('.appimage')) {
      try {
        await Process.run('chmod', ['+x', filePath]);
      } catch (e) {
        _logger.warning('Failed to mark AppImage executable: $e');
      }
      await openFolder(
        folderPath: p.dirname(filePath),
        fileName: p.basename(filePath),
      );
      return;
    }

    if (defaultTargetPlatform == TargetPlatform.windows && lower.endsWith('.exe')) {
      final launchPath = await _prepareWindowsExecutableForLaunch(filePath);
      final result = await OpenFile.open(launchPath);
      if (result.type == ResultType.done) {
        // Exit immediately so the installer does not collide with a tray-minimized instance.
        await destroyTray();
        await exitApp();
      } else if (context.mounted) {
        await openFile(context, FileType.other, launchPath);
      }
      return;
    }

    if (context.mounted) {
      await openFile(context, FileType.other, filePath);
    }
  }

  /// Opens the folder containing the downloaded installer.
  Future<void> openDownloadedFolder() async {
    final filePath = state.downloadedFilePath;
    if (filePath == null || filePath.isEmpty) {
      return;
    }
    await _ensureWindowsMediumIntegrity(filePath);
    final version = state.latestRelease?.version;
    if (version != null && version.isNotEmpty) {
      await _recordPendingCleanup(filePath, version);
    }
    await openFolder(
      folderPath: p.dirname(filePath),
      fileName: p.basename(filePath),
    );
  }

  /// Resolves the platform default directory used when no custom download path is set.
  Future<String> resolveDefaultDownloadDirectory() async {
    final dir = await _resolveDefaultDownloadRoot();
    return dir.path;
  }

  /// Opens the release page in the system browser if available.
  Future<void> openReleasePage() async {
    final uri = state.latestRelease?.htmlUrl;
    if (uri != null) {
      await launchUrl(uri, mode: LaunchMode.externalApplication);
      return;
    }

    final settings = await ref.notifier(updateSettingsProvider).ensureLoaded();
    if (settings.sourceType != UpdateSourceType.custom) {
      try {
        final repo = normalizeGithubRepo(settings.effectiveGithubRepo);
        await launchUrl(
          Uri.https('github.com', '/$repo/releases/latest'),
          mode: LaunchMode.externalApplication,
        );
      } catch (_) {}
    }
  }

  Future<UpdateReleaseInfo> _fetchLatestRelease(UpdateSettingsState settings) async {
    final candidates = buildMetadataCandidates(settings);
    Object? lastError;

    for (final candidate in candidates) {
      try {
        final response = await _httpClient.getJson(candidate.uri);
        return parseReleasePayload(
          response.decodedBody,
          baseUri: response.sameOriginBaseUri,
          mirrorUrl: settings.githubMirrorUrl,
          applyMirrorToAssets: candidate.applyMirrorToAssets,
        );
      } catch (e) {
        _logger.fine('Update candidate ${candidate.uri} failed: $e');
        lastError = e;
      }
    }

    if (lastError is UpdateException) {
      throw lastError;
    }
    throw UpdateException(lastError?.toString() ?? 'Failed to fetch update metadata.');
  }

  Future<String> _resolveCurrentVersion() async {
    final override = _currentVersionResolver;
    if (override != null) {
      return normalizeVersionString(await override());
    }
    final versionData = await ref.future(versionProvider);
    return versionData.displayVersion;
  }

  Future<UpdatePlatformTarget> _resolvePlatformTarget() async {
    final override = _platformTargetResolver;
    if (override != null) {
      return await override();
    }

    final platform = defaultTargetPlatform;
    final arch = UpdatePlatformTarget.detectHostArch();

    bool isPortable = false;
    try {
      isPortable = ref.read(persistenceProvider).isPortableMode();
    } catch (_) {}

    List<String> androidAbis = const [];
    if (platform == TargetPlatform.android) {
      try {
        final androidInfo = await DeviceInfoPlugin().androidInfo;
        androidAbis = androidInfo.supportedAbis;
      } catch (e) {
        _logger.warning('Could not read Android supported ABIs: $e');
      }
    }

    final isAppImage = platform == TargetPlatform.linux && (Platform.environment['APPIMAGE']?.isNotEmpty ?? false);
    final hasDpkg = platform == TargetPlatform.linux && File('/usr/bin/dpkg').existsSync();

    return UpdatePlatformTarget(
      platform: platform,
      arch: arch,
      isPortable: isPortable,
      androidAbis: androidAbis,
      isAppImage: isAppImage,
      hasDpkg: hasDpkg,
    );
  }

  Future<String> _resolveInstallerPath(
    String version,
    String rawAssetName,
    UpdateSettingsState settings,
  ) async {
    final safeFileName = _sanitizePathSegment(p.basename(rawAssetName), fallback: 'localsend-update');
    final customDir = settings.downloadDirectory.trim();
    if (customDir.isNotEmpty) {
      final dir = Directory(customDir);
      await dir.create(recursive: true);
      return p.join(dir.path, safeFileName);
    }

    final root = await _resolveDefaultDownloadRoot();
    final safeVersion = _sanitizePathSegment(version, fallback: 'latest');
    return p.join(root.path, safeVersion, safeFileName);
  }

  Future<Directory> _resolveDefaultDownloadRoot() async {
    final override = _downloadRootResolver;
    if (override != null) {
      final dir = await override();
      await dir.create(recursive: true);
      return dir;
    }

    if (defaultTargetPlatform == TargetPlatform.android) {
      final externalDir = await getExternalStorageDirectory();
      final base = externalDir ?? await getApplicationDocumentsDirectory();
      final dir = Directory(p.join(base.path, 'updates'));
      await dir.create(recursive: true);
      return dir;
    }

    try {
      final downloadsPath = await getDefaultDestinationDirectory();
      final dir = Directory(p.join(downloadsPath, 'LocalSend-Updates'));
      await dir.create(recursive: true);
      return dir;
    } catch (_) {
      final support = await getApplicationSupportDirectory();
      final dir = Directory(p.join(support.path, 'updates'));
      await dir.create(recursive: true);
      return dir;
    }
  }

  Future<void> _recordPendingCleanup(String filePath, String version) async {
    try {
      await ref
          .notifier(updateSettingsProvider)
          .setPendingCleanup(
            PendingInstallerCleanup(
              filePath: filePath,
              targetVersion: version,
            ),
          );
    } catch (e) {
      _logger.fine('Could not persist pending installer cleanup: $e');
    }
  }

  Future<void> _pruneEmptyDefaultVersionDir(Directory dir, String targetVersion) async {
    try {
      final defaultRoot = await _resolveDefaultDownloadRoot();
      final safeVersion = _sanitizePathSegment(targetVersion, fallback: 'latest');
      final expectedVersionDir = p.canonicalize(p.join(defaultRoot.path, safeVersion));
      final actualDir = p.canonicalize(dir.path);
      if (actualDir != expectedVersionDir) {
        return;
      }
      if (await dir.exists() && await dir.list().isEmpty) {
        await dir.delete();
      }
    } catch (_) {
      // Never fail cleanup if pruning the optional version folder fails.
    }
  }

  Future<String?> _findVerifiedLocalInstaller(
    String version,
    UpdateAsset asset,
    UpdateSettingsState settings,
  ) async {
    try {
      final path = await _resolveInstallerPath(version, asset.name, settings);
      final file = File(path);
      if (!await file.exists()) {
        return null;
      }
      final length = await file.length();
      if (length <= 0) {
        return null;
      }
      if (asset.size != null && asset.size! > 0 && length != asset.size) {
        return null;
      }
      if (asset.sha256 != null && asset.sha256!.trim().isNotEmpty) {
        final digest = await sha256.bind(file.openRead()).first;
        if (digest.toString().toLowerCase() != asset.sha256!.trim().toLowerCase()) {
          return null;
        }
      }
      return path;
    } catch (_) {
      return null;
    }
  }

  /// Raises the file's Windows Mandatory Integrity Level to Medium when a download
  /// directory (such as a sandboxed Downloads folder) applies `Low Mandatory Level`.
  ///
  /// Without Medium IL, Windows launches the Inno Setup `.exe` at Low Integrity,
  /// causing `ERROR_ACCESS_DENIED (5)` when Inno Setup creates `%TEMP%\is-*.tmp`.
  Future<bool> _ensureWindowsMediumIntegrity(String filePath) async {
    if (!Platform.isWindows || !filePath.toLowerCase().endsWith('.exe')) {
      return true;
    }
    try {
      final result = await Process.run('icacls.exe', [filePath, '/setintegritylevel', 'medium']);
      if (result.exitCode == 0) {
        return true;
      }
      _logger.warning('icacls /setintegritylevel medium failed (exit ${result.exitCode}): ${result.stderr}');
      return false;
    } catch (e) {
      _logger.warning('Could not update Windows integrity level for $filePath: $e');
      return false;
    }
  }

  /// Ensures a Windows `.exe` installer can run at Medium Integrity, falling back
  /// to a staged copy under the system temporary directory if `icacls` cannot
  /// update the file's integrity label in place (e.g. non-NTFS or restricted ACLs).
  Future<String> _prepareWindowsExecutableForLaunch(String filePath) async {
    if (await _ensureWindowsMediumIntegrity(filePath)) {
      return filePath;
    }
    try {
      final tempDir = await getTemporaryDirectory();
      final stagingDir = Directory(p.join(tempDir.path, 'LocalSend-Installer'));
      await stagingDir.create(recursive: true);
      final stagedPath = p.join(stagingDir.path, p.basename(filePath));
      await File(filePath).copy(stagedPath);
      await _ensureWindowsMediumIntegrity(stagedPath);
      return stagedPath;
    } catch (e) {
      _logger.warning('Could not stage Windows installer copy: $e');
      return filePath;
    }
  }

  static String _sanitizePathSegment(String input, {required String fallback}) {
    final sanitized = input.trim().replaceAll(RegExp(r'[^A-Za-z0-9._-]'), '_');
    if (sanitized.isEmpty || sanitized == '.' || sanitized == '..') {
      return fallback;
    }
    return sanitized;
  }
}
