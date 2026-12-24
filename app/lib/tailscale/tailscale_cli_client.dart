import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:localsend_app/tailscale/tailscale_api_client.dart';
import 'package:logging/logging.dart';

final _logger = Logger('TailscaleCli');

/// Raw output from invoking the local `tailscale` CLI executable.
class TailscaleCliProcessResult {
  final int exitCode;
  final String stdout;
  final String stderr;

  const TailscaleCliProcessResult({
    required this.exitCode,
    required this.stdout,
    required this.stderr,
  });
}

/// Process runner signature used by [TailscaleCliClient] so unit tests can
/// simulate CLI invocations without spawning OS processes.
typedef TailscaleCliProcessRunner =
    Future<TailscaleCliProcessResult> Function(
      String executable,
      List<String> arguments,
      Duration timeout,
    );

/// Parsed snapshot returned by `tailscale status --json`.
class TailscaleCliStatus {
  final String backendState;
  final Set<String> selfIps;
  final List<TailscaleDevice> peers;

  const TailscaleCliStatus({
    required this.backendState,
    required this.selfIps,
    required this.peers,
  });
}

/// Exception thrown when querying the local `tailscale` CLI fails or when
/// the local Tailscale daemon is not running.
class TailscaleCliException implements Exception {
  final String message;

  const TailscaleCliException(this.message);

  @override
  String toString() => message;
}

/// Discovers online Tailscale peers on desktop platforms via the local
/// `tailscale status --json` command without requiring OAuth credentials.
class TailscaleCliClient {
  static const Duration defaultTimeout = Duration(seconds: 4);

  final TailscaleCliProcessRunner _runProcess;
  final List<String> Function() _candidateExecutables;
  final Duration _timeout;

  String? _resolvedExecutable;

  TailscaleCliClient({
    TailscaleCliProcessRunner? runProcess,
    List<String> Function()? candidateExecutables,
    Duration timeout = defaultTimeout,
  }) : _runProcess = runProcess ?? _defaultRunProcess,
       _candidateExecutables = candidateExecutables ?? defaultCandidateExecutables,
       _timeout = timeout;

  /// Returns candidate CLI executable names/paths for the current desktop OS.
  static List<String> defaultCandidateExecutables() {
    if (Platform.isWindows) {
      return const [
        'tailscale',
        r'C:\Program Files\Tailscale\tailscale.exe',
        r'C:\Program Files (x86)\Tailscale\tailscale.exe',
      ];
    }
    if (Platform.isMacOS) {
      return const [
        'tailscale',
        '/Applications/Tailscale.app/Contents/MacOS/Tailscale',
        '/opt/homebrew/bin/tailscale',
        '/usr/local/bin/tailscale',
      ];
    }
    if (Platform.isLinux) {
      return const [
        'tailscale',
        '/usr/bin/tailscale',
        '/usr/local/bin/tailscale',
      ];
    }
    return const ['tailscale'];
  }

  /// Parses the JSON output of `tailscale status --json` into a [TailscaleCliStatus].
  static TailscaleCliStatus parseStatusJson(String rawJson) {
    final Object? decoded;
    try {
      decoded = jsonDecode(rawJson);
    } catch (_) {
      throw const TailscaleCliException('Invalid JSON returned by local Tailscale CLI.');
    }

    if (decoded is! Map<String, dynamic>) {
      throw const TailscaleCliException('Unexpected JSON structure from local Tailscale CLI.');
    }

    final backendState = (decoded['BackendState'] ?? '').toString();
    if (backendState.isNotEmpty && backendState != 'Running') {
      throw TailscaleCliException('Tailscale is not running (state: $backendState).');
    }

    final selfIps = <String>{};
    final selfJson = decoded['Self'];
    if (selfJson is Map<String, dynamic>) {
      final rawSelfIps = selfJson['TailscaleIPs'];
      if (rawSelfIps is List) {
        for (final ip in rawSelfIps.whereType<String>()) {
          final trimmed = ip.trim();
          if (trimmed.isNotEmpty) {
            selfIps.add(trimmed);
          }
        }
      }
    }

    final peers = <TailscaleDevice>[];
    final peerMap = decoded['Peer'];
    if (peerMap is Map<String, dynamic>) {
      for (final entry in peerMap.values) {
        if (entry is! Map<String, dynamic>) {
          continue;
        }
        peers.add(_parsePeer(entry));
      }
    }

    return TailscaleCliStatus(
      backendState: backendState,
      selfIps: selfIps,
      peers: peers,
    );
  }

