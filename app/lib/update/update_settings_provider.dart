import 'dart:async';

import 'package:collection/collection.dart';
import 'package:localsend_app/update/update_models.dart';
import 'package:refena_flutter/refena_flutter.dart';
import 'package:shared_preferences/shared_preferences.dart';

const _updateSourceTypeKey = 'ls_update_source_type';
const _updateGithubRepoKey = 'ls_update_github_repo';
const _updateGithubMirrorUrlKey = 'ls_update_github_mirror_url';
const _updateCustomManifestUrlKey = 'ls_update_custom_manifest_url';
const _updateAutoCheckKey = 'ls_update_auto_check';
const _updateAutoDownloadKey = 'ls_update_auto_download';
const _updateDownloadDirectoryKey = 'ls_update_download_directory';
const _updateAutoDeleteInstallerKey = 'ls_update_auto_delete_installer';
const _updatePendingCleanupPathKey = 'ls_update_pending_cleanup_path';
const _updatePendingCleanupVersionKey = 'ls_update_pending_cleanup_version';

/// Pluggable storage interface for auto-update preferences.
///
/// Reuses LocalSend's configured [SharedPreferences] backend (including
/// Windows file store and portable mode) without modifying `PersistenceService`.
abstract interface class UpdateSettingsStorage {
  Future<UpdateSettingsState> load();

  Future<void> setSourceType(UpdateSourceType sourceType);

  Future<void> setGithubRepo(String repo);

  Future<void> setGithubMirrorUrl(String mirrorUrl);

  Future<void> setCustomManifestUrl(String manifestUrl);

  Future<void> setAutoCheck(bool enabled);

  Future<void> setAutoDownload(bool enabled);

  Future<void> setDownloadDirectory(String directory);

  Future<void> setAutoDeleteInstaller(bool enabled);

  Future<PendingInstallerCleanup?> loadPendingCleanup();

  Future<void> setPendingCleanup(PendingInstallerCleanup? cleanup);
}

class SharedPreferencesUpdateSettingsStorage implements UpdateSettingsStorage {
  Future<SharedPreferences>? _prefsFuture;

  SharedPreferencesUpdateSettingsStorage({SharedPreferences? prefs}) : _prefsFuture = prefs != null ? Future.value(prefs) : null;

  Future<SharedPreferences> _getPrefs() {
    return _prefsFuture ??= SharedPreferences.getInstance();
  }

  @override
  Future<UpdateSettingsState> load() async {
    final prefs = await _getPrefs();
    final sourceRaw = prefs.getString(_updateSourceTypeKey);
    final sourceType = UpdateSourceType.values.firstWhereOrNull((v) => v.name == sourceRaw) ?? UpdateSourceType.github;
    final githubRepo = prefs.getString(_updateGithubRepoKey) ?? defaultUpdateGithubRepo;
    final githubMirrorUrl = prefs.getString(_updateGithubMirrorUrlKey) ?? '';
    final customManifestUrl = prefs.getString(_updateCustomManifestUrlKey) ?? '';
    final autoCheck = prefs.getBool(_updateAutoCheckKey) ?? false;
    final autoDownload = prefs.getBool(_updateAutoDownloadKey) ?? false;
    final downloadDirectory = prefs.getString(_updateDownloadDirectoryKey) ?? '';
    final autoDeleteInstaller = prefs.getBool(_updateAutoDeleteInstallerKey) ?? false;

    return UpdateSettingsState(
      sourceType: sourceType,
      githubRepo: githubRepo,
      githubMirrorUrl: githubMirrorUrl,
      customManifestUrl: customManifestUrl,
      autoCheck: autoCheck,
      autoDownload: autoDownload,
      downloadDirectory: downloadDirectory,
      autoDeleteInstaller: autoDeleteInstaller,
      loaded: true,
    );
  }

  @override
  Future<void> setSourceType(UpdateSourceType sourceType) async {
    final prefs = await _getPrefs();
    await prefs.setString(_updateSourceTypeKey, sourceType.name);
  }

  @override
  Future<void> setGithubRepo(String repo) async {
    final prefs = await _getPrefs();
    final trimmed = repo.trim();
    if (trimmed.isEmpty) {
      await prefs.remove(_updateGithubRepoKey);
    } else {
      await prefs.setString(_updateGithubRepoKey, trimmed);
    }
  }

