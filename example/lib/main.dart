import 'package:flutter/material.dart';
import 'package:rtc_tracker_sdk/rtc_tracker_sdk.dart';

// Replace this with a key issued by your backend in production.
const String projectKey = 'rtc_project_your_key_here';

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  runApp(const ExampleApp());
}

class ExampleApp extends StatelessWidget {
  const ExampleApp({super.key});

  @override
  Widget build(BuildContext context) {
    final config = RtcConfiguration(
      apiBase: 'https://174-138-29-150.sslip.io/api',
      livekitUrl: 'wss://livekit.174-138-29-150.sslip.io',
      projectKey: projectKey,
    );

    return MaterialApp(
      title: 'RTC SDK example',
      theme: ThemeData.dark(useMaterial3: true),
      home: RtcCallPage(
        config: config,
        roomName: 'demo-room',
        displayName: 'Flutter User',
      ),
    );
  }
}
