import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:localsend_app/update/update_http_client.dart';
import 'package:localsend_app/update/update_models.dart';
import 'package:localsend_app/update/update_service.dart';
import 'package:localsend_app/update/update_settings_provider.dart';
import 'package:localsend_app/update/update_source_resolver.dart';
import 'package:path/path.dart' as p;
import 'package:refena_flutter/refena_flutter.dart';
import 'package:test/test.dart';

class _InMemoryUpdateSettingsStorage implements UpdateSettingsStorage {
  UpdateSettingsState _state;

  _InMemoryUpdateSettingsStorage(this._state);

  @override
  Future<UpdateSettingsState> load() async => _state.copyWith(loaded: true);

  @override
  Future<void> setAutoCheck(bool enabled) async => _state = _state.copyWith(autoCheck: enabled);

  @override
  Future<void> setAutoDownload(bool enabled) async => _state = _state.copyWith(autoDownload: enabled);

  @override
  Future<void> setCustomManifestUrl(String manifestUrl) async => _state = _state.copyWith(customManifestUrl: manifestUrl);

  @override
  Future<void> setGithubMirrorUrl(String mirrorUrl) async => _state = _state.copyWith(githubMirrorUrl: mirrorUrl);

  @override
  Future<void> setGithubRepo(String repo) async => _state = _state.copyWith(githubRepo: repo);

  @override
  Future<void> setSourceType(UpdateSourceType sourceType) async => _state = _state.copyWith(sourceType: sourceType);
}

class _FakeUpdateHttpClient implements UpdateHttpClient {
  final Future<UpdateJsonResponse> Function(Uri uri) onGetJson;
  final Future<UpdateDownloadResult> Function(
    Uri uri,
    String destinationPath,
    String? expectedSha256,
    int? expectedSize,
    void Function(int receivedBytes, int? totalBytes)? onProgress,
  )?
  onDownload;

  final List<Uri> requestedJsonUris = [];
  final List<Uri> downloadedUris = [];

  _FakeUpdateHttpClient({
    required this.onGetJson,
    this.onDownload,
  });

  @override
  Future<UpdateJsonResponse> getJson(Uri uri, {Duration timeout = const Duration(seconds: 15)}) {
    requestedJsonUris.add(uri);
    return onGetJson(uri);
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
    downloadedUris.add(uri);
    if (onDownload != null) {
      return onDownload!(uri, destinationPath, expectedSha256, expectedSize, onProgress);
    }
    final file = File(destinationPath);
    await file.parent.create(recursive: true);
    const bytes = [1, 2, 3, 4];
    await file.writeAsBytes(bytes);
    onProgress?.call(bytes.length, bytes.length);
    return UpdateDownloadResult(
      filePath: destinationPath,
      bytesWritten: bytes.length,
      sha256Hex: sha256.convert(bytes).toString(),
    );
  }

  @override
  void close() {}
}