  @override
  Future<void> setGithubMirrorUrl(String mirrorUrl) async {
    final prefs = await _getPrefs();
    final trimmed = mirrorUrl.trim();
    if (trimmed.isEmpty) {
      await prefs.remove(_updateGithubMirrorUrlKey);
    } else {
      await prefs.setString(_updateGithubMirrorUrlKey, trimmed);
    }
  }

  @override
  Future<void> setCustomManifestUrl(String manifestUrl) async {
    final prefs = await _getPrefs();
    final trimmed = manifestUrl.trim();
    if (trimmed.isEmpty) {
      await prefs.remove(_updateCustomManifestUrlKey);
    } else {
      await prefs.setString(_updateCustomManifestUrlKey, trimmed);
    }
  }

  @override
  Future<void> setAutoCheck(bool enabled) async {
    final prefs = await _getPrefs();
    await prefs.setBool(_updateAutoCheckKey, enabled);
  }

  @override
  Future<void> setAutoDownload(bool enabled) async {
    final prefs = await _getPrefs();
    await prefs.setBool(_updateAutoDownloadKey, enabled);
  }

  @override
  Future<void> setDownloadDirectory(String directory) async {
    final prefs = await _getPrefs();
    final trimmed = directory.trim();
    if (trimmed.isEmpty) {
      await prefs.remove(_updateDownloadDirectoryKey);
    } else {
      await prefs.setString(_updateDownloadDirectoryKey, trimmed);
    }
  }

  @override
  Future<void> setAutoDeleteInstaller(bool enabled) async {
    final prefs = await _getPrefs();
    await prefs.setBool(_updateAutoDeleteInstallerKey, enabled);
  }

  @override
  Future<PendingInstallerCleanup?> loadPendingCleanup() async {
    final prefs = await _getPrefs();
    final filePath = prefs.getString(_updatePendingCleanupPathKey)?.trim() ?? '';
    final targetVersion = prefs.getString(_updatePendingCleanupVersionKey)?.trim() ?? '';
    if (filePath.isEmpty || targetVersion.isEmpty) {
      return null;
    }
    return PendingInstallerCleanup(
      filePath: filePath,
      targetVersion: targetVersion,
    );
  }

  @override
  Future<void> setPendingCleanup(PendingInstallerCleanup? cleanup) async {
    final prefs = await _getPrefs();
    if (cleanup == null || cleanup.filePath.trim().isEmpty || cleanup.targetVersion.trim().isEmpty) {
      await prefs.remove(_updatePendingCleanupPathKey);
      await prefs.remove(_updatePendingCleanupVersionKey);
    } else {
      await prefs.setString(_updatePendingCleanupPathKey, cleanup.filePath.trim());
      await prefs.setString(_updatePendingCleanupVersionKey, cleanup.targetVersion.trim());
    }
  }
}

final updateSettingsProvider = NotifierProvider<UpdateSettingsService, UpdateSettingsState>((ref) {
  return UpdateSettingsService(SharedPreferencesUpdateSettingsStorage());
});

class UpdateSettingsService extends PureNotifier<UpdateSettingsState> {
  final UpdateSettingsStorage _storage;
  Future<UpdateSettingsState>? _loadFuture;
  Timer? _textPersistDebounce;
  bool _dirtyRepo = false;
  bool _dirtyMirror = false;
  bool _dirtyCustomUrl = false;
  bool _disposed = false;

  UpdateSettingsService(this._storage);

  @override
  UpdateSettingsState init() {
    // ignore: discarded_futures
    Future.microtask(ensureLoaded);
    return const UpdateSettingsState();
  }

  @override
  void dispose() {
    _disposed = true;
    _textPersistDebounce?.cancel();
    unawaited(_flushPendingTextWrites());
    super.dispose();
  }

  Future<UpdateSettingsState> ensureLoaded() async {
    if (!state.loaded) {
      await (_loadFuture ??= _load());
    }
    await _flushPendingTextWrites();
    return state;
  }

