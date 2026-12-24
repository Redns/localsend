import 'dart:async';
import 'dart:io';

import 'package:localsend_app/provider/device_info_provider.dart';
import 'package:localsend_app/provider/local_ip_provider.dart';
import 'package:localsend_app/provider/logging/discovery_logs_provider.dart';
import 'package:localsend_app/provider/network/nearby_devices_provider.dart';
import 'package:localsend_app/provider/network/server/server_provider.dart';
import 'package:localsend_app/provider/security_provider.dart';
import 'package:localsend_app/provider/settings_provider.dart';
import 'package:localsend_app/tailscale/tailscale_api_client.dart';
import 'package:localsend_app/tailscale/tailscale_auth_client.dart';
import 'package:localsend_app/tailscale/tailscale_cli_client.dart';
import 'package:localsend_app/tailscale/tailscale_settings_provider.dart';
import 'package:localsend_app/util/native/platform_check.dart';
import 'package:localsend_isolates/model/device.dart';
import 'package:localsend_isolates/rust/api/http.dart';
import 'package:localsend_isolates/rust/api/model.dart' as rust_model;
import 'package:localsend_isolates/util/rust.dart';
import 'package:logging/logging.dart';
import 'package:refena_flutter/refena_flutter.dart';

final _logger = Logger('TailscaleDiscovery');

/// Origin of a discovered [Device] for LAN-first deduplication.
enum DeviceDiscoverySource {
  lan,
  tailscale,
}

/// Mechanism used to obtain the Tailscale online peer list.
enum TailscaleDiscoveryMethod {
  /// Local `tailscale status --json` CLI (desktop default, zero-config).
  cli,

  /// Tailscale REST API v2 with OAuth Client Credentials (mobile default, desktop fallback).
  webApi,
}

/// Merges [incoming] into [currentDevices] keyed by `fingerprint`, strictly
/// enforcing **LAN > Tailscale** priority:
///
/// 1. If a fingerprint is already present with a non-Tailscale (LAN) IP, any
///    Tailscale-sourced or Tailscale-IP observation for that fingerprint is
///    ignored and the existing map instance is returned unchanged.
/// 2. If a fingerprint is currently present with a Tailscale IP and a LAN
///    observation arrives, the entry is immediately upgraded to the LAN device.
/// 3. If the fingerprint is not yet known (or only known via Tailscale and a
///    refreshed Tailscale observation arrives), it is inserted/updated.
Map<String, Device> mergeDiscoveredDevice({
  required Map<String, Device> currentDevices,
  required Device incoming,
  required DeviceDiscoverySource source,
}) {
  final existing = currentDevices[incoming.fingerprint];
  final existingIsLan = existing != null && !isTailscaleIpv4(existing.ip);

  if (source == DeviceDiscoverySource.tailscale && existingIsLan) {
    return currentDevices;
  }

  if (existingIsLan && isTailscaleIpv4(incoming.ip)) {
    return currentDevices;
  }

  return {
    ...currentDevices,
    incoming.fingerprint: incoming,
  };
}

/// Callback that probes a single peer IP using LocalSend's native HTTP/HTTPS
/// registration endpoint and returns the discovered [Device], or `null` if
/// unreachable / not running LocalSend.
typedef TailscaleDeviceProber =
    Future<Device?> Function({
      required String ip,
      required int port,
      required bool https,
      required Duration timeout,
    });

/// Result of pressing "Test Connection" in the Tailscale settings UI.
class TailscaleConnectionTestResult {
  final bool success;
  final int onlineDeviceCount;
  final TailscaleDiscoveryMethod? method;
  final String? errorMessage;

  const TailscaleConnectionTestResult.success({
    required this.onlineDeviceCount,
    required this.method,
  }) : success = true,
       errorMessage = null;

  const TailscaleConnectionTestResult.failure(
    String message,
  ) : success = false,
      onlineDeviceCount = 0,
      method = null,
      errorMessage = message;
}

/// Refena provider exposing the shared [TailscaleDiscoveryService] instance
/// (with in-memory OAuth token caching across scans).
final tailscaleDiscoveryServiceProvider = Provider<TailscaleDiscoveryService>((ref) {
  final transport = DartIoTailscaleHttpTransport();
  final authClient = TailscaleAuthClient(transport: transport);
  final apiClient = TailscaleApiClient(
    authClient: authClient,
    transport: transport,
  );
  return TailscaleDiscoveryService(
    authClient: authClient,
    apiClient: apiClient,
    cliClient: TailscaleCliClient(),
  );
});

