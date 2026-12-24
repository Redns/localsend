import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:localsend_app/update/update_models.dart';
import 'package:win32_registry/win32_registry.dart';

/// Result of fetching a JSON metadata endpoint, including [sameOriginBaseUri]
/// so relative asset URLs resolve against the manifest host rather than an
/// external CDN redirect target (e.g. `objects.githubusercontent.com`).
class UpdateJsonResponse {
  final int statusCode;
  final Object? decodedBody;
  final Uri sameOriginBaseUri;

  const UpdateJsonResponse({
    required this.statusCode,
    required this.decodedBody,
    required this.sameOriginBaseUri,
  });
}

/// Cooperative cancellation token for in-progress update downloads.
class UpdateCancelToken {
  bool _cancelled = false;
  final List<void Function()> _listeners = [];

  bool get isCancelled => _cancelled;

  void cancel() {
    if (_cancelled) {
      return;
    }
    _cancelled = true;
    final callbacks = List<void Function()>.of(_listeners);
    _listeners.clear();
    for (final callback in callbacks) {
      try {
        callback();
      } catch (_) {
        // Ignore cleanup listener errors.
      }
    }
  }

  void addListener(void Function() listener) {
    if (_cancelled) {
      listener();
    } else {
      _listeners.add(listener);
    }
  }
}

/// Result of downloading an installer file.
class UpdateDownloadResult {
  final String filePath;
  final int bytesWritten;
  final String sha256Hex;

  const UpdateDownloadResult({
    required this.filePath,
    required this.bytesWritten,
    required this.sha256Hex,
  });
}

/// Minimal HTTP client abstraction for checking and downloading updates.
abstract interface class UpdateHttpClient {
  Future<UpdateJsonResponse> getJson(
    Uri uri, {
    Duration timeout = const Duration(seconds: 15),
  });

  Future<UpdateDownloadResult> downloadFile(
    Uri uri, {
    required String destinationPath,
    String? expectedSha256,
    int? expectedSize,
    void Function(int receivedBytes, int? totalBytes)? onProgress,
    UpdateCancelToken? cancelToken,
    Duration connectTimeout = const Duration(seconds: 20),
  });

  void close();
}

/// Resolves the proxy directive (`PROXY host:port` or `DIRECT`) for [uri],
/// checking environment variables first and falling back to Windows Internet
/// Settings registry when running as a Windows GUI app without env proxies.
String resolveSystemProxyForUri(Uri uri, {Map<String, String>? environment}) {
  final envProxy = HttpClient.findProxyFromEnvironment(uri, environment: environment);
  if (envProxy != 'DIRECT') {
    return envProxy;
  }

  if (!Platform.isWindows) {
    return 'DIRECT';
  }

  return _readWindowsRegistryProxy(uri);
}

String _readWindowsRegistryProxy(Uri uri) {
  RegistryKey? key;
  try {
    key = Registry.openPath(
      RegistryHive.currentUser,
      path: r'Software\Microsoft\Windows\CurrentVersion\Internet Settings',
      desiredAccessRights: AccessRights.readOnly,
    );
    final enabled = key.getIntValue('ProxyEnable') ?? 0;
    if (enabled != 1) {
      return 'DIRECT';
    }
    final rawServer = key.getStringValue('ProxyServer')?.trim();
    if (rawServer == null || rawServer.isEmpty) {
      return 'DIRECT';
    }
    final rawOverride = key.getStringValue('ProxyOverride') ?? '';
    if (_matchesWindowsProxyOverride(uri.host, rawOverride)) {
      return 'DIRECT';
    }
    return parseWindowsProxyServer(rawServer, scheme: uri.scheme);
  } catch (_) {
    return 'DIRECT';
  } finally {
    key?.close();
  }
}

