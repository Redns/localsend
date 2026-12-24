import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:localsend_app/update/update_models.dart';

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

/// Default [UpdateHttpClient] backed by `dart:io` [HttpClient].
class DartIoUpdateHttpClient implements UpdateHttpClient {
  static const int _maxRedirects = 6;
  static const String _userAgent = 'LocalSend-Updater';

  final HttpClient _client;

  DartIoUpdateHttpClient({HttpClient? client}) : _client = client ?? HttpClient();

  @override
  Future<UpdateJsonResponse> getJson(
    Uri uri, {
    Duration timeout = const Duration(seconds: 15),
  }) async {
    final originalOrigin = _originKey(uri);
    var currentUri = uri;
    var sameOriginBaseUri = uri;

    for (int hop = 0; hop <= _maxRedirects; hop++) {
      _client.connectionTimeout = timeout;
      final request = await _client.getUrl(currentUri).timeout(timeout);
      request.followRedirects = false;
      request.headers.set(HttpHeaders.userAgentHeader, _userAgent);
      request.headers.set(HttpHeaders.acceptHeader, 'application/vnd.github+json, application/json');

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
        throw UpdateException(
          'HTTP ${response.statusCode} from ${currentUri.host}',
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
      _client.connectionTimeout = connectTimeout;
      final request = await _client.getUrl(currentUri).timeout(connectTimeout);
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
