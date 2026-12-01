// Native Linux E2E: billed project rooms retain LiveKit placement.
// The workflow creates an ephemeral project and passes its key via dart-define.
//
//   flutter drive --driver=test_driver/integration_test.dart \
//     --target=integration_test/mediasoup_e2e.dart -d linux \
//     --dart-define=RTC_API_BASE=https://primertc.io/api \
//     --dart-define=RTC_LIVEKIT_URL=wss://livekit.primertc.io \
//     --dart-define=RTC_PROJECT_KEY=... \
//     --dart-define=RTC_ROOM=e2e-<run-id>

import 'dart:async';

import 'package:connectivity_plus_platform_interface/connectivity_plus_platform_interface.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:rtc_tracker_sdk/rtc_tracker_sdk.dart';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  // The GitHub Linux runner has no system NetworkManager daemon. Connectivity
  // is irrelevant to the routing assertion, while the native WebRTC plugin
  // remains registered and performs the real signalling connection.
  ConnectivityPlatform.instance = _ConnectedNetworkPlatform();

  testWidgets('project routing preserves billing regardless of expected size', (
    tester,
  ) async {
    final apiBase = const String.fromEnvironment('RTC_API_BASE');
    final livekitUrl = const String.fromEnvironment('RTC_LIVEKIT_URL');
    final projectKey = const String.fromEnvironment('RTC_PROJECT_KEY');
    final room = const String.fromEnvironment(
      'RTC_ROOM',
      defaultValue: 'sdk-e2e',
    );

    assert(apiBase.isNotEmpty, 'RTC_API_BASE dart-define required');
    assert(projectKey.isNotEmpty, 'RTC_PROJECT_KEY dart-define required');

    final client = RtcClient(
      RtcConfiguration(
        apiBase: apiBase,
        livekitUrl: livekitUrl,
        projectKey: projectKey,
      ),
    );

    RtcCallSession? session;
    try {
      session = await client.connect(
        roomName: room,
        participantName: 'sdk-e2e',
        expectedSize: 60,
        requestPermissions: false,
        publishCamera: false,
        publishMicrophone: false,
      );

      // The backend is the single source of truth for plane selection.
      expect(session.plane, 'livekit');
      expect(session.livekit, isNotNull);
      expect(session.roomName, endsWith(room));

      await tester.pump(const Duration(seconds: 2));
    } finally {
      await session?.close();
      client.close();
    }
  });
}

class _ConnectedNetworkPlatform extends ConnectivityPlatform {
  @override
  Future<List<ConnectivityResult>> checkConnectivity() async => [
    ConnectivityResult.wifi,
  ];

  @override
  Stream<List<ConnectivityResult>> get onConnectivityChanged =>
      Stream.value([ConnectivityResult.wifi]);
}