/// Parses Windows `ProxyServer` strings such as `127.0.0.1:7897` or
/// `http=127.0.0.1:7897;https=127.0.0.1:7897` into an `HttpClient.findProxy` string.
String parseWindowsProxyServer(String rawServer, {required String scheme}) {
  final trimmed = rawServer.trim();
  if (trimmed.isEmpty) {
    return 'DIRECT';
  }

  if (!trimmed.contains('=')) {
    final cleaned = trimmed.replaceFirst(RegExp(r'^https?://', caseSensitive: false), '');
    return cleaned.isEmpty ? 'DIRECT' : 'PROXY $cleaned';
  }

  final normalizedScheme = scheme.toLowerCase();
  String? matched;
  String? fallbackHttp;
  for (final part in trimmed.split(';')) {
    final entry = part.trim();
    final eq = entry.indexOf('=');
    if (eq <= 0) continue;
    final key = entry.substring(0, eq).trim().toLowerCase();
    final value = entry.substring(eq + 1).trim().replaceFirst(RegExp(r'^https?://', caseSensitive: false), '');
    if (value.isEmpty) continue;
    if (key == normalizedScheme) {
      matched = value;
      break;
    }
    if (key == 'http') {
      fallbackHttp = value;
    }
  }

  final selected = matched ?? fallbackHttp;
  return selected == null ? 'DIRECT' : 'PROXY $selected';
}

bool _matchesWindowsProxyOverride(String host, String rawOverride) {
  if (rawOverride.trim().isEmpty) {
    return false;
  }
  final lowerHost = host.toLowerCase();
  for (final token in rawOverride.split(';')) {
    final rule = token.trim().toLowerCase();
    if (rule.isEmpty) continue;
    if (rule == '<local>' && !lowerHost.contains('.')) {
      return true;
    }
    final regex = RegExp('^${RegExp.escape(rule).replaceAll(r'\*', '.*')}\$');
    if (regex.hasMatch(lowerHost)) {
      return true;
    }
  }
  return false;
}

/// Default [UpdateHttpClient] backed by `dart:io` [HttpClient].
///
/// Uses the system proxy when configured, and automatically retries once over a
/// direct connection when a proxied request fails with HTTP 403/429 (e.g.
/// GitHub rate-limiting or IP-restricting a shared proxy node) or proxy errors.
class DartIoUpdateHttpClient implements UpdateHttpClient {
  static const int _maxRedirects = 6;
  static const String _userAgent = 'LocalSend-Updater';

  final HttpClient _client;
  final HttpClient? _directClient;
  final bool _allowDirectFallback;

  DartIoUpdateHttpClient({HttpClient? client})
    : _client = client ?? (HttpClient()..findProxy = resolveSystemProxyForUri),
      _directClient = client == null ? (HttpClient()..findProxy = (_) => 'DIRECT') : null,
      _allowDirectFallback = client == null;

  @override
  Future<UpdateJsonResponse> getJson(
    Uri uri, {
    Duration timeout = const Duration(seconds: 15),
  }) async {
    try {
      return await _getJsonWithClient(_client, uri, timeout: timeout);
    } catch (e) {
      if (_shouldRetryDirect(uri, e)) {
        try {
          return await _getJsonWithClient(_directClient!, uri, timeout: timeout);
        } catch (_) {
          // Preserve the original error if direct fallback also fails.
        }
      }
      rethrow;
    }
  }

  Future<UpdateJsonResponse> _getJsonWithClient(
    HttpClient client,
    Uri uri, {
    required Duration timeout,
  }) async {
    final originalOrigin = _originKey(uri);
    var currentUri = uri;
    var sameOriginBaseUri = uri;

    for (int hop = 0; hop <= _maxRedirects; hop++) {
      client.connectionTimeout = timeout;
      final request = await client.getUrl(currentUri).timeout(timeout);
      request.followRedirects = false;
      request.headers.set(HttpHeaders.userAgentHeader, _userAgent);
      request.headers.set(
        HttpHeaders.acceptHeader,
        currentUri.host.toLowerCase() == 'api.github.com' ? 'application/vnd.github+json, application/json' : 'application/json, */*',
      );

      final HttpClientResponse response;
      try {
        response = await request.close().timeout(timeout);
      } on TimeoutException {
        request.abort();
        throw const UpdateException('Update check request timed out.');
      }

      if (_isRedirect(response.statusCode)) {
        final location = response.headers.value(HttpHeaders.locationHeader);
        await response.drain<void>();
        if (location == null || location.trim().isEmpty) {
          throw UpdateException('Redirect response missing Location header (HTTP ${response.statusCode}).', statusCode: response.statusCode);
        }
        final nextUri = currentUri.resolve(location.trim());
        if (_originKey(nextUri) == originalOrigin) {
          sameOriginBaseUri = nextUri;
        }
        currentUri = nextUri;
        continue;
      }

      final body = await utf8.decoder.bind(response).join().timeout(timeout);
      if (response.statusCode != HttpStatus.ok) {
        final detail = _extractHttpErrorDetail(body, statusCode: response.statusCode);
        throw UpdateException(
          detail != null ? 'HTTP ${response.statusCode} (${currentUri.host}): $detail' : 'HTTP ${response.statusCode} from ${currentUri.host}',
          statusCode: response.statusCode,
        );
      }

      try {
        final decoded = jsonDecode(body);
        return UpdateJsonResponse(
          statusCode: response.statusCode,
          decodedBody: decoded,
          sameOriginBaseUri: sameOriginBaseUri,
        );
      } catch (_) {
        throw UpdateException('Invalid JSON response from ${currentUri.host}.');
      }
    }

    throw const UpdateException('Too many HTTP redirects while checking for updates.');
  }