/// Global Refena action that runs a non-blocking Tailscale online-device scan
/// when Tailscale discovery is enabled.
///
/// Desktop platforms query the local `tailscale` CLI without requiring OAuth
/// credentials (falling back to OAuth Web API if configured and CLI is unavailable);
/// mobile platforms query the Tailscale Web API using OAuth Client Credentials.
///
/// Failures are caught and silently degraded so local LAN discovery is never
/// interrupted or delayed.
class StartTailscaleScan extends AsyncGlobalAction {
  /// When `false` (background startup / tab switch), skips starting a new scan
  /// if one is already running or completed very recently.
  /// When `true` (explicit refresh or settings change), starts a fresh scan.
  final bool force;

  StartTailscaleScan({
    this.force = true,
  });

  @override
  Future<void> reduce() async {
    final service = ref.read(tailscaleDiscoveryServiceProvider);
    if (!force && service.shouldSkipBackgroundScan()) {
      return;
    }

    final generation = service.beginScanGeneration();

    try {
      final tsSettings = await ref.notifier(tailscaleSettingsProvider).ensureLoaded();
      if (!tsSettings.enabled || !service.canDiscover(tsSettings.credentials) || !service.isCurrentScanGeneration(generation)) {
        return;
      }

      final settings = ref.read(settingsProvider);
      final securityContext = ref.read(securityProvider);
      final serverState = ref.read(serverProvider);
      final fullInfo = ref.read(deviceFullInfoProvider);
      final knownLocalIps = ref.read(localIpProvider).localIps.toSet();

      final targetPort = settings.port;
      final useHttps = settings.https;
      final registerPayload = fullInfo
          .copyWith(
            alias: fullInfo.alias == '-' ? settings.alias : fullInfo.alias,
            port: fullInfo.port > 0 ? fullInfo.port : targetPort,
            https: serverState?.https ?? useHttps,
          )
          .toRegisterDto();

      final probeClient = createClient(
        privateKey: securityContext.privateKey,
        cert: securityContext.certificate,
        version: LsHttpClientVersion.v2,
        expectedFingerprint: null,
        timeoutMs: service.probeTimeout.inMilliseconds,
      );

      final protocol = useHttps ? rust_model.ProtocolType.https : rust_model.ProtocolType.http;

      await service.discoverDevices(
        credentials: tsSettings.credentials,
        port: targetPort,
        https: useHttps,
        ownFingerprint: securityContext.certificateHash,
        extraLocalIps: knownLocalIps,
        shouldContinue: () => service.isCurrentScanGeneration(generation),
        probeDevice: ({required ip, required port, required https, required timeout}) async {
          if (!service.isCurrentScanGeneration(generation)) {
            return null;
          }
          final response = await probeClient.register(
            protocol: protocol,
            ip: ip,
            port: port,
            payload: registerPayload,
          );
          final device = response.toDevice(ip, port, https);
          return device.copyWith(
            channels: [
              HttpChannel(
                host: ip,
                port: port,
                https: https,
                outbound: ChannelOutbound.reachable,
              ),
            ],
          );
        },
        onDeviceFound: (device) async {
          if (!service.isCurrentScanGeneration(generation)) {
            return;
          }
          await ref
              .redux(nearbyDevicesProvider)
              .dispatchAsync(
                RegisterDeviceAction(
                  device,
                  source: DeviceDiscoverySource.tailscale,
                ),
              );
          ref.notifier(discoveryLoggerProvider).addLog('[DISCOVER/TAILSCALE] ${device.alias} (${device.ip}, model: ${device.deviceModel})');
        },
      );
      service.markScanCompleted(generation);
    } catch (e) {
      final secret = ref.read(tailscaleSettingsProvider).clientSecret;
      final sanitized = sanitizeTailscaleSecret(e.toString(), secret: secret);
      _logger.warning('Tailscale discovery failed (silently degraded): $sanitized');
    } finally {
      service.endScanGeneration(generation);
    }
  }
}

/// Coordinates platform-aware Tailscale peer listing (desktop CLI-first with
/// Web API fallback; mobile OAuth Web API), bounded concurrent LocalSend
/// HTTP/HTTPS probing, and connection testing.
class TailscaleDiscoveryService {
  static const int defaultMaxConcurrency = 8;
  static const Duration defaultProbeTimeout = Duration(milliseconds: 2000);
  static const Duration defaultRetryDelay = Duration(milliseconds: 300);
  static const Duration defaultBackgroundCooldown = Duration(seconds: 10);

