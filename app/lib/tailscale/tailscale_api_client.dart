import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:localsend_app/tailscale/tailscale_auth_client.dart';
import 'package:logging/logging.dart';

final _logger = Logger('TailscaleApi');

/// Checks whether [ip] is a Tailscale CGNAT IPv4 address (`100.64.0.0/10`).
bool isTailscaleIpv4(String? ip) {
  if (ip == null || ip.isEmpty) {
    return false;
  }

  final parts = ip.trim().split('.');
  if (parts.length != 4) {
    return false;
  }

  final octets = <int>[];
  for (final part in parts) {
    if (part.isEmpty || part.length > 3) {
      return false;
    }
    final value = int.tryParse(part);
    if (value == null || value < 0 || value > 255) {
      return false;
    }
    octets.add(value);
  }

  return octets[0] == 100 && octets[1] >= 64 && octets[1] <= 127;
}

/// A device returned by the Tailscale `/api/v2/tailnet/{tailnet}/devices` endpoint.
class TailscaleDevice {
  final String id;
  final String name;
  final String hostname;
  final List<String> addresses;
  final bool? connectedToControl;
  final DateTime? lastSeen;

  const TailscaleDevice({
    required this.id,
    required this.name,
    required this.hostname,
    required this.addresses,
    required this.connectedToControl,
    required this.lastSeen,
  });

  factory TailscaleDevice.fromJson(Map<String, dynamic> json) {
    final rawAddresses = json['addresses'];
    final addresses = rawAddresses is List ? rawAddresses.whereType<String>().toList() : const <String>[];

    final rawConnected = json['connectedToControl'];
    final connectedToControl = rawConnected is bool ? rawConnected : null;

    final rawLastSeen = json['lastSeen'];
    final lastSeen = rawLastSeen is String ? DateTime.tryParse(rawLastSeen)?.toUtc() : null;

    return TailscaleDevice(
      id: (json['id'] ?? json['nodeId'] ?? '').toString(),
      name: (json['name'] ?? '').toString(),
      hostname: (json['hostname'] ?? '').toString(),
      addresses: addresses,
      connectedToControl: connectedToControl,
      lastSeen: lastSeen,
    );
  }

  /// Extracts the first `100.64.0.0/10` CGNAT IPv4 address of this device, if any.
  String? get tailscaleIpv4 {
    for (final address in addresses) {
      final trimmed = address.trim();
      if (isTailscaleIpv4(trimmed)) {
        return trimmed;
      }
    }
    return null;
  }
}

/// A filtered, online Tailscale peer candidate ready for LocalSend probing.
class TailscalePeerCandidate {
  final String ip;
  final TailscaleDevice device;

  const TailscalePeerCandidate({
    required this.ip,
    required this.device,
  });
}

/// Determines whether [device] is currently online.
///
/// Prefers the explicit `connectedToControl` flag when present, and falls back
/// to checking whether `lastSeen` is within [recentThreshold] when the field is absent.
bool isTailscaleDeviceOnline(
  TailscaleDevice device, {
  DateTime? now,
  Duration recentThreshold = const Duration(minutes: 5),
}) {
  if (device.connectedToControl != null) {
    return device.connectedToControl!;
  }

  final lastSeen = device.lastSeen;
  if (lastSeen == null) {
    return false;
  }

  final currentTime = (now ?? DateTime.now()).toUtc();
  return currentTime.difference(lastSeen.toUtc()) <= recentThreshold;
}

/// Filters [devices] to online Tailscale peers with a `100.64.0.0/10` IPv4 address,
/// excluding any IP belonging to this machine ([localIps]).
List<TailscalePeerCandidate> filterTailscaleDevices(
  List<TailscaleDevice> devices, {
  Set<String> localIps = const {},
  DateTime? now,
  Duration recentThreshold = const Duration(minutes: 5),
}) {
  final normalizedLocalIps = localIps.map((ip) => ip.trim()).toSet();
  final seenIps = <String>{};
  final candidates = <TailscalePeerCandidate>[];

  for (final device in devices) {
    if (!isTailscaleDeviceOnline(device, now: now, recentThreshold: recentThreshold)) {
      continue;
    }

    final ip = device.tailscaleIpv4;
    if (ip == null || normalizedLocalIps.contains(ip) || !seenIps.add(ip)) {
      continue;
    }

    candidates.add(TailscalePeerCandidate(ip: ip, device: device));
  }

  return candidates;
}

