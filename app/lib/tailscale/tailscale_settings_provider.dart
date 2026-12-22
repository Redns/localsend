import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:localsend_app/tailscale/tailscale_auth_client.dart';
import 'package:refena_flutter/refena_flutter.dart';
import 'package:shared_preferences/shared_preferences.dart';

const _tailscaleEnabledKey = 'ls_tailscale_enabled';
const _tailscaleTailnetKey = 'ls_tailscale_tailnet';
const _tailscaleClientIdKey = 'ls_tailscale_client_id';
const _tailscaleClientSecretKey = 'ls_tailscale_client_secret';
const _tailscaleSecretSaltKey = 'ls_tailscale_secret_salt';

/// Immutable settings state for Tailscale discovery.
///
/// [toString] always redacts [clientSecret] so Refena debug observers and
/// crash logs never record the OAuth secret.
class TailscaleSettingsState {
  final bool enabled;
  final String tailnet;
  final String clientId;
  final String clientSecret;
  final bool loaded;

  const TailscaleSettingsState({
    this.enabled = false,
    this.tailnet = '',
    this.clientId = '',
    this.clientSecret = '',
    this.loaded = false,
  });

  TailscaleCredentials get credentials => TailscaleCredentials(
    tailnet: tailnet,
    clientId: clientId,
    clientSecret: clientSecret,
  );

  bool get isConfigured => credentials.isComplete;

  TailscaleSettingsState copyWith({
    bool? enabled,
    String? tailnet,
    String? clientId,
    String? clientSecret,
    bool? loaded,
  }) {
    return TailscaleSettingsState(
      enabled: enabled ?? this.enabled,
      tailnet: tailnet ?? this.tailnet,
      clientId: clientId ?? this.clientId,
      clientSecret: clientSecret ?? this.clientSecret,
      loaded: loaded ?? this.loaded,
    );
  }

  @override
  bool operator ==(Object other) {
    return identical(this, other) ||
        other is TailscaleSettingsState &&
            runtimeType == other.runtimeType &&
            enabled == other.enabled &&
            tailnet == other.tailnet &&
            clientId == other.clientId &&
            clientSecret == other.clientSecret &&
            loaded == other.loaded;
  }

  @override
  int get hashCode => Object.hash(enabled, tailnet, clientId, clientSecret, loaded);

  @override
  String toString() {
    return 'TailscaleSettingsState(enabled: $enabled, tailnet: ${tailnet.isEmpty ? '-' : tailnet}, '
        'clientId: $clientId, clientSecret: ${clientSecret.isEmpty ? '<empty>' : '<redacted>'}, loaded: $loaded)';
  }
}

/// Pluggable storage interface for Tailscale settings and OAuth client secret.
///
/// Isolated from LocalSend's `PersistenceService` so upstream updates to
/// `persistence_provider.dart` do not conflict, and so a platform keychain
/// backend (e.g. `flutter_secure_storage`) can be plugged in without changing callers.
abstract interface class TailscaleSettingsStorage {
  Future<TailscaleSettingsState> load();

  Future<void> setEnabled(bool enabled);

  Future<void> setTailnet(String tailnet);

  Future<void> setClientId(String clientId);

  Future<void> setClientSecret(String clientSecret);
}

/// Authenticated obfuscation codec for storing `client_secret` in preferences
/// without writing plaintext secrets directly into `settings.json`.
///
/// Uses HMAC-SHA256 in counter mode with a random 16-byte nonce and an
/// Encrypt-then-MAC HMAC-SHA256 tag.
class TailscaleSecretCodec {
  static const _versionPrefix = 'v1';

  static String encode(String plaintext, {required List<int> keyMaterial, Random? random}) {
    if (plaintext.isEmpty) {
      return '';
    }

    final rng = random ?? Random.secure();
    final nonce = Uint8List.fromList(List<int>.generate(16, (_) => rng.nextInt(256)));
    final plainBytes = utf8.encode(plaintext);
    final encKey = _deriveSubkey(keyMaterial, 'enc');
    final macKey = _deriveSubkey(keyMaterial, 'mac');
    final keystream = _generateKeystream(encKey, nonce, plainBytes.length);

    final cipherBytes = Uint8List(plainBytes.length);
    for (int i = 0; i < plainBytes.length; i++) {
      cipherBytes[i] = plainBytes[i] ^ keystream[i];
    }

    final mac = Hmac(sha256, macKey).convert([...nonce, ...cipherBytes]).bytes;
    return '$_versionPrefix:${base64UrlEncode(nonce)}:${base64UrlEncode(cipherBytes)}:${base64UrlEncode(mac)}';
  }

