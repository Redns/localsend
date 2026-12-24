import 'dart:async';
import 'dart:convert';
import 'dart:math';

import 'package:localsend_app/provider/network/nearby_devices_provider.dart';
import 'package:localsend_app/provider/persistence_provider.dart';
import 'package:localsend_app/tailscale/tailscale_api_client.dart';
import 'package:localsend_app/tailscale/tailscale_auth_client.dart';
import 'package:localsend_app/tailscale/tailscale_cli_client.dart';
import 'package:localsend_app/tailscale/tailscale_discovery_service.dart';
import 'package:localsend_isolates/isolate.dart';
import 'package:localsend_isolates/model/device.dart';
import 'package:mockito/mockito.dart';
import 'package:refena_flutter/refena_flutter.dart';
import 'package:test/test.dart';

import '../../mocks.mocks.dart';

class _FakeSyncState extends Fake implements SyncState {}

class _MockTailscaleTransport implements TailscaleHttpTransport {
  final List<Map<String, dynamic>> devicesJson;
  final int devicesStatusCode;
  int postCount = 0;
  int getCount = 0;

  _MockTailscaleTransport({
    required this.devicesJson,
    this.devicesStatusCode = 200,
  });

  @override
  Future<TailscaleHttpResponse> postForm(
    Uri uri, {
    required Map<String, String> fields,
    Map<String, String>? headers,
    required Duration timeout,
  }) async {
    postCount++;
    return TailscaleHttpResponse(
      statusCode: 200,
      body: jsonEncode({
        'access_token': 'mock-token',
        'expires_in': 3600,
      }),
    );
  }

  @override
  Future<TailscaleHttpResponse> get(
    Uri uri, {
    Map<String, String>? headers,
    required Duration timeout,
  }) async {
    getCount++;
    return TailscaleHttpResponse(
      statusCode: devicesStatusCode,
      body: jsonEncode({'devices': devicesJson}),
    );
  }

  @override
  void close() {}
}

