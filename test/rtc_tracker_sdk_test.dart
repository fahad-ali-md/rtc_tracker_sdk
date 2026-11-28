import 'package:flutter_test/flutter_test.dart';
import 'package:rtc_tracker_sdk/rtc_tracker_sdk.dart';

void main() {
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