  final TailscaleAuthClient _authClient;
  final TailscaleApiClient _apiClient;
  final TailscaleCliClient? _cliClient;
  final bool Function() _isDesktopPlatform;
  final int _maxConcurrency;
  final Duration probeTimeout;
  final Duration _retryDelay;
  final Duration _backgroundCooldown;
  final DateTime Function() _clock;
  final Future<Set<String>> Function() _localIpResolver;

  int _scanGeneration = 0;
  bool _scanning = false;
  DateTime? _lastSuccessfulScanAt;

  TailscaleDiscoveryService({
    required TailscaleAuthClient authClient,
    required TailscaleApiClient apiClient,
    TailscaleCliClient? cliClient,
    bool Function()? isDesktopPlatform,
    int maxConcurrency = defaultMaxConcurrency,
    this.probeTimeout = defaultProbeTimeout,
    Duration retryDelay = defaultRetryDelay,
    Duration backgroundCooldown = defaultBackgroundCooldown,
    DateTime Function()? clock,
    Future<Set<String>> Function()? localIpResolver,
  }) : _authClient = authClient,
       _apiClient = apiClient,
       _cliClient = cliClient,
       _isDesktopPlatform = isDesktopPlatform ?? checkPlatformIsDesktop,
       _maxConcurrency = maxConcurrency < 1 ? 1 : maxConcurrency,
       _retryDelay = retryDelay,
       _backgroundCooldown = backgroundCooldown,
       _clock = clock ?? DateTime.now,
       _localIpResolver = localIpResolver ?? _resolveInterfaceIps;

  bool get _canUseCli => _isDesktopPlatform() && _cliClient != null;

  bool get isScanning => _scanning;

  /// Whether a non-forced background scan should be skipped because a scan is
  /// already in progress or completed recently.
  bool shouldSkipBackgroundScan() {
    if (_scanning) {
      return true;
    }
    final last = _lastSuccessfulScanAt;
    if (last == null) {
      return false;
    }
    return _clock().difference(last) < _backgroundCooldown;
  }

  /// Whether Tailscale discovery can run with the given [credentials] on the
  /// current platform.
  ///
  /// On desktop platforms the local CLI requires no OAuth credentials; on
  /// mobile platforms OAuth Client Credentials must be configured.
  bool canDiscover(TailscaleCredentials credentials) {
    return _canUseCli || credentials.isComplete;
  }

  int beginScanGeneration() {
    _scanning = true;
    return ++_scanGeneration;
  }

  void markScanCompleted(int generation) {
    if (generation == _scanGeneration) {
      _lastSuccessfulScanAt = _clock();
    }
  }

  void endScanGeneration(int generation) {
    if (generation == _scanGeneration) {
      _scanning = false;
    }
  }

  bool isCurrentScanGeneration(int generation) => generation == _scanGeneration;

  /// Clears any cached OAuth bearer token (e.g. after credentials are edited).
  void invalidateTokenCache() {
    _authClient.invalidateCache();
  }

  /// Validates the active Tailscale peer source (local CLI first on desktop,
  /// OAuth Web API on mobile or as desktop fallback) and reports the number
  /// of online peers detected.
  Future<TailscaleConnectionTestResult> testConnection(
    TailscaleCredentials credentials, {
    Set<String> extraLocalIps = const {},
  }) async {
    if (!canDiscover(credentials)) {
      return const TailscaleConnectionTestResult.failure('Client ID / Client Secret required');
    }

    try {
      final localIps = await _collectLocalIps(extraLocalIps);
      final (:candidates, :method) = await _fetchOnlinePeersWithStrategy(
        credentials: credentials,
        localIps: localIps,
        forceRefreshToken: true,
      );
      return TailscaleConnectionTestResult.success(
        onlineDeviceCount: candidates.length,
        method: method,
      );
    } on TailscaleCliException catch (e) {
      return TailscaleConnectionTestResult.failure(e.message);
    } on TailscaleAuthException catch (e) {
      return TailscaleConnectionTestResult.failure(e.message);
    } on TailscaleApiException catch (e) {
      return TailscaleConnectionTestResult.failure(e.message);
    } catch (e) {
      final sanitized = sanitizeTailscaleSecret(e.toString(), secret: credentials.clientSecret);
      return TailscaleConnectionTestResult.failure(sanitized);
    }
  }