void main() {
  late Directory tempDir;

  setUp(() async {
    tempDir = await Directory.systemTemp.createTemp('localsend_update_test_');
  });

  tearDown(() async {
    if (await tempDir.exists()) {
      await tempDir.delete(recursive: true);
    }
  });

  RefenaContainer createContainer({
    required UpdateSettingsState settings,
    required UpdateHttpClient httpClient,
    String currentVersion = '1.19.2-tailscale.2',
    UpdatePlatformTarget target = const UpdatePlatformTarget(platform: TargetPlatform.windows, arch: 'x64'),
  }) {
    return RefenaContainer(
      overrides: [
        updateSettingsProvider.overrideWithNotifier((_) => UpdateSettingsService(_InMemoryUpdateSettingsStorage(settings))),
        updateProvider.overrideWithNotifier(
          (_) => UpdateService(
            httpClient: httpClient,
            currentVersionResolver: () async => currentVersion,
            platformTargetResolver: () async => target,
            downloadRootResolver: () async => tempDir,
          ),
        ),
      ],
    );
  }

  group('UpdateService', () {
    test('reports upToDate when remote tailscale version equals current version', () async {
      final httpClient = _FakeUpdateHttpClient(
        onGetJson: (uri) async => UpdateJsonResponse(
          statusCode: 200,
          sameOriginBaseUri: uri,
          decodedBody: {
            'tag_name': 'v1.19.2-tailscale.2',
            'assets': [],
          },
        ),
      );
      final container = createContainer(
        settings: const UpdateSettingsState(sourceType: UpdateSourceType.github),
        httpClient: httpClient,
        currentVersion: '1.19.2-tailscale.2',
      );
      addTearDown(() {
        container.dispose(updateProvider);
        container.dispose(updateSettingsProvider);
      });

      final result = await container.notifier(updateProvider).checkForUpdates(manual: true);
      expect(result.status, UpdateStatus.upToDate);
      expect(result.currentVersion, '1.19.2-tailscale.2');
      expect(result.latestRelease?.version, '1.19.2-tailscale.2');
    });

    test('falls back to GitHub API when mirror latest.json is missing and rewrites asset URL', () async {
      final httpClient = _FakeUpdateHttpClient(
        onGetJson: (uri) async {
          if (uri.toString().contains('latest.json')) {
            throw const UpdateException('HTTP 404', statusCode: 404);
          }
          if (uri.host == 'ghfast.top') {
            throw const UpdateException('HTTP 403', statusCode: 403);
          }
          return UpdateJsonResponse(
            statusCode: 200,
            sameOriginBaseUri: uri,
            decodedBody: {
              'tag_name': 'v1.19.2-tailscale.3',
              'body': 'Mirror release',
              'assets': [
                {
                  'name': 'LocalSend-1.19.2-windows-x86-64.exe',
                  'browser_download_url':
                      'https://github.com/Redns/localsend/releases/download/v1.19.2-tailscale.3/LocalSend-1.19.2-windows-x86-64.exe',
                  'size': 4,
                },
              ],
            },
          );
        },
      );
      final container = createContainer(
        settings: const UpdateSettingsState(
          sourceType: UpdateSourceType.githubMirror,
          githubRepo: 'Redns/localsend',
          githubMirrorUrl: 'https://ghfast.top/',
        ),
        httpClient: httpClient,
      );
      addTearDown(() {
        container.dispose(updateProvider);
        container.dispose(updateSettingsProvider);
      });

      final result = await container.notifier(updateProvider).checkForUpdates(manual: true);
      expect(result.status, UpdateStatus.available);
      expect(result.latestRelease?.version, '1.19.2-tailscale.3');
      expect(
        result.matchedAsset?.downloadUrl.toString(),
        'https://ghfast.top/https://github.com/Redns/localsend/releases/download/v1.19.2-tailscale.3/LocalSend-1.19.2-windows-x86-64.exe',
      );
      expect(httpClient.requestedJsonUris, hasLength(3));
    });

    test('startup auto-check with autoDownload downloads installer automatically', () async {
      final payloadBytes = utf8.encode('fake-installer-binary');
      final digest = sha256.convert(payloadBytes).toString();

      final httpClient = _FakeUpdateHttpClient(
        onGetJson: (uri) async => UpdateJsonResponse(
          statusCode: 200,
          sameOriginBaseUri: uri,
          decodedBody: {
            'version': '1.19.2-tailscale.3',
            'tag_name': 'v1.19.2-tailscale.3',
            'assets': [
              {
                'name': 'LocalSend-1.19.2-windows-x86-64.exe',
                'url': 'LocalSend-1.19.2-windows-x86-64.exe',
                'size': payloadBytes.length,
                'sha256': digest,
              },
            ],
          },
        ),
        onDownload: (uri, destinationPath, expectedSha256, expectedSize, onProgress) async {
          final file = File(destinationPath);
          await file.parent.create(recursive: true);
          await file.writeAsBytes(payloadBytes);
          onProgress?.call(payloadBytes.length, payloadBytes.length);
          return UpdateDownloadResult(
            filePath: destinationPath,
            bytesWritten: payloadBytes.length,
            sha256Hex: digest,
          );
        },
      );

      final container = createContainer(
        settings: const UpdateSettingsState(
          sourceType: UpdateSourceType.custom,
          customManifestUrl: 'https://r2.example.com/localsend/latest.json',
          autoCheck: true,
          autoDownload: true,
        ),
        httpClient: httpClient,
      );
      addTearDown(() {
        container.dispose(updateProvider);
        container.dispose(updateSettingsProvider);
      });

      UpdateRuntimeState? notifiedState;
      await container
          .notifier(updateProvider)
          .runStartupAutoCheck(
            onUpdateFound: (s) => notifiedState = s,
          );
      expect(notifiedState, isNotNull);
      expect(notifiedState?.latestRelease?.version, '1.19.2-tailscale.3');
      final state = container.read(updateProvider);
      expect(state.status, UpdateStatus.downloaded);
      expect(state.downloadedFilePath, isNotNull);
      expect(File(state.downloadedFilePath!).existsSync(), isTrue);
      expect(httpClient.downloadedUris, [Uri.parse('https://r2.example.com/localsend/LocalSend-1.19.2-windows-x86-64.exe')]);

      // Subsequent check detects already-verified file on disk and skips re-download.
      final second = await container.notifier(updateProvider).checkForUpdates(manual: true);
      expect(second.status, UpdateStatus.downloaded);
      expect(httpClient.downloadedUris, hasLength(1));
    });

    test('startup auto-check does nothing when disabled', () async {
      final httpClient = _FakeUpdateHttpClient(
        onGetJson: (_) async => throw StateError('Should not be called'),
      );
      final container = createContainer(
        settings: const UpdateSettingsState(autoCheck: false, autoDownload: true),
        httpClient: httpClient,
      );
      addTearDown(() {
        container.dispose(updateProvider);
        container.dispose(updateSettingsProvider);
      });

      await container.notifier(updateProvider).runStartupAutoCheck();
      expect(httpClient.requestedJsonUris, isEmpty);
      expect(container.read(updateProvider).status, UpdateStatus.idle);
    });
  });

  group('DartIoUpdateHttpClient', () {
    test('downloads file, verifies sha256, and rejects mismatched checksum', () async {
      final content = utf8.encode('localsend-installer-payload-1234567890');
      final validSha = sha256.convert(content).toString();

      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));

      server.listen((req) async {
        if (req.uri.path == '/latest.json') {
          req.response.statusCode = HttpStatus.ok;
          req.response.headers.contentType = ContentType.json;
          req.response.write(jsonEncode({'version': '1.19.2-tailscale.3'}));
          await req.response.close();
          return;
        }
        if (req.uri.path == '/redirect-installer') {
          req.response.statusCode = HttpStatus.found;
          req.response.headers.set(HttpHeaders.locationHeader, '/installer.bin');
          await req.response.close();
          return;
        }
        if (req.uri.path == '/installer.bin') {
          req.response.statusCode = HttpStatus.ok;
          req.response.contentLength = content.length;
          req.response.add(content);
          await req.response.close();
          return;
        }
        req.response.statusCode = HttpStatus.notFound;
        await req.response.close();
      });

      final client = DartIoUpdateHttpClient();
      addTearDown(client.close);

      final base = Uri.parse('http://127.0.0.1:${server.port}');
      final jsonRes = await client.getJson(base.resolve('/latest.json'));
      expect(jsonRes.statusCode, 200);
      expect((jsonRes.decodedBody as Map<String, dynamic>)['version'], '1.19.2-tailscale.3');

      final destOk = p.join(tempDir.path, 'ok.bin');
      final downloadRes = await client.downloadFile(
        base.resolve('/redirect-installer'),
        destinationPath: destOk,
        expectedSha256: validSha,
      );
      expect(downloadRes.bytesWritten, content.length);
      expect(downloadRes.sha256Hex, validSha);
      expect(File(destOk).readAsBytesSync(), content);

      final destBad = p.join(tempDir.path, 'bad.bin');
      await expectLater(
        () => client.downloadFile(
          base.resolve('/installer.bin'),
          destinationPath: destBad,
          expectedSha256: '0' * 64,
        ),
        throwsA(isA<UpdateException>()),
      );
      expect(File(destBad).existsSync(), isFalse);
      expect(File('$destBad.part').existsSync(), isFalse);
    });

    test('parses Windows proxy server registry values accurately', () {
      expect(parseWindowsProxyServer('127.0.0.1:7897', scheme: 'https'), 'PROXY 127.0.0.1:7897');
      expect(
        parseWindowsProxyServer('http=127.0.0.1:8080;https=127.0.0.1:8443', scheme: 'https'),
        'PROXY 127.0.0.1:8443',
      );
      expect(
        parseWindowsProxyServer('http=127.0.0.1:8080', scheme: 'https'),
        'PROXY 127.0.0.1:8080',
      );
      expect(parseWindowsProxyServer('', scheme: 'https'), 'DIRECT');
    });
  });
}
