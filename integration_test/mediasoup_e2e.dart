// Headless-Chrome E2E: the public backend decides the plane from expectedSize.
// The workflow creates an ephemeral project and passes its key via dart-define.
//
//   flutter drive \
//     --target=integration_test/mediasoup_e2e.dart \
//     -d chrome \
//     --web-browser-flag=--use-fake-device-for-media-stream \
//     --web-browser-flag=--use-fake-ui-for-media-stream \
//     --dart-define=RTC_API_BASE=https://primertc.io/api \
//     --dart-define=RTC_LIVEKIT_URL=wss://livekit.primertc.io \
//     --dart-define=RTC_PROJECT_KEY=... \
//     --dart-define=RTC_ROOM=e2e-<run-id>

import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:rtc_tracker_sdk/rtc_tracker_sdk.dart';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('connect() routes a large room to the mediasoup plane', (tester) async {
    final apiBase = const String.fromEnvironment('RTC_API_BASE');
    final livekitUrl = const String.fromEnvironment('RTC_LIVEKIT_URL');
    final projectKey = const String.fromEnvironment('RTC_PROJECT_KEY');
    final room = const String.fromEnvironment('RTC_ROOM', defaultValue: 'sdk-e2e');

    assert(apiBase.isNotEmpty, 'RTC_API_BASE dart-define required');
    assert(projectKey.isNotEmpty, 'RTC_PROJECT_KEY dart-define required');

    final client = RtcClient(
      RtcConfiguration(
        apiBase: apiBase,
        livekitUrl: livekitUrl,
        projectKey: projectKey,
      ),
    );

    late RtcCallSession session;
    try {
      session = await client.connect(
        roomName: room,
        participantName: 'sdk-e2e',
        expectedSize: 60,
        requestPermissions: false,
      );

      // The backend is the single source of truth for plane selection.
      expect(session.plane, 'mediasoup');
      expect(session.mediasoup, isNotNull);
      expect(session.roomName, room);

      // Allow the signalling handshake and fake tracks to settle.
      await tester.pump(const Duration(seconds: 2));
    } finally {
      client.close();
    }
  });
}
