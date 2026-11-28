# rtc_tracker_sdk

Flutter SDK for the RTC Tracker service. The app provides a project API key and the SDK handles:

1. `POST /api/token` with `Authorization: Bearer <project key>`.
2. Connecting to LiveKit with the returned token.
3. Publishing camera/microphone.
4. Rendering local and remote participants.

Billing is **project-wide participant-minutes**, not rooms. One user for 3 minutes = 3 minutes used; two users for 3 minutes each = 6 minutes used. Rooms are unlimited while the budget remains.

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
  apiBase: 'https://174-138-29-150.sslip.io/api',
  livekitUrl: 'wss://livekit.174-138-29-150.sslip.io',
  projectKey: 'rtc_project_...',
);

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  runApp(MaterialApp(
    home: RtcCallPage(
      config: config,
      roomName: 'demo-room',
      displayName: 'Alice',
    ),
  ));
}
```

The page requests camera/microphone permission, gets a token, joins the room, and shows controls to mute/unmute and leave.

## Low-level API

If you want your own UI:

```dart
final client = RtcClient(config);

final result = await client.requestToken(RtcTokenRequest(
  roomName: 'demo-room',
  participantName: 'Alice',
  participantIdentity: 'user-42',
  role: 'host',
));

print(result.token);
print(result.minuteBudget);
print(result.minutesLeft);

final session = await client.connect(
  roomName: 'demo-room',
  participantName: 'Alice',
);

// session.room, session.listener, session.tokenResult
await session.close();
client.close();
```

`requestToken` uses only the project key in the `Authorization` header. The tracker's origin guard prevents public browser clients from calling `/api/token` directly with a project key; use a trusted backend for public web apps.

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

A project key embedded in a mobile/desktop binary can be extracted. For production customer-facing apps, fetch the key from the customer's own backend at runtime and pass it to `RtcConfiguration`. Hardcoding is acceptable only for trusted first-party test apps.

## Tests

```bash
flutter pub get
flutter analyze
flutter test
```
