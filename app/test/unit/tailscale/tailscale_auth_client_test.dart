import 'dart:async';
import 'dart:convert';
import 'dart:math';

import 'package:localsend_app/tailscale/tailscale_auth_client.dart';
import 'package:localsend_app/tailscale/tailscale_settings_provider.dart';
import 'package:test/test.dart';

class _FakeHttpTransport implements TailscaleHttpTransport {
  final Future<TailscaleHttpResponse> Function(
    Uri uri,
    Map<String, String> fields,
    Map<String, String>? headers,
    Duration timeout,
  )
  onPostForm;

  int postCallCount = 0;

  _FakeHttpTransport({required this.onPostForm});

  @override
  Future<TailscaleHttpResponse> postForm(
    Uri uri, {
    required Map<String, String> fields,
    Map<String, String>? headers,
    required Duration timeout,
  }) {
    postCallCount++;
    return onPostForm(uri, fields, headers, timeout);
  }

  @override
  Future<TailscaleHttpResponse> get(
    Uri uri, {
    Map<String, String>? headers,
    required Duration timeout,
  }) {
    throw UnimplementedError();
  }

  @override
  void close() {}
}

void main() {
  const credentials = TailscaleCredentials(
    tailnet: '',
    clientId: 'k12345CNTRL',
    clientSecret: 'tskey-client-super-secret-value',
  );

  group('TailscaleAuthClient', () {
    test('requests OAuth token with client_credentials and caches it in memory', () async {
      var now = DateTime.utc(2026, 1, 1, 12, 0, 0);
      Uri? capturedUri;
      Map<String, String>? capturedFields;

      final transport = _FakeHttpTransport(
        onPostForm: (uri, fields, headers, timeout) async {
          capturedUri = uri;
          capturedFields = Map<String, String>.from(fields);
          return TailscaleHttpResponse(
            statusCode: 200,
            body: jsonEncode({
              'access_token': 'token-1',
              'expires_in': 3600,
            }),
          );
        },
      );

      final authClient = TailscaleAuthClient(
        transport: transport,
        clock: () => now,
      );

      final firstToken = await authClient.getAccessToken(credentials);
      expect(firstToken, 'token-1');
      expect(transport.postCallCount, 1);
      expect(capturedUri, TailscaleAuthClient.defaultTokenEndpoint);
      expect(capturedFields, {
        'client_id': 'k12345CNTRL',
        'client_secret': 'tskey-client-super-secret-value',
        'grant_type': 'client_credentials',
      });

      // Advance 58 minutes: still outside the 60-second refresh buffer -> cache hit.
      now = now.add(const Duration(minutes: 58));
      final secondToken = await authClient.getAccessToken(credentials);
      expect(secondToken, 'token-1');
      expect(transport.postCallCount, 1);
    });

    test('automatically refreshes token when within 60 seconds of expiry', () async {
      var now = DateTime.utc(2026, 1, 1, 12, 0, 0);
      var counter = 0;

      final transport = _FakeHttpTransport(
        onPostForm: (uri, fields, headers, timeout) async {
          counter++;
          return TailscaleHttpResponse(
            statusCode: 200,
            body: jsonEncode({
              'access_token': 'token-$counter',
              'expires_in': 300,
            }),
          );
        },
      );

      final authClient = TailscaleAuthClient(
        transport: transport,
        clock: () => now,
      );

      expect(await authClient.getAccessToken(credentials), 'token-1');
      expect(transport.postCallCount, 1);

      // 239s elapsed (61s remaining): still valid.
      now = now.add(const Duration(seconds: 239));
      expect(await authClient.getAccessToken(credentials), 'token-1');
      expect(transport.postCallCount, 1);

      // 240s elapsed (60s remaining): enters refresh buffer -> refreshes automatically.
      now = now.add(const Duration(seconds: 1));
      expect(await authClient.getAccessToken(credentials), 'token-2');
      expect(transport.postCallCount, 2);

      // Past expiry -> refreshes again.
      now = now.add(const Duration(seconds: 301));
      expect(await authClient.getAccessToken(credentials), 'token-3');
      expect(transport.postCallCount, 3);
    });

    test('invalidates cached token when credentials change', () async {
      var counter = 0;
      final transport = _FakeHttpTransport(
        onPostForm: (uri, fields, headers, timeout) async {
          counter++;
          return TailscaleHttpResponse(
            statusCode: 200,
            body: jsonEncode({
              'access_token': 'token-$counter',
              'expires_in': 3600,
            }),
          );
        },
      );

      final authClient = TailscaleAuthClient(transport: transport);

      expect(await authClient.getAccessToken(credentials), 'token-1');
      expect(
        await authClient.getAccessToken(
          const TailscaleCredentials(
            tailnet: '',
            clientId: 'k12345CNTRL',
            clientSecret: 'tskey-client-different-secret',
          ),
        ),
        'token-2',
      );
      expect(transport.postCallCount, 2);
    });

    test('deduplicates concurrent token refreshes for identical credentials', () async {
      final completer = Completer<TailscaleHttpResponse>();
      final transport = _FakeHttpTransport(
        onPostForm: (uri, fields, headers, timeout) => completer.future,
      );

      final authClient = TailscaleAuthClient(transport: transport);

      final futureA = authClient.getAccessToken(credentials);
      final futureB = authClient.getAccessToken(credentials);

      completer.complete(
        TailscaleHttpResponse(
          statusCode: 200,
          body: jsonEncode({
            'access_token': 'shared-token',
            'expires_in': 3600,
          }),
        ),
      );

      final results = await Future.wait([futureA, futureB]);
      expect(results, ['shared-token', 'shared-token']);
      expect(transport.postCallCount, 1);
    });

    test('never leaks client_secret in error messages or toString()', () async {
      final transport = _FakeHttpTransport(
        onPostForm: (uri, fields, headers, timeout) async {
          throw Exception('request failed for ${fields['client_secret']}');
        },
      );

      final authClient = TailscaleAuthClient(transport: transport);

      expect(credentials.toString(), isNot(contains(credentials.clientSecret)));
      await expectLater(
        () => authClient.getAccessToken(credentials),
        throwsA(
          isA<TailscaleAuthException>().having(
            (e) => e.message,
            'message',
            isNot(contains(credentials.clientSecret)),
          ),
        ),
      );
    });
  });

  group('TailscaleSecretCodec & TailscaleSettingsState', () {
    test('encodes and decodes client_secret without storing plaintext', () {
      const secret = 'tskey-client-secret-123456';
      final keyMaterial = utf8.encode('test-device-key-material-32bytes');

      final encoded = TailscaleSecretCodec.encode(
        secret,
        keyMaterial: keyMaterial,
        random: Random(42),
      );

      expect(encoded, isNotEmpty);
      expect(encoded, isNot(contains(secret)));
      expect(TailscaleSecretCodec.decode(encoded, keyMaterial: keyMaterial), secret);
      expect(
        TailscaleSecretCodec.decode(encoded, keyMaterial: utf8.encode('wrong-key')),
        isEmpty,
      );
    });

    test('redacts clientSecret in TailscaleSettingsState.toString()', () {
      const state = TailscaleSettingsState(
        enabled: true,
        tailnet: 'example.ts.net',
        clientId: 'k12345CNTRL',
        clientSecret: 'tskey-client-do-not-log',
        loaded: true,
      );

      expect(state.toString(), isNot(contains('tskey-client-do-not-log')));
      expect(state.toString(), contains('<redacted>'));
    });
  });
}