  @override
  Future<UpdateDownloadResult> downloadFile(
    Uri uri, {
    required String destinationPath,
    String? expectedSha256,
    int? expectedSize,
    void Function(int receivedBytes, int? totalBytes)? onProgress,
    UpdateCancelToken? cancelToken,
    Duration connectTimeout = const Duration(seconds: 20),
  }) async {
    try {
      return await _downloadFileWithClient(
        _client,
        uri,
        destinationPath: destinationPath,
        expectedSha256: expectedSha256,
        expectedSize: expectedSize,
        onProgress: onProgress,
        cancelToken: cancelToken,
        connectTimeout: connectTimeout,
      );
    } catch (e) {
      if (cancelToken?.isCancelled != true && _shouldRetryDirect(uri, e)) {
        try {
          return await _downloadFileWithClient(
            _directClient!,
            uri,
            destinationPath: destinationPath,
            expectedSha256: expectedSha256,
            expectedSize: expectedSize,
            onProgress: onProgress,
            cancelToken: cancelToken,
            connectTimeout: connectTimeout,
          );
        } catch (_) {
          // Preserve the original error if direct fallback also fails.
        }
      }
      rethrow;
    }
  }

  Future<UpdateDownloadResult> _downloadFileWithClient(
    HttpClient client,
    Uri uri, {
    required String destinationPath,
    String? expectedSha256,
    int? expectedSize,
    void Function(int receivedBytes, int? totalBytes)? onProgress,
    UpdateCancelToken? cancelToken,
    required Duration connectTimeout,
  }) async {
    if (cancelToken?.isCancelled == true) {
      throw const UpdateException('Download cancelled.');
    }

    var currentUri = uri;
    HttpClientRequest? activeRequest;
    HttpClientResponse? response;

    for (int hop = 0; hop <= _maxRedirects; hop++) {
      if (cancelToken?.isCancelled == true) {
        throw const UpdateException('Download cancelled.');
      }
      client.connectionTimeout = connectTimeout;
      final request = await client.getUrl(currentUri).timeout(connectTimeout);
      activeRequest = request;
      request.followRedirects = false;
      request.headers.set(HttpHeaders.userAgentHeader, _userAgent);
      request.headers.set(HttpHeaders.acceptHeader, '*/*');
      cancelToken?.addListener(request.abort);

      final HttpClientResponse res;
      try {
        res = await request.close().timeout(connectTimeout);
      } on TimeoutException {
        request.abort();
        throw const UpdateException('Download connection timed out.');
      }

      if (_isRedirect(res.statusCode)) {
        final location = res.headers.value(HttpHeaders.locationHeader);
        await res.drain<void>();
        if (location == null || location.trim().isEmpty) {
          throw UpdateException('Download redirect missing Location header (HTTP ${res.statusCode}).', statusCode: res.statusCode);
        }
        currentUri = currentUri.resolve(location.trim());
        continue;
      }

      if (res.statusCode != HttpStatus.ok) {
        await res.drain<void>();
        throw UpdateException('Download failed (HTTP ${res.statusCode}).', statusCode: res.statusCode);
      }

      response = res;
      break;
    }

    if (response == null) {
      throw const UpdateException('Too many HTTP redirects while downloading update.');
    }

    final targetFile = File(destinationPath);
    await targetFile.parent.create(recursive: true);
    final partFile = File('$destinationPath.part');
    if (await partFile.exists()) {
      await partFile.delete();
    }

    final totalBytes = response.contentLength > 0 ? response.contentLength : expectedSize;
    final digestSink = _SingleDigestSink();
    final hashInput = sha256.startChunkedConversion(digestSink);
    final sink = partFile.openWrite();
    int received = 0;

    final completer = Completer<void>();
    late final StreamSubscription<List<int>> sub;

    void abortDownload(Object error) {
      if (!completer.isCompleted) {
        completer.completeError(error);
      }
      activeRequest?.abort();
      unawaited(sub.cancel());
    }

    cancelToken?.addListener(() {
      abortDownload(const UpdateException('Download cancelled.'));
    });

    sub = response.listen(
      (chunk) {
        if (cancelToken?.isCancelled == true) {
          abortDownload(const UpdateException('Download cancelled.'));
          return;
        }
        sink.add(chunk);
        hashInput.add(chunk);
        received += chunk.length;
        onProgress?.call(received, totalBytes);
      },
      onDone: () {
        if (!completer.isCompleted) {
          completer.complete();
        }
      },
      onError: (Object error, StackTrace stackTrace) {
        if (!completer.isCompleted) {
          completer.completeError(error, stackTrace);
        }
      },
      cancelOnError: true,
    );

    try {
      await completer.future;
      await sink.flush();
      await sink.close();
      hashInput.close();

      if (received <= 0) {
        throw const UpdateException('Downloaded installer file is empty.');
      }

      final actualSha256 = digestSink.digest.toString().toLowerCase();
      if (expectedSha256 != null && expectedSha256.trim().isNotEmpty) {
        final expected = expectedSha256.trim().toLowerCase();
        if (actualSha256 != expected) {
          throw const UpdateException('Downloaded installer checksum verification failed.');
        }
      }

      if (await targetFile.exists()) {
        await targetFile.delete();
      }
      await partFile.rename(destinationPath);

      return UpdateDownloadResult(
        filePath: destinationPath,
        bytesWritten: received,
        sha256Hex: actualSha256,
      );
    } catch (e) {
      try {
        await sink.close();
      } catch (_) {}
      try {
        if (await partFile.exists()) {
          await partFile.delete();
        }
      } catch (_) {}
      if (e is UpdateException) {
        rethrow;
      }
      throw UpdateException('Download failed: $e');
    }
  }

