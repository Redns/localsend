import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:logging/logging.dart';

final _logger = Logger('TailscaleAuth');

/// Lightweight HTTP response returned by [TailscaleHttpTransport].
class TailscaleHttpResponse {
  final int statusCode;
  final String body;

  const TailscaleHttpResponse({
    required this.statusCode,
    required this.body,
  });
}

/// Minimal HTTP transport abstraction used by Tailscale auth and API clients.
///
/// Using this interface keeps the module free of extra third-party HTTP
/// dependencies while making OAuth and API calls straightforward to mock in tests.
abstract interface class TailscaleHttpTransport {
  Future<TailscaleHttpResponse> postForm(
    Uri uri, {
    required Map<String, String> fields,
    Map<String, String>? headers,
    required Duration timeout,
  });

  Future<TailscaleHttpResponse> get(
    Uri uri, {
    Map<String, String>? headers,
    required Duration timeout,
  });

  void close();
}

/// Default [TailscaleHttpTransport] backed by `dart:io` [HttpClient].
class DartIoTailscaleHttpTransport implements TailscaleHttpTransport {
  final HttpClient _client;

  DartIoTailscaleHttpTransport({HttpClient? client}) : _client = client ?? HttpClient();

  @override
  Future<TailscaleHttpResponse> postForm(
    Uri uri, {
    required Map<String, String> fields,
    Map<String, String>? headers,
    required Duration timeout,
  }) async {
    _client.connectionTimeout = timeout;
    final request = await _client.postUrl(uri).timeout(timeout);
    try {
      request.headers.set(HttpHeaders.contentTypeHeader, 'application/x-www-form-urlencoded');
      request.headers.set(HttpHeaders.acceptHeader, 'application/json');
      headers?.forEach(request.headers.set);

      final encodedBody = Uri(queryParameters: fields).query;
      final bodyBytes = utf8.encode(encodedBody);
      request.headers.contentLength = bodyBytes.length;
      request.add(bodyBytes);

      final response = await request.close().timeout(timeout);
      final responseBody = await utf8.decoder.bind(response).join().timeout(timeout);
      return TailscaleHttpResponse(
        statusCode: response.statusCode,
        body: responseBody,
      );
    } on TimeoutException {
      request.abort();
      rethrow;
    }
  }

  @override
  Future<TailscaleHttpResponse> get(
    Uri uri, {
    Map<String, String>? headers,
    required Duration timeout,
  }) async {
    _client.connectionTimeout = timeout;
    final request = await _client.getUrl(uri).timeout(timeout);
    try {
      request.headers.set(HttpHeaders.acceptHeader, 'application/json');
      headers?.forEach(request.headers.set);

      final response = await request.close().timeout(timeout);
      final responseBody = await utf8.decoder.bind(response).join().timeout(timeout);
      return TailscaleHttpResponse(
        statusCode: response.statusCode,
        body: responseBody,
      );
    } on TimeoutException {
      request.abort();
      rethrow;
    }
  }

  @override
  void close() {
    _client.close(force: true);
  }
}

/// OAuth Client Credentials used to authenticate against the Tailscale API.
class TailscaleCredentials {
  final String tailnet;
  final String clientId;
  final String clientSecret;

  const TailscaleCredentials({
    required this.tailnet,
    required this.clientId,
    required this.clientSecret,
  });

  /// Tailnet path segment; defaults to `-` (the authenticated account's default tailnet).
  String get effectiveTailnet {
    final trimmed = tailnet.trim();
    return trimmed.isEmpty ? '-' : trimmed;
  }

  bool get isComplete => clientId.trim().isNotEmpty && clientSecret.isNotEmpty;

  @override
  bool operator ==(Object other) {
    return identical(this, other) ||
        other is TailscaleCredentials &&
            runtimeType == other.runtimeType &&
            tailnet == other.tailnet &&
            clientId == other.clientId &&
            clientSecret == other.clientSecret;
  }

  @override
  int get hashCode => Object.hash(tailnet, clientId, clientSecret);

  @override
  String toString() {
    final redacted = clientSecret.isEmpty ? '<empty>' : '<redacted>';
    return 'TailscaleCredentials(tailnet: $effectiveTailnet, clientId: ${clientId.trim()}, clientSecret: $redacted)';
  }
}

/// Exception thrown when obtaining a Tailscale OAuth access token fails.
///
/// Messages are guaranteed not to contain the raw `client_secret`.
class TailscaleAuthException implements Exception {
  final String message;
  final int? statusCode;

  const TailscaleAuthException(this.message, {this.statusCode});

  @override
  String toString() => message;
}

/// Manages Tailscale OAuth Client Credentials tokens with in-memory caching.
///
/// Tokens are cached strictly in RAM and automatically refreshed when within
/// [refreshBuffer] (default 60 seconds) of expiry.
class TailscaleAuthClient {
  static final Uri defaultTokenEndpoint = Uri.https('api.tailscale.com', '/api/v2/oauth/token');
  static const Duration defaultRefreshBuffer = Duration(seconds: 60);
  static const Duration defaultTimeout = Duration(seconds: 10);
  static const Duration _fallbackTokenTtl = Duration(hours: 1);

  final TailscaleHttpTransport _transport;
  final Uri _tokenEndpoint;
  final DateTime Function() _clock;
  final Duration _refreshBuffer;
  final Duration _timeout;

  _CachedAccessToken? _cachedToken;
  String? _inFlightCredentialKey;
  Future<String>? _inFlightRequest;

  TailscaleAuthClient({
    TailscaleHttpTransport? transport,
    Uri? tokenEndpoint,
    DateTime Function()? clock,
    Duration refreshBuffer = defaultRefreshBuffer,
    Duration timeout = defaultTimeout,
  }) : _transport = transport ?? DartIoTailscaleHttpTransport(),
       _tokenEndpoint = tokenEndpoint ?? defaultTokenEndpoint,
       _clock = clock ?? DateTime.now,
       _refreshBuffer = refreshBuffer,
       _timeout = timeout;