  static String decode(String encoded, {required List<int> keyMaterial}) {
    if (encoded.isEmpty) {
      return '';
    }

    final parts = encoded.split(':');
    if (parts.length != 4 || parts[0] != _versionPrefix) {
      return '';
    }

    try {
      final nonce = base64Url.decode(parts[1]);
      final cipherBytes = base64Url.decode(parts[2]);
      final expectedMac = base64Url.decode(parts[3]);
      final encKey = _deriveSubkey(keyMaterial, 'enc');
      final macKey = _deriveSubkey(keyMaterial, 'mac');
      final actualMac = Hmac(sha256, macKey).convert([...nonce, ...cipherBytes]).bytes;

      if (!_constantTimeEquals(actualMac, expectedMac)) {
        return '';
      }

      final keystream = _generateKeystream(encKey, nonce, cipherBytes.length);
      final plainBytes = Uint8List(cipherBytes.length);
      for (int i = 0; i < cipherBytes.length; i++) {
        plainBytes[i] = cipherBytes[i] ^ keystream[i];
      }
      return utf8.decode(plainBytes);
    } catch (_) {
      return '';
    }
  }

  static List<int> _deriveSubkey(List<int> keyMaterial, String purpose) {
    return Hmac(sha256, keyMaterial).convert(utf8.encode('localsend-tailscale-$purpose')).bytes;
  }

  static Uint8List _generateKeystream(List<int> encKey, List<int> nonce, int length) {
    final result = Uint8List(length);
    final hmac = Hmac(sha256, encKey);
    int offset = 0;
    int counter = 0;
    while (offset < length) {
      final counterBytes = [
        (counter >> 24) & 0xff,
        (counter >> 16) & 0xff,
        (counter >> 8) & 0xff,
        counter & 0xff,
      ];
      final block = hmac.convert([...nonce, ...counterBytes]).bytes;
      for (int i = 0; i < block.length && offset < length; i++) {
        result[offset++] = block[i];
      }
      counter++;
    }
    return result;
  }

  static bool _constantTimeEquals(List<int> a, List<int> b) {
    if (a.length != b.length) {
      return false;
    }
    int diff = 0;
    for (int i = 0; i < a.length; i++) {
      diff |= a[i] ^ b[i];
    }
    return diff == 0;
  }
}

/// Default [TailscaleSettingsStorage] using LocalSend's configured [SharedPreferences] store.
///
/// Reuses the exact store initialized by `PersistenceService.initialize()`
/// (including Windows file store and portable mode) without modifying
/// `PersistenceService`.
class SharedPreferencesTailscaleSettingsStorage implements TailscaleSettingsStorage {
  Future<SharedPreferences>? _prefsFuture;

  SharedPreferencesTailscaleSettingsStorage({SharedPreferences? prefs}) : _prefsFuture = prefs != null ? Future.value(prefs) : null;

  Future<SharedPreferences> _getPrefs() {
    return _prefsFuture ??= SharedPreferences.getInstance();
  }

  Future<List<int>> _getOrCreateKeyMaterial(SharedPreferences prefs) async {
    var salt = prefs.getString(_tailscaleSecretSaltKey);
    if (salt == null || salt.isEmpty) {
      final rng = Random.secure();
      final bytes = List<int>.generate(32, (_) => rng.nextInt(256));
      salt = base64UrlEncode(bytes);
      await prefs.setString(_tailscaleSecretSaltKey, salt);
    }
    final showToken = prefs.getString('ls_show_token') ?? '';
    return sha256.convert(utf8.encode('$salt:$showToken:localsend-tailscale-v1')).bytes;
  }

