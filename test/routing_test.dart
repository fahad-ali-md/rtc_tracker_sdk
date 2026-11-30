import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:rtc_tracker_sdk/rtc_tracker_sdk.dart';

void main() {
  RtcConfiguration config() => RtcConfiguration(
    apiBase: 'https://tracker.example/api',
    livekitUrl: 'wss://media.example',
  );
  for (final status in [401, 404, 429, 503]) {
    test(
      'routing HTTP $status propagates without a LiveKit fallback',
      () async {
        var tokens = 0;
        var joins = 0;
        final client = RtcClient(
          config(),
          tokenProvider: (_) async {
            tokens++;
            return RtcTokenResult.fromJson({'success': true, 'token': 'scoped-join-token'});
          },
          httpClient: MockClient((request) async {
            joins++;
            expect(request.url.path, '/api/media/join');
            expect(
              request.headers['Authorization'],
              'Bearer scoped-join-token',
            );
            expect(jsonDecode(request.body)['expectedSize'], 100);
            return http.Response('{}', status);
          }),
        );
        addTearDown(client.close);
        await expectLater(
          client.connect(
            roomName: 'room',
            participantName: 'Alice',
            expectedSize: 100,
            requestPermissions: false,
            publishCamera: false,
            publishMicrophone: false,
          ),
          throwsA(isA<RtcApiException>()),
        );
        expect(tokens, 1);
        expect(joins, 1);
      },
    );
  }
  test('transport errors propagate without selecting another plane', () async {
    final client = RtcClient(
      config(),
      tokenProvider: (_) async => RtcTokenResult.fromJson({'success': true, 'token': 'jwt'}),
      httpClient: MockClient(
        (_) async => throw http.ClientException('offline'),
      ),
    );
    addTearDown(client.close);
    await expectLater(
      client.connect(
        roomName: 'room',
        participantName: 'Alice',
        expectedSize: 100,
        requestPermissions: false,
        publishCamera: false,
        publishMicrophone: false,
      ),
      throwsA(isA<http.ClientException>()),
    );
  });
  test('invalid plane never falls back', () async {
    final client = RtcClient(
      config(),
      tokenProvider: (_) async => RtcTokenResult.fromJson({'success': true, 'token': 'jwt'}),
      httpClient: MockClient(
        (_) async => http.Response('{"success":true,"plane":"unknown"}', 200),
      ),
    );
    addTearDown(client.close);
    await expectLater(
      client.connect(
        roomName: 'room',
        participantName: 'Alice',
        expectedSize: 100,
        requestPermissions: false,
        publishCamera: false,
        publishMicrophone: false,
      ),
      throwsA(isA<RtcSdkException>()),
    );
  });
  test(
    'signalling cannot redirect the scoped ticket to a different origin',
    () async {
      final client = RtcClient(
        config(),
        tokenProvider: (_) async => RtcTokenResult.fromJson({'success': true, 'token': 'jwt'}),
        httpClient: MockClient(
          (_) async => http.Response(
            jsonEncode({
              'success': true,
              'plane': 'mediasoup',
              'signalUrl': 'wss://untrusted.example/api/media/ws?ticket=secret',
            }),
            200,
          ),
        ),
      );
      addTearDown(client.close);
      await expectLater(
        client.connect(
          roomName: 'room',
          participantName: 'Alice',
          expectedSize: 100,
          requestPermissions: false,
          publishCamera: false,
          publishMicrophone: false,
        ),
        throwsA(isA<RtcSdkException>()),
      );
    },
  );
}
