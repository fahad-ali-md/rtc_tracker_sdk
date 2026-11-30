# rtc_tracker_sdk

Flutter SDK for the RTC Tracker service. A production app provides an authenticated token callback; the SDK handles:

1. Calling the application's backend for a short-lived RTC token.
2. Connecting to LiveKit with the returned token.
3. Publishing camera/microphone.
4. Rendering local and remote participants.

Billing is **project-wide active RTC time**. Two users connected together for 3 minutes use 3 project minutes. Concurrent rooms share the same timer, which pauses only when everyone disconnects. Rooms are unlimited while the budget remains.

## Install

This package is a standalone Flutter package and can be published independently.

From your own git repository:

```yaml
dependencies:
  rtc_tracker_sdk:
    git:
      url: https://github.com/fahad-ali-md/rtc_tracker_sdk.git
```

If you are developing inside the RTC Tracker monorepo, use a local path dependency:

```yaml
dependencies:
  rtc_tracker_sdk:
    path: ../backend_tracker/rtc_server_go/sdk/flutter/rtc_tracker_sdk
```

Then:

```bash
flutter pub get
```

## Publishing

Before publishing to pub.dev or your own git repository:

```bash
flutter pub get
flutter analyze
flutter test
flutter pub publish --dry-run
```

The example app under `example/` is optional and is not required by the package.

## Quick start

The simplest integration is the ready-made call page:

```dart
import 'package:flutter/material.dart';
import 'package:rtc_tracker_sdk/rtc_tracker_sdk.dart';

final config = RtcConfiguration(
  apiBase: 'https://primertc.io/api',
  livekitUrl: 'wss://livekit.primertc.io',
);

// Implement using your app's authenticated HTTP client. Your backend authorizes
// the user, room and role, then calls the tracker using its private project key.
Future<RtcTokenResult> issueToken(RtcTokenRequest request) async {
  final json = await authenticatedAppApi.requestRtcToken(request.toJson());
  return RtcTokenResult.fromJson(json);
}

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  runApp(MaterialApp(
    home: RtcCallPage(
      config: config,
      tokenProvider: issueToken,
      roomName: 'demo-room',
      displayName: 'Alice',
      expectedSize: 2, // above the backend threshold selects the large-room plane
    ),
  ));
}
```

The page requests camera/microphone permission, gets a token, joins the room, and shows controls to mute/unmute and leave.

## Low-level API

If you want your own UI:

```dart
final client = RtcClient(config, tokenProvider: issueToken);

final result = await client.requestToken(RtcTokenRequest(
  roomName: 'demo-room',
  participantName: 'Alice',
  participantIdentity: 'user-42',
  role: 'host',
));

print(result.minuteBudget);
print(result.minutesLeft);

final session = await client.connect(
  roomName: 'demo-room',
  participantName: 'Alice',
  expectedSize: 2,
);

// session.plane is 'livekit' or 'mediasoup'; session.roomName is set for both.
// For LiveKit rooms: session.livekit!.room / listener / tokenResult.
// For large rooms: session.mediasoup!.remoteTracks / localVideoTrack.
await session.close();
client.close();
```

`connect()` asks the backend `/media/join` endpoint which media plane to use.
Small rooms stay on LiveKit; rooms whose `expectedSize` exceeds the server
threshold are joined with the built-in WebRTC client. The decision is
server-side and clients cannot force it.

`authenticatedAppApi` above represents your own authenticated application client;
the SDK does not create a public token endpoint or decide who may join. Your
backend must derive identity and permissions from the authenticated session and
enforce project active-time budgets through the tracker. Never trust a
client-supplied host role without authorization.

The optional legacy `projectKey` configuration still sends `Authorization: Bearer`
to the tracker for trusted test tools. A token provider takes precedence, and a
provider failure never falls back to a project credential.

## Media efficiency and cleanup

Rooms enable `adaptiveStream` and `dynacast` by default. Visible renderer bounds
inform subscribed video quality; unused video layers can stop publishing. Audio
subscriptions are not automatically muted by this policy. Camera and microphone
publication remain explicit options; use `publishCamera: false` for audio rooms.
The call grid builds tiles lazily. Repeated `session.close()` calls share one
cleanup future. Custom `RoomOptions` and low-level `ConnectOptions` remain available.

## Platform setup

### Android

`android/app/src/main/AndroidManifest.xml`:

```xml
<uses-permission android:name="android.permission.INTERNET"/>
<uses-permission android:name="android.permission.CAMERA"/>
<uses-permission android:name="android.permission.RECORD_AUDIO"/>
<uses-permission android:name="android.permission.MODIFY_AUDIO_SETTINGS"/>
```

### iOS

Add `NSCameraUsageDescription` and `NSMicrophoneUsageDescription` to `ios/Runner/Info.plist`.

## Security note

A project key embedded in or delivered to a customer device can be extracted.
Keep it on your backend. Return only authorized, short-lived participant tokens
to the app, and do not log tokens. The example starts without requesting media
permissions and accepts an injected `RtcTokenProvider` before joining.

## Tests

```bash
flutter pub get
flutter analyze
flutter test
```