  @override
  Future<TailscaleSettingsState> load() async {
    final prefs = await _getPrefs();
    final enabled = prefs.getBool(_tailscaleEnabledKey) ?? false;
    final tailnet = prefs.getString(_tailscaleTailnetKey) ?? '';
    final clientId = prefs.getString(_tailscaleClientIdKey) ?? '';
    final rawSecret = prefs.getString(_tailscaleClientSecretKey) ?? '';
    final clientSecret = rawSecret.isEmpty
        ? ''
        : TailscaleSecretCodec.decode(
            rawSecret,
            keyMaterial: await _getOrCreateKeyMaterial(prefs),
          );

    return TailscaleSettingsState(
      enabled: enabled,
      tailnet: tailnet,
      clientId: clientId,
      clientSecret: clientSecret,
      loaded: true,
    );
  }

  @override
  Future<void> setEnabled(bool enabled) async {
    final prefs = await _getPrefs();
    await prefs.setBool(_tailscaleEnabledKey, enabled);
  }

  @override
  Future<void> setTailnet(String tailnet) async {
    final prefs = await _getPrefs();
    final trimmed = tailnet.trim();
    if (trimmed.isEmpty) {
      await prefs.remove(_tailscaleTailnetKey);
    } else {
      await prefs.setString(_tailscaleTailnetKey, trimmed);
    }
  }

  @override
  Future<void> setClientId(String clientId) async {
    final prefs = await _getPrefs();
    final trimmed = clientId.trim();
    if (trimmed.isEmpty) {
      await prefs.remove(_tailscaleClientIdKey);
    } else {
      await prefs.setString(_tailscaleClientIdKey, trimmed);
    }
  }

  @override
  Future<void> setClientSecret(String clientSecret) async {
    final prefs = await _getPrefs();
    if (clientSecret.isEmpty) {
      await prefs.remove(_tailscaleClientSecretKey);
    } else {
      final keyMaterial = await _getOrCreateKeyMaterial(prefs);
      final encoded = TailscaleSecretCodec.encode(clientSecret, keyMaterial: keyMaterial);
      await prefs.setString(_tailscaleClientSecretKey, encoded);
    }
  }
}

final tailscaleSettingsProvider = NotifierProvider<TailscaleSettingsService, TailscaleSettingsState>((ref) {
  return TailscaleSettingsService(SharedPreferencesTailscaleSettingsStorage());
});

class TailscaleSettingsService extends PureNotifier<TailscaleSettingsState> {
  final TailscaleSettingsStorage _storage;
  Future<TailscaleSettingsState>? _loadFuture;
  bool _disposed = false;

  TailscaleSettingsService(this._storage);

  @override
  TailscaleSettingsState init() {
    // ignore: discarded_futures
    Future.microtask(ensureLoaded);
    return const TailscaleSettingsState();
  }

  @override
  String describeState(TailscaleSettingsState state) => state.toString();

  @override
  void dispose() {
    _disposed = true;
    super.dispose();
  }

  /// Ensures persisted settings have been loaded into memory.
  Future<TailscaleSettingsState> ensureLoaded() {
    if (state.loaded) {
      return Future.value(state);
    }
    return _loadFuture ??= _load();
  }

  Future<TailscaleSettingsState> _load() async {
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

  Future<void> setEnabled(bool enabled) async {
    await ensureLoaded();
    await _storage.setEnabled(enabled);
    if (!_disposed) {
      state = state.copyWith(enabled: enabled, loaded: true);
    }
  }

  Future<void> setTailnet(String tailnet) async {
    await ensureLoaded();
    final trimmed = tailnet.trim();
    await _storage.setTailnet(trimmed);
    if (!_disposed) {
      state = state.copyWith(tailnet: trimmed, loaded: true);
    }
  }

  Future<void> setClientId(String clientId) async {
    await ensureLoaded();
    final trimmed = clientId.trim();
    await _storage.setClientId(trimmed);
    if (!_disposed) {
      state = state.copyWith(clientId: trimmed, loaded: true);
    }
  }

  Future<void> setClientSecret(String clientSecret) async {
    await ensureLoaded();
    await _storage.setClientSecret(clientSecret);
    if (!_disposed) {
      state = state.copyWith(clientSecret: clientSecret, loaded: true);
    }
  }
}
