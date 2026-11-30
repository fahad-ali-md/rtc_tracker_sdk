import 'package:flutter/material.dart';
import 'package:rtc_tracker_sdk/rtc_tracker_sdk.dart';

// Obtain a short-lived token from your authenticated application backend.
// Inject its implementation into ExampleApp; never embed a project API key.

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  runApp(const ExampleApp());
}

class ExampleApp extends StatelessWidget {
  const ExampleApp({this.tokenProvider, super.key});

  final RtcTokenProvider? tokenProvider;

  @override
  Widget build(BuildContext context) {
    final config = RtcConfiguration(
      apiBase: 'https://primertc.io/api',
      livekitUrl: 'wss://livekit.primertc.io',
    );

    return MaterialApp(
      title: 'RTC SDK example',
      theme: ThemeData.dark(useMaterial3: true),
      home: Builder(
        builder: (context) => Scaffold(
          appBar: AppBar(title: const Text('RTC SDK example')),
          body: Center(
            child: FilledButton(
              onPressed: () {
                if (tokenProvider == null) {
                  ScaffoldMessenger.of(context).showSnackBar(
                    const SnackBar(
                      content: Text(
                        'Connect your application token provider first.',
                      ),
                    ),
                  );
                  return;
                }
                Navigator.of(context).push(
                  MaterialPageRoute<void>(
                    builder: (_) => RtcCallPage(
                      config: config,
                      tokenProvider: tokenProvider,
                      roomName: 'demo-room',
                      displayName: 'Flutter User',
                    ),
                  ),
                );
              },
              child: const Text('Join demo room'),
            ),
          ),
        ),
      ),
    );
  }
}
