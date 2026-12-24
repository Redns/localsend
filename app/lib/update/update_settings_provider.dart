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

    return UpdateSettingsState(
      sourceType: sourceType,
      githubRepo: githubRepo,
      githubMirrorUrl: githubMirrorUrl,
      customManifestUrl: customManifestUrl,
      autoCheck: autoCheck,
      autoDownload: autoDownload,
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
}

final updateSettingsProvider = NotifierProvider<UpdateSettingsService, UpdateSettingsState>((ref) {
  return UpdateSettingsService(SharedPreferencesUpdateSettingsStorage());
});

class UpdateSettingsService extends PureNotifier<UpdateSettingsState> {
  final UpdateSettingsStorage _storage;
  Future<UpdateSettingsState>? _loadFuture;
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
    super.dispose();
  }

  Future<UpdateSettingsState> ensureLoaded() {
    if (state.loaded) {
      return Future.value(state);
    }
    return _loadFuture ??= _load();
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
    await ensureLoaded();
    await _storage.setSourceType(sourceType);
    if (!_disposed) {
      state = state.copyWith(sourceType: sourceType, loaded: true);
    }
  }

  Future<void> setGithubRepo(String repo) async {
    await ensureLoaded();
    final trimmed = repo.trim();
    await _storage.setGithubRepo(trimmed);
    if (!_disposed) {
      state = state.copyWith(
        githubRepo: trimmed.isEmpty ? defaultUpdateGithubRepo : trimmed,
        loaded: true,
      );
    }
  }

  Future<void> setGithubMirrorUrl(String mirrorUrl) async {
    await ensureLoaded();
    final trimmed = mirrorUrl.trim();
    await _storage.setGithubMirrorUrl(trimmed);
    if (!_disposed) {
      state = state.copyWith(githubMirrorUrl: trimmed, loaded: true);
    }
  }

  Future<void> setCustomManifestUrl(String manifestUrl) async {
    await ensureLoaded();
    final trimmed = manifestUrl.trim();
    await _storage.setCustomManifestUrl(trimmed);
    if (!_disposed) {
      state = state.copyWith(customManifestUrl: trimmed, loaded: true);
    }
  }

  Future<void> setAutoCheck(bool enabled) async {
    await ensureLoaded();
    await _storage.setAutoCheck(enabled);
    if (!_disposed) {
      state = state.copyWith(autoCheck: enabled, loaded: true);
    }
  }

  Future<void> setAutoDownload(bool enabled) async {
    await ensureLoaded();
    await _storage.setAutoDownload(enabled);
    if (!_disposed) {
      state = state.copyWith(autoDownload: enabled, loaded: true);
    }
  }
}