  Future<UpdateSettingsState> _load() async {
    try {
      final loaded = await _storage.load();
      if (!_disposed && !state.loaded) {
        state = loaded.copyWith(loaded: true);
      }
      return state;
    } catch (_) {
      if (!_disposed && !state.loaded) {
        state = state.copyWith(loaded: true);
      }
      return state;
    }
  }

  Future<void> setSourceType(UpdateSourceType sourceType) async {
    if (state.sourceType == sourceType && state.loaded) {
      return;
    }
    if (!_disposed) {
      state = state.copyWith(sourceType: sourceType, loaded: true);
    }
    // Defer synchronous Windows file writes until after the current frame paints.
    await Future<void>.delayed(Duration.zero);
    await _storage.setSourceType(sourceType);
  }

  void setGithubRepo(String repo) {
    final trimmed = repo.trim();
    if (!_disposed) {
      state = state.copyWith(
        githubRepo: trimmed.isEmpty ? defaultUpdateGithubRepo : trimmed,
        loaded: true,
      );
    }
    _dirtyRepo = true;
    _scheduleTextPersist();
  }

  void setGithubMirrorUrl(String mirrorUrl) {
    final trimmed = mirrorUrl.trim();
    if (!_disposed) {
      state = state.copyWith(githubMirrorUrl: trimmed, loaded: true);
    }
    _dirtyMirror = true;
    _scheduleTextPersist();
  }

  void setCustomManifestUrl(String manifestUrl) {
    final trimmed = manifestUrl.trim();
    if (!_disposed) {
      state = state.copyWith(customManifestUrl: trimmed, loaded: true);
    }
    _dirtyCustomUrl = true;
    _scheduleTextPersist();
  }

  Future<void> setAutoCheck(bool enabled) async {
    if (state.autoCheck == enabled && state.loaded) {
      return;
    }
    if (!_disposed) {
      state = state.copyWith(autoCheck: enabled, loaded: true);
    }
    await Future<void>.delayed(Duration.zero);
    await _storage.setAutoCheck(enabled);
  }

  Future<void> setAutoDownload(bool enabled) async {
    if (state.autoDownload == enabled && state.loaded) {
      return;
    }
    if (!_disposed) {
      state = state.copyWith(autoDownload: enabled, loaded: true);
    }
    await Future<void>.delayed(Duration.zero);
    await _storage.setAutoDownload(enabled);
  }

  Future<void> setDownloadDirectory(String directory) async {
    final trimmed = directory.trim();
    if (state.downloadDirectory == trimmed && state.loaded) {
      return;
    }
    if (!_disposed) {
      state = state.copyWith(downloadDirectory: trimmed, loaded: true);
    }
    await Future<void>.delayed(Duration.zero);
    await _storage.setDownloadDirectory(trimmed);
  }

  Future<void> setAutoDeleteInstaller(bool enabled) async {
    if (state.autoDeleteInstaller == enabled && state.loaded) {
      return;
    }
    if (!_disposed) {
      state = state.copyWith(autoDeleteInstaller: enabled, loaded: true);
    }
    await Future<void>.delayed(Duration.zero);
    await _storage.setAutoDeleteInstaller(enabled);
  }

  Future<PendingInstallerCleanup?> loadPendingCleanup() {
    return _storage.loadPendingCleanup();
  }

  Future<void> setPendingCleanup(PendingInstallerCleanup? cleanup) {
    return _storage.setPendingCleanup(cleanup);
  }

  void _scheduleTextPersist() {
    _textPersistDebounce?.cancel();
    _textPersistDebounce = Timer(const Duration(milliseconds: 250), () {
      unawaited(_flushPendingTextWrites());
    });
  }

  Future<void> _flushPendingTextWrites() async {
    _textPersistDebounce?.cancel();
    _textPersistDebounce = null;
    if (_dirtyRepo) {
      _dirtyRepo = false;
      await _storage.setGithubRepo(state.githubRepo);
    }
    if (_dirtyMirror) {
      _dirtyMirror = false;
      await _storage.setGithubMirrorUrl(state.githubMirrorUrl);
    }
    if (_dirtyCustomUrl) {
      _dirtyCustomUrl = false;
      await _storage.setCustomManifestUrl(state.customManifestUrl);
    }
  }
}
