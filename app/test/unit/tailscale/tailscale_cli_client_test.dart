import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:localsend_app/tailscale/tailscale_cli_client.dart';
import 'package:test/test.dart';

void main() {
  group('TailscaleCliClient.parseStatusJson', () {
    test('parses Self IPs and Peer entries including Online flag and Go zero LastSeen', () {
      final raw = jsonEncode({
        'BackendState': 'Running',
        'Self': {
          'ID': 'self-id',
          'HostName': 'my-desktop',
          'TailscaleIPs': ['100.64.0.1', 'fd7a:115c:a1e0::1'],
        },
        'Peer': {
          'nodekey:aaa': {
            'ID': 'peer-1',
            'HostName': 'macbook',
            'DNSName': 'macbook.tailnet.ts.net.',
            'TailscaleIPs': ['fd7a:115c:a1e0::2', '100.64.0.2'],
            'Online': true,
            'LastSeen': '0001-01-01T00:00:00Z',
          },
          'nodekey:bbb': {
            'ID': 'peer-2',
            'HostName': 'phone',
            'DNSName': 'phone.tailnet.ts.net.',
            'TailscaleIPs': ['100.64.0.3'],
            'Online': false,
            'LastSeen': '2026-05-01T09:59:00Z',
          },
        },
      });

      final status = TailscaleCliClient.parseStatusJson(raw);
      expect(status.backendState, 'Running');
      expect(status.selfIps, containsAll(['100.64.0.1', 'fd7a:115c:a1e0::1']));
      expect(status.peers, hasLength(2));

      final peer1 = status.peers.firstWhere((p) => p.id == 'peer-1');
      expect(peer1.name, 'macbook.tailnet.ts.net');
      expect(peer1.tailscaleIpv4, '100.64.0.2');
      expect(peer1.connectedToControl, isTrue);
      expect(peer1.lastSeen, isNull);
    });

    test('handles null Peer map cleanly', () {
      final status = TailscaleCliClient.parseStatusJson(
        jsonEncode({
          'BackendState': 'Running',
          'Self': {
            'TailscaleIPs': ['100.64.0.1'],
          },
          'Peer': null,
        }),
      );

      expect(status.peers, isEmpty);
      expect(status.selfIps, {'100.64.0.1'});
    });

    test('throws TailscaleCliException when BackendState is not Running', () {
      expect(
        () => TailscaleCliClient.parseStatusJson(
          jsonEncode({'BackendState': 'Stopped'}),
        ),
        throwsA(
          isA<TailscaleCliException>().having(
            (e) => e.message,
            'message',
            contains('Stopped'),
          ),
        ),
      );
    });
  });

  group('TailscaleCliClient.fetchOnlinePeers', () {
    test('falls back across candidate executable paths, caches winner, and excludes Self IP', () async {
      final triedExecutables = <String>[];

      final client = TailscaleCliClient(
        candidateExecutables: () => const ['tailscale', r'C:\Program Files\Tailscale\tailscale.exe'],
        runProcess: (executable, arguments, timeout) async {
          triedExecutables.add(executable);
          if (executable == 'tailscale') {
            throw const ProcessException('tailscale', ['status', '--json'], 'not found', 2);
          }
          expect(arguments, ['status', '--json']);
          return TailscaleCliProcessResult(
            exitCode: 0,
            stdout: jsonEncode({
              'BackendState': 'Running',
              'Self': {
                'TailscaleIPs': ['100.64.0.1'],
              },
              'Peer': {
                'k1': {
                  'ID': 'self-echo',
                  'HostName': 'self',
                  'TailscaleIPs': ['100.64.0.1'],
                  'Online': true,
                },
                'k2': {
                  'ID': 'online-peer',
                  'HostName': 'studio',
                  'TailscaleIPs': ['100.80.1.9'],
                  'Online': true,
                },
                'k3': {
                  'ID': 'offline-peer',
                  'HostName': 'nas',
                  'TailscaleIPs': ['100.80.1.10'],
                  'Online': false,
                },
              },
            }),
            stderr: '',
          );
        },
      );

      final first = await client.fetchOnlinePeers();
      expect(first.map((c) => c.ip).toList(), ['100.80.1.9']);
      expect(triedExecutables, ['tailscale', r'C:\Program Files\Tailscale\tailscale.exe']);

      // Second call uses cached working executable directly.
      triedExecutables.clear();
      final second = await client.fetchOnlinePeers();
      expect(second.map((c) => c.ip).toList(), ['100.80.1.9']);
      expect(triedExecutables, [r'C:\Program Files\Tailscale\tailscale.exe']);
    });

    test('throws TailscaleCliException on timeout or non-zero exit code', () async {
      final timeoutClient = TailscaleCliClient(
        candidateExecutables: () => const ['tailscale'],
        runProcess: (executable, arguments, timeout) async {
          throw TimeoutException('timed out');
        },
      );
      await expectLater(
        timeoutClient.fetchOnlinePeers,
        throwsA(isA<TailscaleCliException>()),
      );

      final failingClient = TailscaleCliClient(
        candidateExecutables: () => const ['tailscale'],
        runProcess: (executable, arguments, timeout) async {
          return const TailscaleCliProcessResult(
            exitCode: 1,
            stdout: '',
            stderr: 'failed to connect to local tailscaled',
          );
        },
      );
      await expectLater(
        failingClient.fetchOnlinePeers,
        throwsA(
          isA<TailscaleCliException>().having(
            (e) => e.message,
            'message',
            contains('tailscaled'),
          ),
        ),
      );
    });
  });
}