  /// Returns a valid OAuth bearer token for [credentials].
  ///
  /// Reuses the cached in-memory token unless [forceRefresh] is true,
  /// the credentials have changed, or the token is within [defaultRefreshBuffer]
  /// of expiration.
  Future<String> getAccessToken(
    TailscaleCredentials credentials, {
    bool forceRefresh = false,
  }) async {
    final trimmedClientId = credentials.clientId.trim();
    if (trimmedClientId.isEmpty || credentials.clientSecret.isEmpty) {
      throw const TailscaleAuthException('Missing Tailscale OAuth Client ID or Client Secret.');
    }

    final credentialKey = _computeCredentialKey(trimmedClientId, credentials.clientSecret);
    final now = _clock();
    final cached = _cachedToken;

    if (!forceRefresh && cached != null && cached.credentialKey == credentialKey && !_isExpiringSoon(cached.expiresAt, now)) {
      return cached.accessToken;
    }

    if (!forceRefresh && _inFlightRequest != null && _inFlightCredentialKey == credentialKey) {
      return _inFlightRequest!;
    }

    final request = _requestNewToken(
      clientId: trimmedClientId,
      clientSecret: credentials.clientSecret,
      credentialKey: credentialKey,
    );
    _inFlightCredentialKey = credentialKey;
    _inFlightRequest = request;

    try {
      return await request;
    } finally {
      if (identical(_inFlightRequest, request)) {
        _inFlightRequest = null;
        _inFlightCredentialKey = null;
      }
    }
  }

  /// Clears any cached token from memory.
  void invalidateCache() {
    _cachedToken = null;
  }

  bool _isExpiringSoon(DateTime expiresAt, DateTime now) {
    return !now.add(_refreshBuffer).isBefore(expiresAt);
  }

  Future<String> _requestNewToken({
    required String clientId,
    required String clientSecret,
    required String credentialKey,
  }) async {
    final TailscaleHttpResponse response;
    try {
      response = await _transport.postForm(
        _tokenEndpoint,
        fields: {
          'client_id': clientId,
          'client_secret': clientSecret,
          'grant_type': 'client_credentials',
        },
        timeout: _timeout,
      );
    } on TimeoutException {
      _logger.warning('Tailscale OAuth token request timed out.');
      throw const TailscaleAuthException('OAuth token request timed out.');
    } catch (e) {
      final sanitized = sanitizeTailscaleSecret(e.toString(), secret: clientSecret);
      _logger.warning('Tailscale OAuth token request failed: $sanitized');
      throw TailscaleAuthException('OAuth token request failed: $sanitized');
    }

    if (response.statusCode != HttpStatus.ok) {
      final detail = _extractSafeErrorDetail(response.body, secret: clientSecret);
      _logger.warning('Tailscale OAuth token endpoint returned HTTP ${response.statusCode}.');
      throw TailscaleAuthException(
        detail != null
            ? 'OAuth authentication failed (HTTP ${response.statusCode}): $detail'
            : 'OAuth authentication failed (HTTP ${response.statusCode}).',
        statusCode: response.statusCode,
      );
    }

    final Object? decoded;
    try {
      decoded = jsonDecode(response.body);
    } catch (_) {
      throw const TailscaleAuthException('Invalid JSON response from Tailscale OAuth endpoint.');
    }

    if (decoded is! Map<String, dynamic>) {
      throw const TailscaleAuthException('Unexpected response format from Tailscale OAuth endpoint.');
    }

    final accessToken = decoded['access_token'];
    if (accessToken is! String || accessToken.isEmpty) {
      throw const TailscaleAuthException('Tailscale OAuth response did not include an access_token.');
    }

    final expiresInRaw = decoded['expires_in'];
    final ttl = switch (expiresInRaw) {
      final int seconds when seconds > 0 => Duration(seconds: seconds),
      final num seconds when seconds > 0 => Duration(seconds: seconds.floor()),
      _ => _fallbackTokenTtl,
    };

    final fetchedAt = _clock();
    _cachedToken = _CachedAccessToken(
      credentialKey: credentialKey,
      accessToken: accessToken,
      expiresAt: fetchedAt.add(ttl),
    );
    return accessToken;
  }

  static String _computeCredentialKey(String clientId, String clientSecret) {
    return sha256.convert(utf8.encode('$clientId\x00$clientSecret')).toString();
  }

  static String? _extractSafeErrorDetail(String body, {required String secret}) {
    try {
      final decoded = jsonDecode(body);
      if (decoded is Map<String, dynamic>) {
        final raw = decoded['error_description'] ?? decoded['message'] ?? decoded['error'];
        if (raw is String && raw.trim().isNotEmpty) {
          return sanitizeTailscaleSecret(raw.trim(), secret: secret);
        }
      }
    } catch (_) {
      // Non-JSON error bodies are ignored to avoid leaking unexpected content.
    }
    return null;
  }
}

/// Removes any accidental occurrence of [secret] or [token] from a diagnostic string.
String sanitizeTailscaleSecret(String input, {String? secret, String? token}) {
  var result = input;
  if (secret != null && secret.isNotEmpty) {
    result = result.replaceAll(secret, '<redacted>');
  }
  if (token != null && token.isNotEmpty) {
    result = result.replaceAll(token, '<redacted>');
  }
  return result;
}

class _CachedAccessToken {
  final String credentialKey;
  final String accessToken;
  final DateTime expiresAt;

  const _CachedAccessToken({
    required this.credentialKey,
    required this.accessToken,
    required this.expiresAt,
  });
}
