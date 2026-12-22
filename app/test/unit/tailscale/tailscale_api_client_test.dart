import 'dart:convert';

import 'package:localsend_app/tailscale/tailscale_api_client.dart';
import 'package:localsend_app/tailscale/tailscale_auth_client.dart';
import 'package:test/test.dart';

class _StubTransport implements TailscaleHttpTransport {
  final Future<TailscaleHttpResponse> Function(Uri uri, Map<String, String> fields) onPost;
  final Future<TailscaleHttpResponse> Function(Uri uri, Map<String, String>? headers) onGet;

  int postCount = 0;
  int getCount = 0;

  _StubTransport({
    required this.onPost,
    required this.onGet,
  });

  @override
  Future<TailscaleHttpResponse> postForm(
    Uri uri, {
    required Map<String, String> fields,
    Map<String, String>? headers,
    required Duration timeout,
  }) {
    postCount++;
    return onPost(uri, fields);
  }

  @override
  Future<TailscaleHttpResponse> get(
    Uri uri, {
    Map<String, String>? headers,
    required Duration timeout,
  }) {
    getCount++;
    return onGet(uri, headers);
  }

  @override
  void close() {}
}

void main() {
  group('isTailscaleIpv4', () {
    test('accepts valid 100.64.0.0/10 CGNAT IPv4 addresses', () {
      expect(isTailscaleIpv4('100.64.0.1'), isTrue);
      expect(isTailscaleIpv4('100.100.100.100'), isTrue);
      expect(isTailscaleIpv4('100.127.255.254'), isTrue);
    });

    test('rejects LAN, public 100.x, IPv6, and invalid strings', () {
      expect(isTailscaleIpv4('192.168.1.10'), isFalse);
      expect(isTailscaleIpv4('10.0.0.5'), isFalse);
      expect(isTailscaleIpv4('100.63.255.255'), isFalse);
      expect(isTailscaleIpv4('100.128.0.1'), isFalse);
      expect(isTailscaleIpv4('fd7a:115c:a1e0::1'), isFalse);
      expect(isTailscaleIpv4(null), isFalse);
      expect(isTailscaleIpv4(''), isFalse);
      expect(isTailscaleIpv4('100.64.0.256'), isFalse);
    });
  });

  group('filterTailscaleDevices', () {
    final now = DateTime.utc(2026, 5, 1, 10, 0, 0);

    test('filters offline devices, falls back to lastSeen, extracts 100.x IPv4, and excludes local IP', () {
      final devices = [
        // Online peer with IPv6 first and CGNAT IPv4 second -> kept with 100.64.0.2
        TailscaleDevice(
          id: '1',
          name: 'laptop.ts.net',
          hostname: 'laptop',
          addresses: const ['fd7a:115c:a1e0::2', '100.64.0.2'],
          connectedToControl: true,
          lastSeen: now.subtract(const Duration(hours: 2)),
        ),
        // Explicitly offline even with recent lastSeen -> excluded
        TailscaleDevice(
          id: '2',
          name: 'offline.ts.net',
          hostname: 'offline',
          addresses: const ['100.64.0.3'],
          connectedToControl: false,
          lastSeen: now.subtract(const Duration(seconds: 10)),
        ),
        // Missing connectedToControl + recent lastSeen -> kept via fallback
        TailscaleDevice(
          id: '3',
          name: 'recent-fallback.ts.net',
          hostname: 'recent-fallback',
          addresses: const ['100.100.1.9'],
          connectedToControl: null,
          lastSeen: now.subtract(const Duration(minutes: 2)),
        ),
        // Missing connectedToControl + stale lastSeen -> excluded
        TailscaleDevice(
          id: '4',
          name: 'stale-fallback.ts.net',
          hostname: 'stale-fallback',
          addresses: const ['100.100.1.10'],
          connectedToControl: null,
          lastSeen: now.subtract(const Duration(minutes: 15)),
        ),
        // Local machine's own Tailscale IP -> excluded
        TailscaleDevice(
          id: '5',
          name: 'self.ts.net',
          hostname: 'self',
          addresses: const ['100.64.0.1'],
          connectedToControl: true,
          lastSeen: now,
        ),
        // Online device with only IPv6 (no 100.x.y.z IPv4) -> excluded
        TailscaleDevice(
          id: '6',
          name: 'ipv6-only.ts.net',
          hostname: 'ipv6-only',
          addresses: const ['fd7a:115c:a1e0::6'],
          connectedToControl: true,
          lastSeen: now,
        ),
        // Duplicate IP of device 1 -> deduplicated
        TailscaleDevice(
          id: '7',
          name: 'dup.ts.net',
          hostname: 'dup',
          addresses: const ['100.64.0.2'],
          connectedToControl: true,
          lastSeen: now,
        ),
      ];

      final candidates = filterTailscaleDevices(
        devices,
        localIps: const {'192.168.1.50', '100.64.0.1'},
        now: now,
      );

      expect(candidates.map((c) => c.ip).toList(), ['100.64.0.2', '100.100.1.9']);
      expect(candidates.map((c) => c.device.id).toList(), ['1', '3']);
    });
  });

  group('TailscaleApiClient', () {
    test('uses default "-" tailnet when empty and retries once on HTTP 401', () async {
      Uri? capturedUri;
      final seenAuthHeaders = <String?>[];
      var tokenNumber = 0;

      final transport = _StubTransport(
        onPost: (uri, fields) async {
          tokenNumber++;
          return TailscaleHttpResponse(
            statusCode: 200,
            body: jsonEncode({
              'access_token': 'tok-$tokenNumber',
              'expires_in': 3600,
            }),
          );
        },
        onGet: (uri, headers) async {
          capturedUri = uri;
          seenAuthHeaders.add(headers?['authorization']);
          if (seenAuthHeaders.length == 1) {
            return const TailscaleHttpResponse(statusCode: 401, body: '{"message":"expired"}');
          }
          return TailscaleHttpResponse(
            statusCode: 200,
            body: jsonEncode({
              'devices': [
                {
                  'id': 'node-1',
                  'name': 'peer.ts.net',
                  'hostname': 'peer',
                  'addresses': ['100.88.1.5', 'fd7a:115c:a1e0::5'],
                  'connectedToControl': true,
                  'lastSeen': '2026-05-01T10:00:00Z',
                },
              ],
            }),
          );
        },
      );

      final authClient = TailscaleAuthClient(transport: transport);
      final apiClient = TailscaleApiClient(authClient: authClient, transport: transport);

      final devices = await apiClient.fetchDevices(
        const TailscaleCredentials(
          tailnet: '   ',
          clientId: 'client-id',
          clientSecret: 'client-secret',
        ),
      );

      expect(capturedUri.toString(), 'https://api.tailscale.com/api/v2/tailnet/-/devices');
      expect(seenAuthHeaders, ['Bearer tok-1', 'Bearer tok-2']);
      expect(transport.postCount, 2);
      expect(transport.getCount, 2);
      expect(devices, hasLength(1));
      expect(devices.first.tailscaleIpv4, '100.88.1.5');
    });
  });
}