void main() {
  group('LAN-first deduplication (mergeDiscoveredDevice & NearbyDevicesService)', () {
    RefenaContainer createContainer() {
      return RefenaContainer(
        overrides: [
          persistenceProvider.overrideWithValue(MockPersistenceService()),
          parentIsolateProvider.overrideWithReducer(
            notifier: (_) => IsolateController(initialState: ParentIsolateState.initial(_FakeSyncState())),
            reducer: const {},
          ),
        ],
      );
    }

    test('keeps LAN IP when LAN arrives first and Tailscale arrives later', () async {
      final ref = createContainer();
      final lanDevice = _device(fingerprint: 'fp-1', ip: '192.168.1.20', alias: 'Workstation');
      final tsDevice = _device(fingerprint: 'fp-1', ip: '100.64.0.20', alias: 'Workstation');

      await ref.redux(nearbyDevicesProvider).dispatchAsync(RegisterDeviceAction(lanDevice));
      await ref.redux(nearbyDevicesProvider).dispatchAsync(RegisterDeviceAction(tsDevice, source: DeviceDiscoverySource.tailscale));

      final stored = ref.read(nearbyDevicesProvider).devices['fp-1'];
      expect(stored, isNotNull);
      expect(stored!.ip, '192.168.1.20');
    });

    test('upgrades Tailscale IP to LAN IP when Tailscale arrives first and LAN arrives later', () async {
      final ref = createContainer();
      final tsDevice = _device(fingerprint: 'fp-1', ip: '100.64.0.20', alias: 'Workstation');
      final lanDevice = _device(fingerprint: 'fp-1', ip: '192.168.1.20', alias: 'Workstation');

      await ref.redux(nearbyDevicesProvider).dispatchAsync(RegisterDeviceAction(tsDevice, source: DeviceDiscoverySource.tailscale));
      expect(ref.read(nearbyDevicesProvider).devices['fp-1']?.ip, '100.64.0.20');

      await ref.redux(nearbyDevicesProvider).dispatchAsync(RegisterDeviceAction(lanDevice));
      expect(ref.read(nearbyDevicesProvider).devices['fp-1']?.ip, '192.168.1.20');
    });

    test('displays Tailscale device normally when only reachable via Tailscale', () async {
      final ref = createContainer();
      final tsDevice = _device(fingerprint: 'fp-remote', ip: '100.90.12.34', alias: 'Remote Mac');

      await ref.redux(nearbyDevicesProvider).dispatchAsync(RegisterDeviceAction(tsDevice, source: DeviceDiscoverySource.tailscale));

      final stored = ref.read(nearbyDevicesProvider).allDevices['fp-remote'];
      expect(stored, isNotNull);
      expect(stored!.ip, '100.90.12.34');
      expect(stored.alias, 'Remote Mac');
    });

    test('mergeDiscoveredDevice updates Tailscale device with refreshed Tailscale observation', () {
      final oldTs = _device(fingerprint: 'fp-2', ip: '100.64.0.5', alias: 'Old Name');
      final newTs = _device(fingerprint: 'fp-2', ip: '100.64.0.5', alias: 'New Name');

      final merged = mergeDiscoveredDevice(
        currentDevices: {'fp-2': oldTs},
        incoming: newTs,
        source: DeviceDiscoverySource.tailscale,
      );

      expect(merged['fp-2']?.alias, 'New Name');
    });
  });

  group('TailscaleDiscoveryService', () {
    const credentials = TailscaleCredentials(
      tailnet: '-',
      clientId: 'client-id',
      clientSecret: 'mock-oauth-secret',
    );

    test('bounds probe concurrency, excludes own fingerprint, and skips unreachable peers', () async {
      final transport = _MockTailscaleTransport(
        devicesJson: [
          for (int i = 1; i <= 10; i++)
            {
              'id': 'node-$i',
              'name': 'node-$i.ts.net',
              'hostname': 'node-$i',
              'addresses': ['100.64.0.$i'],
              'connectedToControl': true,
            },
        ],
      );

      final authClient = TailscaleAuthClient(transport: transport);
      final apiClient = TailscaleApiClient(authClient: authClient, transport: transport);
      final service = TailscaleDiscoveryService(
        authClient: authClient,
        apiClient: apiClient,
        maxConcurrency: 3,
        probeTimeout: const Duration(milliseconds: 500),
        localIpResolver: () async => const {'100.64.0.1'}, // excludes node-1 by local IP
      );

      var inFlight = 0;
      var peakInFlight = 0;
      final probedIps = <String>[];
      final streamedFingerprints = <String>[];

      final found = await service.discoverDevices(
        credentials: credentials,
        port: 53317,
        https: true,
        ownFingerprint: 'FP-SELF',
        probeDevice: ({required ip, required port, required https, required timeout}) async {
          inFlight++;
          peakInFlight = max(peakInFlight, inFlight);
          probedIps.add(ip);
          try {
            await Future<void>.delayed(const Duration(milliseconds: 20));
            if (ip == '100.64.0.2') {
              // Matches ownFingerprint -> must be filtered out
              return _device(fingerprint: 'FP-SELF', ip: ip, alias: 'Self');
            }
            if (ip == '100.64.0.3') {
              throw Exception('connection refused');
            }
            if (ip == '100.64.0.4' || ip == '100.64.0.5') {
              return _device(fingerprint: 'FP-$ip', ip: ip, alias: 'Peer $ip');
            }
            return null;
          } finally {
            inFlight--;
          }
        },
        onDeviceFound: (device) {
          streamedFingerprints.add(device.fingerprint);
        },
      );

      expect(probedIps, isNot(contains('100.64.0.1')));
      expect(peakInFlight, lessThanOrEqualTo(3));
      expect(found.map((d) => d.fingerprint).toSet(), {'FP-100.64.0.4', 'FP-100.64.0.5'});
      expect(streamedFingerprints.toSet(), {'FP-100.64.0.4', 'FP-100.64.0.5'});
    });

    test('testConnection reports online device count excluding local IPs', () async {
      final transport = _MockTailscaleTransport(
        devicesJson: [
          {
            'id': 'self',
            'name': 'self.ts.net',
            'hostname': 'self',
            'addresses': ['100.64.0.1'],
            'connectedToControl': true,
          },
          {
            'id': 'peer-1',
            'name': 'peer-1.ts.net',
            'hostname': 'peer-1',
            'addresses': ['100.64.0.2'],
            'connectedToControl': true,
          },
          {
            'id': 'peer-2',
            'name': 'peer-2.ts.net',
            'hostname': 'peer-2',
            'addresses': ['100.64.0.3'],
            'connectedToControl': false,
          },
        ],
      );

      final authClient = TailscaleAuthClient(transport: transport);
      final apiClient = TailscaleApiClient(authClient: authClient, transport: transport);
      final service = TailscaleDiscoveryService(
        authClient: authClient,
        apiClient: apiClient,
        localIpResolver: () async => const {'100.64.0.1'},
      );

      final result = await service.testConnection(credentials);
      expect(result.success, isTrue);
      expect(result.onlineDeviceCount, 1);
      expect(result.errorMessage, isNull);
    });

    test('testConnection returns failure message when API returns an error status', () async {
      final transport = _MockTailscaleTransport(
        devicesJson: const [],
        devicesStatusCode: 403,
      );

      final authClient = TailscaleAuthClient(transport: transport);
      final apiClient = TailscaleApiClient(authClient: authClient, transport: transport);
      final service = TailscaleDiscoveryService(
        authClient: authClient,
        apiClient: apiClient,
        localIpResolver: () async => const {},
      );

      final result = await service.testConnection(credentials);
      expect(result.success, isFalse);
      expect(result.errorMessage, contains('403'));
      expect(result.errorMessage, isNot(contains(credentials.clientSecret)));
    });

    test('retries cold peers once when initial probe fails without re-probing warm peers', () async {
      final transport = _MockTailscaleTransport(
        devicesJson: const [
          {
            'id': 'warm-peer',
            'name': 'warm.ts.net',
            'hostname': 'warm',
            'addresses': ['100.64.0.10'],
            'connectedToControl': true,
          },
          {
            'id': 'cold-peer',
            'name': 'cold.ts.net',
            'hostname': 'cold',
            'addresses': ['100.64.0.11'],
            'connectedToControl': true,
          },
        ],
      );

      final authClient = TailscaleAuthClient(transport: transport);
      final apiClient = TailscaleApiClient(authClient: authClient, transport: transport);
      final service = TailscaleDiscoveryService(
        authClient: authClient,
        apiClient: apiClient,
        retryDelay: Duration.zero,
        localIpResolver: () async => const {},
      );

      final probeCounts = <String, int>{};
      final found = await service.discoverDevices(
        credentials: credentials,
        port: 53317,
        https: true,
        ownFingerprint: 'FP-SELF',
        probeDevice: ({required ip, required port, required https, required timeout}) async {
          final attempt = (probeCounts[ip] ?? 0) + 1;
          probeCounts[ip] = attempt;
          if (ip == '100.64.0.10') {
            return _device(fingerprint: 'FP-WARM', ip: ip, alias: 'Warm Peer');
          }
          // Cold peer fails on attempt 1 (e.g. cold WireGuard handshake) and succeeds on attempt 2.
          if (attempt == 1) {
            throw TimeoutException('cold tunnel handshake');
          }
          return _device(fingerprint: 'FP-COLD', ip: ip, alias: 'Cold Peer');
        },
      );

      expect(found.map((d) => d.fingerprint).toSet(), {'FP-WARM', 'FP-COLD'});
      expect(probeCounts['100.64.0.10'], 1);
      expect(probeCounts['100.64.0.11'], 2);
    });

    test('coalesces background scans while running or within cooldown window', () {
      var now = DateTime.utc(2026, 5, 1, 10, 0, 0);
      final transport = _MockTailscaleTransport(devicesJson: const []);
      final authClient = TailscaleAuthClient(transport: transport);
      final apiClient = TailscaleApiClient(authClient: authClient, transport: transport);
      final service = TailscaleDiscoveryService(
        authClient: authClient,
        apiClient: apiClient,
        backgroundCooldown: const Duration(seconds: 10),
        clock: () => now,
        localIpResolver: () async => const {},
      );

      expect(service.shouldSkipBackgroundScan(), isFalse);

      final gen = service.beginScanGeneration();
      expect(service.shouldSkipBackgroundScan(), isTrue);

      service.markScanCompleted(gen);
      service.endScanGeneration(gen);
      expect(service.shouldSkipBackgroundScan(), isTrue);

      now = now.add(const Duration(seconds: 9));
      expect(service.shouldSkipBackgroundScan(), isTrue);

      now = now.add(const Duration(seconds: 1));
      expect(service.shouldSkipBackgroundScan(), isFalse);
    });
  });

  group('Platform discovery strategy (Desktop CLI-first + Mobile Web API)', () {
    const emptyCredentials = TailscaleCredentials(
      tailnet: '',
      clientId: '',
      clientSecret: '',
    );
    const configuredCredentials = TailscaleCredentials(
      tailnet: '-',
      clientId: 'client-id',
      clientSecret: 'mock-oauth-secret',
    );

    test('desktop uses local CLI without OAuth credentials and never calls Web API', () async {
      final transport = _MockTailscaleTransport(devicesJson: const []);
      final authClient = TailscaleAuthClient(transport: transport);
      final apiClient = TailscaleApiClient(authClient: authClient, transport: transport);
      final cliClient = TailscaleCliClient(
        candidateExecutables: () => const ['tailscale'],
        runProcess: (executable, arguments, timeout) async {
          return TailscaleCliProcessResult(
            exitCode: 0,
            stdout: jsonEncode({
              'BackendState': 'Running',
              'Self': {
                'TailscaleIPs': ['100.64.0.1'],
              },
              'Peer': {
                'p1': {
                  'ID': 'desktop-peer',
                  'HostName': 'linux-box',
                  'TailscaleIPs': ['100.64.0.9'],
                  'Online': true,
                },
              },
            }),
            stderr: '',
          );
        },
      );

      final service = TailscaleDiscoveryService(
        authClient: authClient,
        apiClient: apiClient,
        cliClient: cliClient,
        isDesktopPlatform: () => true,
        localIpResolver: () async => const {},
      );

      expect(service.canDiscover(emptyCredentials), isTrue);

      final testResult = await service.testConnection(emptyCredentials);
      expect(testResult.success, isTrue);
      expect(testResult.method, TailscaleDiscoveryMethod.cli);
      expect(testResult.onlineDeviceCount, 1);

      final discovered = await service.discoverDevices(
        credentials: emptyCredentials,
        port: 53317,
        https: true,
        ownFingerprint: 'FP-SELF',
        probeDevice: ({required ip, required port, required https, required timeout}) async {
          return _device(fingerprint: 'FP-$ip', ip: ip, alias: 'Linux Box');
        },
      );

      expect(discovered.map((d) => d.ip).toList(), ['100.64.0.9']);
      expect(transport.postCount, 0);
      expect(transport.getCount, 0);
    });

    test('desktop falls back to Web API when CLI is unavailable and OAuth credentials exist', () async {
      final transport = _MockTailscaleTransport(
        devicesJson: const [
          {
            'id': 'api-peer',
            'name': 'api-peer.ts.net',
            'hostname': 'api-peer',
            'addresses': ['100.77.0.5'],
            'connectedToControl': true,
          },
        ],
      );
      final authClient = TailscaleAuthClient(transport: transport);
      final apiClient = TailscaleApiClient(authClient: authClient, transport: transport);
      final cliClient = TailscaleCliClient(
        candidateExecutables: () => const ['tailscale'],
        runProcess: (executable, arguments, timeout) async {
          return const TailscaleCliProcessResult(exitCode: 1, stdout: '', stderr: 'not running');
        },
      );

      final service = TailscaleDiscoveryService(
        authClient: authClient,
        apiClient: apiClient,
        cliClient: cliClient,
        isDesktopPlatform: () => true,
        localIpResolver: () async => const {},
      );

      final testResult = await service.testConnection(configuredCredentials);
      expect(testResult.success, isTrue);
      expect(testResult.method, TailscaleDiscoveryMethod.webApi);
      expect(testResult.onlineDeviceCount, 1);
      expect(transport.getCount, 1);
    });

    test('desktop surfaces CLI error when CLI fails and no OAuth credentials are configured', () async {
      final transport = _MockTailscaleTransport(devicesJson: const []);
      final authClient = TailscaleAuthClient(transport: transport);
      final apiClient = TailscaleApiClient(authClient: authClient, transport: transport);
      final cliClient = TailscaleCliClient(
        candidateExecutables: () => const ['tailscale'],
        runProcess: (executable, arguments, timeout) async {
          return TailscaleCliProcessResult(
            exitCode: 0,
            stdout: jsonEncode({'BackendState': 'NeedsLogin'}),
            stderr: '',
          );
        },
      );

      final service = TailscaleDiscoveryService(
        authClient: authClient,
        apiClient: apiClient,
        cliClient: cliClient,
        isDesktopPlatform: () => true,
        localIpResolver: () async => const {},
      );

      final testResult = await service.testConnection(emptyCredentials);
      expect(testResult.success, isFalse);
      expect(testResult.errorMessage, contains('NeedsLogin'));
      expect(transport.postCount, 0);
    });

    test('mobile skips CLI and uses OAuth Web API directly', () async {
      var cliCalled = false;
      final transport = _MockTailscaleTransport(
        devicesJson: const [
          {
            'id': 'mobile-peer',
            'name': 'mobile-peer.ts.net',
            'hostname': 'mobile-peer',
            'addresses': ['100.99.0.2'],
            'connectedToControl': true,
          },
        ],
      );
      final authClient = TailscaleAuthClient(transport: transport);
      final apiClient = TailscaleApiClient(authClient: authClient, transport: transport);
      final cliClient = TailscaleCliClient(
        candidateExecutables: () => const ['tailscale'],
        runProcess: (executable, arguments, timeout) async {
          cliCalled = true;
          throw StateError('CLI must not be invoked on mobile');
        },
      );

      final service = TailscaleDiscoveryService(
        authClient: authClient,
        apiClient: apiClient,
        cliClient: cliClient,
        isDesktopPlatform: () => false,
        localIpResolver: () async => const {},
      );

      expect(service.canDiscover(emptyCredentials), isFalse);
      expect(service.canDiscover(configuredCredentials), isTrue);

      final testResult = await service.testConnection(configuredCredentials);
      expect(cliCalled, isFalse);
      expect(testResult.success, isTrue);
      expect(testResult.method, TailscaleDiscoveryMethod.webApi);
      expect(testResult.onlineDeviceCount, 1);
    });
  });
}

Device _device({
  required String fingerprint,
  required String ip,
  required String alias,
}) {
  return Device(
    signalingId: null,
    ip: ip,
    version: '2.1',
    port: 53317,
    https: true,
    fingerprint: fingerprint,
    alias: alias,
    deviceModel: 'Desktop',
    deviceType: DeviceType.desktop,
    download: false,
    channels: [
      HttpChannel(
        host: ip,
        port: 53317,
        https: true,
        outbound: ChannelOutbound.reachable,
      ),
    ],
  );
}