/// Exception thrown when querying the Tailscale Devices API fails.
class TailscaleApiException implements Exception {
  final String message;
  final int? statusCode;

  const TailscaleApiException(this.message, {this.statusCode});

  @override
  String toString() => message;
}

/// Client for fetching online devices from the Tailscale REST API v2.
class TailscaleApiClient {
  static const String defaultHost = 'api.tailscale.com';
  static const Duration defaultTimeout = Duration(seconds: 10);

  final TailscaleAuthClient _authClient;
  final TailscaleHttpTransport _transport;
  final String _host;
  final Duration _timeout;

  TailscaleApiClient({
    required TailscaleAuthClient authClient,
    required TailscaleHttpTransport transport,
    String host = defaultHost,
    Duration timeout = defaultTimeout,
  }) : _authClient = authClient,
       _transport = transport,
       _host = host,
       _timeout = timeout;

  /// Fetches all devices visible in the tailnet configured by [credentials].
  ///
  /// Retries once with a refreshed OAuth token if the API responds with HTTP 401.
  Future<List<TailscaleDevice>> fetchDevices(TailscaleCredentials credentials) async {
    var token = await _authClient.getAccessToken(credentials);
    var response = await _getDevices(credentials, token);

    if (response.statusCode == HttpStatus.unauthorized) {
      _authClient.invalidateCache();
      token = await _authClient.getAccessToken(credentials, forceRefresh: true);
      response = await _getDevices(credentials, token);
    }

    if (response.statusCode != HttpStatus.ok) {
      final detail = _extractErrorMessage(response.body, credentials: credentials, token: token);
      _logger.warning('Tailscale devices endpoint returned HTTP ${response.statusCode}.');
      throw TailscaleApiException(
        detail != null ? 'Tailscale API error (HTTP ${response.statusCode}): $detail' : 'Tailscale API error (HTTP ${response.statusCode}).',
        statusCode: response.statusCode,
      );
    }

    final Object? decoded;
    try {
      decoded = jsonDecode(response.body);
    } catch (_) {
      throw const TailscaleApiException('Invalid JSON response from Tailscale devices endpoint.');
    }

    if (decoded is! Map<String, dynamic> || decoded['devices'] is! List) {
      throw const TailscaleApiException('Unexpected response format from Tailscale devices endpoint.');
    }

    final rawDevices = decoded['devices'] as List;
    return [
      for (final entry in rawDevices)
        if (entry is Map<String, dynamic>) TailscaleDevice.fromJson(entry),
    ];
  }

  /// Fetches and filters online Tailscale peers excluding [localIps].
  Future<List<TailscalePeerCandidate>> fetchOnlinePeers(
    TailscaleCredentials credentials, {
    Set<String> localIps = const {},
    DateTime? now,
  }) async {
    final devices = await fetchDevices(credentials);
    return filterTailscaleDevices(
      devices,
      localIps: localIps,
      now: now,
    );
  }

  Future<TailscaleHttpResponse> _getDevices(TailscaleCredentials credentials, String token) async {
    final encodedTailnet = Uri.encodeComponent(credentials.effectiveTailnet);
    final uri = Uri.https(_host, '/api/v2/tailnet/$encodedTailnet/devices');
    try {
      return await _transport.get(
        uri,
        headers: {
          HttpHeaders.authorizationHeader: 'Bearer $token',
        },
        timeout: _timeout,
      );
    } on TimeoutException {
      _logger.warning('Tailscale devices request timed out.');
      throw const TailscaleApiException('Tailscale devices request timed out.');
    } catch (e) {
      final sanitized = sanitizeTailscaleSecret(
        e.toString(),
        secret: credentials.clientSecret,
        token: token,
      );
      _logger.warning('Tailscale devices request failed: $sanitized');
      throw TailscaleApiException('Tailscale devices request failed: $sanitized');
    }
  }

  static String? _extractErrorMessage(
    String body, {
    required TailscaleCredentials credentials,
    required String token,
  }) {
    try {
      final decoded = jsonDecode(body);
      if (decoded is Map<String, dynamic>) {
        final raw = decoded['message'] ?? decoded['error'];
        if (raw is String && raw.trim().isNotEmpty) {
          return sanitizeTailscaleSecret(
            raw.trim(),
            secret: credentials.clientSecret,
            token: token,
          );
        }
      }
    } catch (_) {
      // Ignore unparsable error bodies.
    }
    return null;
  }
}