  /// Queries `tailscale status --json` using the first working executable.
  Future<TailscaleCliStatus> fetchStatus() async {
    final candidates = <String>[
      ?_resolvedExecutable,
      for (final path in _candidateExecutables())
        if (path != _resolvedExecutable) path,
    ];

    TailscaleCliException? lastFailure;
    var executableFound = false;

    for (final executable in candidates) {
      final TailscaleCliProcessResult result;
      try {
        result = await _runProcess(executable, const ['status', '--json'], _timeout);
      } on ProcessException {
        if (_resolvedExecutable == executable) {
          _resolvedExecutable = null;
        }
        continue;
      } on TimeoutException {
        _logger.warning('Tailscale CLI timed out ($executable).');
        throw const TailscaleCliException('Local Tailscale CLI timed out.');
      } catch (e) {
        lastFailure = TailscaleCliException('Failed to run Tailscale CLI: $e');
        continue;
      }

      executableFound = true;
      _resolvedExecutable = executable;

      if (result.exitCode != 0) {
        final stderrText = result.stderr.trim();
        final detail = stderrText.isNotEmpty ? stderrText.split('\n').first.trim() : 'exit code ${result.exitCode}';
        throw TailscaleCliException('Tailscale CLI failed: $detail');
      }

      return parseStatusJson(result.stdout);
    }

    if (!executableFound) {
      throw lastFailure ?? const TailscaleCliException('Tailscale CLI not found on this device.');
    }

    throw lastFailure ?? const TailscaleCliException('Failed to query local Tailscale CLI.');
  }

  /// Fetches and filters online Tailscale peers via the local CLI.
  Future<List<TailscalePeerCandidate>> fetchOnlinePeers({
    Set<String> localIps = const {},
    DateTime? now,
  }) async {
    final status = await fetchStatus();
    return filterTailscaleDevices(
      status.peers,
      localIps: {...localIps, ...status.selfIps},
      now: now,
    );
  }

  static TailscaleDevice _parsePeer(Map<String, dynamic> json) {
    final rawIps = json['TailscaleIPs'];
    final addresses = rawIps is List ? rawIps.whereType<String>().toList() : const <String>[];

    final dnsName = (json['DNSName'] ?? '').toString().replaceFirst(RegExp(r'\.$'), '');
    final hostName = (json['HostName'] ?? '').toString();
    final onlineRaw = json['Online'];
    final online = onlineRaw is bool ? onlineRaw : null;

    DateTime? lastSeen;
    final rawLastSeen = json['LastSeen'];
    if (rawLastSeen is String) {
      final parsed = DateTime.tryParse(rawLastSeen)?.toUtc();
      // Go's zero time ("0001-01-01T00:00:00Z") indicates no recorded timestamp.
      if (parsed != null && parsed.year > 1) {
        lastSeen = parsed;
      }
    }

    return TailscaleDevice(
      id: (json['ID'] ?? '').toString(),
      name: dnsName.isNotEmpty ? dnsName : hostName,
      hostname: hostName,
      addresses: addresses,
      connectedToControl: online,
      lastSeen: lastSeen,
    );
  }

  static Future<TailscaleCliProcessResult> _defaultRunProcess(
    String executable,
    List<String> arguments,
    Duration timeout,
  ) async {
    // Use runInShell: false so Windows GUI builds never flash a console window.
    final process = await Process.start(
      executable,
      arguments,
      runInShell: false,
    );

    final stdoutFuture = utf8.decoder.bind(process.stdout).join();
    final stderrFuture = utf8.decoder.bind(process.stderr).join();

    try {
      final exitCode = await process.exitCode.timeout(timeout);
      final stdout = await stdoutFuture.timeout(timeout);
      final stderr = await stderrFuture.timeout(timeout);
      return TailscaleCliProcessResult(
        exitCode: exitCode,
        stdout: stdout,
        stderr: stderr,
      );
    } on TimeoutException {
      process.kill();
      rethrow;
    }
  }
}
