import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:rtc_tracker_sdk/rtc_tracker_sdk.dart';

void main() {
  final request = RtcTokenRequest(roomName: 'demo', participantName: 'Alice');
  final tokenJson = <String, dynamic>{
    'success': true,
    'token': 'short-lived-jwt',
  };
  RtcConfiguration config({String? key}) => RtcConfiguration(
    apiBase: 'https://tracker.example/api',
    livekitUrl: 'wss://media.example',
    projectKey: key,
  );

  test(
    'production token provider runs without a project key or tracker request',
    () async {
      final client = RtcClient(
        config(),
        httpClient: MockClient(
          (_) async => throw StateError('Unexpected tracker request'),
        ),
        tokenProvider: (received) async {
          expect(identical(received, request), isTrue);
          return RtcTokenResult.fromJson(tokenJson);
        },
      );
      addTearDown(client.close);
      expect((await client.requestToken(request)).token, 'short-lived-jwt');
    },
  );

  test('provider authorization failures propagate without using project credentials', () async {
    final client = RtcClient(
      config(key: 'rtc_project_private'),
      httpClient: MockClient(
        (_) async => throw StateError('Unexpected fallback'),
      ),
      tokenProvider: (_) async =>
          throw const RtcApiException(403, 'Room access denied'),
    );
    addTearDown(client.close);
    await expectLater(
      client.requestToken(request),
      throwsA(isA<RtcApiException>()),
    );
  });

  test('missing provider and key fail before any network request', () async {
    final client = RtcClient(
      config(),
      httpClient: MockClient(
        (_) async => throw StateError('Unexpected network request'),
      ),
    );
    addTearDown(client.close);
    await expectLater(
      client.requestToken(request),
      throwsA(isA<RtcSdkException>()),
    );
  });

  test('trusted legacy token requests retain Bearer authentication and budget errors', () async {
    final client = RtcClient(
      config(key: 'rtc_project_private'),
      httpClient: MockClient((received) async {
        expect(received.headers['Authorization'], 'Bearer rtc_project_private');
        expect(jsonDecode(received.body)['roomName'], 'demo');
        return http.Response(jsonEncode({'error': 'Budget exhausted'}), 401);
      }),
    );
    addTearDown(client.close);
    await expectLater(
      client.requestToken(request),
      throwsA(
        isA<RtcApiException>()
            .having((e) => e.statusCode, 'status', 401)
            .having((e) => e.message, 'message', 'Budget exhausted'),
      ),
    );
  });

  test('configuration text never exposes project credentials', () {
    expect(
      config(key: 'rtc_project_private').toString(),
      isNot(contains('rtc_project_')),
    );
  });

  test('builds a normalized token endpoint', () {
    final config = RtcConfiguration(
      apiBase: 'https://example.com/api///',
      livekitUrl: 'wss://livekit.example.com',
      projectKey: 'rtc_project_test_key_1234567890',
    );

    expect(config.tokenEndpoint.toString(), 'https://example.com/api/token');
    expect(config.livekitUrl.toString(), 'wss://livekit.example.com');
  });

  test('rejects invalid configuration', () {
    expect(
      () => RtcConfiguration(
        apiBase: 'ftp://example.com/api',
        livekitUrl: 'wss://livekit.example.com',
        projectKey: 'rtc_project_test',
      ),
      throwsArgumentError,
    );

    expect(
      () => RtcConfiguration(
        apiBase: 'https://example.com/api',
        livekitUrl: 'https://livekit.example.com',
        projectKey: 'rtc_project_test',
      ),
      throwsArgumentError,
    );

    expect(
      () => RtcConfiguration(
        apiBase: 'https://example.com/api',
        livekitUrl: 'wss://livekit.example.com',
        projectKey: 'not-a-project-key',
      ),
      throwsArgumentError,
    );
  });

  test('serializes a token request', () {
    final request = RtcTokenRequest(
      roomName: 'demo-room',
      participantName: 'Alice',
      participantIdentity: 'alice-1',
      role: 'host',
      roomType: 'default',
    );

    expect(request.toJson(), <String, dynamic>{
      'roomName': 'demo-room',
      'participantName': 'Alice',
      'participantIdentity': 'alice-1',
      'role': 'host',
      'roomType': 'default',
    });
  });

  test('parses token response including budget fields', () {
    final result = RtcTokenResult.fromJson(<String, dynamic>{
      'success': true,
      'token': 'jwt',
      'room': 'demo-room',
      'livekitRoom': 'project_abc_demo-room',
      'projectId': 'abc',
      'participant': 'Alice',
      'participantIdentity': 'alice-1',
      'role': 'host',
      'roomType': 'default',
      'minuteBudget': 10,
      'usedMinutes': 3.5,
    });

    expect(result.success, isTrue);
    expect(result.token, 'jwt');
    expect(result.minuteBudget, 10);
    expect(result.usedMinutes, 3.5);
    expect(result.minutesLeft, 6.5);
  });

  test('throws a readable exception for API errors', () {
    expect(
      () => RtcTokenResult.fromJson(<String, dynamic>{
        'success': false,
        'error': 'Invalid, expired, revoked, or disabled project credential',
      }),
      throwsA(
        isA<RtcSdkException>().having(
          (error) => error.message,
          'message',
          contains('disabled project credential'),
        ),
      ),
    );
  });
}