  /// Fetches online Tailscale peers via the platform strategy and probes each
  /// concurrently (bounded by [_maxConcurrency]) using [probeDevice], excluding
  /// local IPs and [ownFingerprint].
  Future<List<Device>> discoverDevices({
    required TailscaleCredentials credentials,
    required int port,
    required bool https,
    required String ownFingerprint,
    required TailscaleDeviceProber probeDevice,
    Set<String> extraLocalIps = const {},
    FutureOr<void> Function(Device device)? onDeviceFound,
    bool Function()? shouldContinue,
    DateTime? now,
  }) async {
    final localIps = await _collectLocalIps(extraLocalIps);
    final (:candidates, method: _) = await _fetchOnlinePeersWithStrategy(
      credentials: credentials,
      localIps: localIps,
      now: now,
    );

    if (candidates.isEmpty) {
      return const [];
    }

    final found = <Device>[];
    final seenFingerprints = <String>{};

    Future<List<TailscalePeerCandidate>> probePass(List<TailscalePeerCandidate> batch) async {
      final failed = <TailscalePeerCandidate>[];
      var nextIndex = 0;
      final workerCount = batch.length < _maxConcurrency ? batch.length : _maxConcurrency;

      Future<void> runWorker() async {
        while (true) {
          final current = nextIndex;
          if (current >= batch.length) {
            return;
          }
          nextIndex = current + 1;

          final candidate = batch[current];
          final Device? device;
          try {
            device = await probeDevice(
              ip: candidate.ip,
              port: port,
              https: https,
              timeout: probeTimeout,
            ).timeout(probeTimeout + const Duration(milliseconds: 250));
          } catch (_) {
            failed.add(candidate);
            continue;
          }

          if (device == null) {
            failed.add(candidate);
            continue;
          }

          if (device.fingerprint.isEmpty || device.fingerprint == ownFingerprint) {
            continue;
          }

          if (!seenFingerprints.add(device.fingerprint)) {
            continue;
          }

          found.add(device);
          await onDeviceFound?.call(device);
        }
      }

      await Future.wait(List<Future<void>>.generate(workerCount, (_) => runWorker()));
      return failed;
    }

    // Pass 1: warm peers respond immediately and stream into Nearby Devices.
    final retryCandidates = await probePass(candidates);

    // Pass 2: a single brief retry catches cold WireGuard / DERP tunnels whose
    // first handshake exceeded the initial probe timeout.
    if (retryCandidates.isNotEmpty && (shouldContinue?.call() ?? true)) {
      if (_retryDelay > Duration.zero) {
        await Future<void>.delayed(_retryDelay);
      }
      if (shouldContinue?.call() ?? true) {
        await probePass(retryCandidates);
      }
    }

    return found;
  }

  Future<({List<TailscalePeerCandidate> candidates, TailscaleDiscoveryMethod method})> _fetchOnlinePeersWithStrategy({
    required TailscaleCredentials credentials,
    required Set<String> localIps,
    DateTime? now,
    bool forceRefreshToken = false,
  }) async {
    if (_canUseCli) {
      try {
        final candidates = await _cliClient!.fetchOnlinePeers(
          localIps: localIps,
          now: now,
        );
        return (candidates: candidates, method: TailscaleDiscoveryMethod.cli);
      } on TailscaleCliException catch (cliError) {
        if (!credentials.isComplete) {
          rethrow;
        }
        _logger.info('Local Tailscale CLI unavailable (${cliError.message}); falling back to OAuth Web API.');
      }
    }

    if (forceRefreshToken) {
      _authClient.invalidateCache();
    }
    final candidates = await _apiClient.fetchOnlinePeers(
      credentials,
      localIps: localIps,
      now: now,
    );
    return (candidates: candidates, method: TailscaleDiscoveryMethod.webApi);
  }

  Future<Set<String>> _collectLocalIps(Set<String> extraLocalIps) async {
    final result = <String>{...extraLocalIps};
    try {
      result.addAll(await _localIpResolver());
    } catch (_) {
      // Ignore interface enumeration errors and rely on extraLocalIps.
    }
    return result;
  }

  static Future<Set<String>> _resolveInterfaceIps() async {
    final interfaces = await NetworkInterface.list(
      includeLoopback: false,
      type: InternetAddressType.IPv4,
    );
    return {
      for (final interface in interfaces)
        for (final address in interface.addresses) address.address,
    };
  }
}