  @override
  void close() {
    _client.close(force: true);
    _directClient?.close(force: true);
  }

  bool _shouldRetryDirect(Uri uri, Object error) {
    if (!_allowDirectFallback || _directClient == null) {
      return false;
    }
    if (resolveSystemProxyForUri(uri) == 'DIRECT') {
      return false;
    }
    if (error is UpdateException) {
      final code = error.statusCode;
      return code == HttpStatus.forbidden || code == HttpStatus.tooManyRequests || code == HttpStatus.proxyAuthenticationRequired;
    }
    return error is SocketException || error is HandshakeException || error is HttpException || error is TimeoutException;
  }

  static String? _extractHttpErrorDetail(String body, {required int statusCode}) {
    final trimmed = body.trim();
    if (trimmed.isEmpty) {
      return null;
    }
    try {
      final decoded = jsonDecode(trimmed);
      if (decoded is Map<String, dynamic>) {
        final msg = decoded['message'];
        if (msg is String && msg.trim().isNotEmpty) {
          final lower = msg.toLowerCase();
          if (lower.contains('rate limit')) {
            return 'API rate limit exceeded';
          }
          return msg.trim().length > 120 ? '${msg.trim().substring(0, 120)}...' : msg.trim();
        }
      }
    } catch (_) {
      // Non-JSON error body (e.g. GitHub HTML 403 restriction page).
    }

    if (statusCode == HttpStatus.forbidden && trimmed.toLowerCase().contains('access to this site has been restricted')) {
      return 'access restricted on current network/proxy';
    }
    return null;
  }

  static bool _isRedirect(int statusCode) {
    return statusCode == HttpStatus.movedPermanently ||
        statusCode == HttpStatus.found ||
        statusCode == HttpStatus.seeOther ||
        statusCode == HttpStatus.temporaryRedirect ||
        statusCode == HttpStatus.permanentRedirect;
  }

  static String _originKey(Uri uri) => '${uri.scheme.toLowerCase()}://${uri.host.toLowerCase()}:${uri.port}';
}

class _SingleDigestSink implements Sink<Digest> {
  Digest? _digest;

  Digest get digest => _digest!;

  @override
  void add(Digest data) {
    _digest = data;
  }

  @override
  void close() {}
}
