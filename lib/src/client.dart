import 'dart:async';
import 'dart:convert';
import 'dart:ui' show VoidCallback;

import 'package:http/http.dart' as http;
import 'package:livekit_client/livekit_client.dart';
import 'package:permission_handler/permission_handler.dart';

import 'config.dart';
import 'mediasoup_session.dart';
import 'models.dart';

/// A connection that may be backed by either media plane.
class RtcCallSession {
  RtcCallSession._({this.livekit, this.mediasoup});

  factory RtcCallSession.fromLiveKit(RtcSession session) =>
      RtcCallSession._(livekit: session);
  factory RtcCallSession.fromMediasoup(RtcMediasoupSession session) =>
      RtcCallSession._(mediasoup: session);

  final RtcSession? livekit;
  final RtcMediasoupSession? mediasoup;

  String get plane => mediasoup != null ? 'mediasoup' : 'livekit';
  String get roomName => livekit?.room.name ?? mediasoup?.roomId ?? '';

  void addListener(VoidCallback listener) {
    final lk = livekit;
    if (lk != null) {
      lk.room.addListener(listener);
      return;
    }
    mediasoup?.revision.addListener(listener);
  }

  void removeListener(VoidCallback listener) {
    final lk = livekit;
    if (lk != null) {
      lk.room.removeListener(listener);
      return;
    }
    mediasoup?.revision.removeListener(listener);
  }

  Future<void> close() async {
    final lk = livekit;
    if (lk != null) {
      await lk.close();
      return;
    }
    await mediasoup?.close();
  }
}

/// Calls your authenticated application backend for a short-lived RTC token.
/// The backend must authorize the room, identity and role before minting it.
typedef RtcTokenProvider = Future<RtcTokenResult> Function(
  RtcTokenRequest request,
);

/// An active LiveKit room session created by [RtcClient.connect].
class RtcSession {
  RtcSession({
    required this.room,
    required this.listener,
    required this.tokenResult,
  });

  final Room room;
  final EventsListener<RoomEvent> listener;
  final RtcTokenResult tokenResult;

  Future<void>? _closing;

  Future<void> close() => _closing ??= _close();

  Future<void> _close() async {
    try {
      await listener.dispose();
    } finally {
      try {
        await room.disconnect();
      } finally {
        await room.dispose();
      }
    }
  }
}

/// Main entry point for requesting tokens and joining rooms.
class RtcClient {
  RtcClient(
    this.config, {
    http.Client? httpClient,
    this.tokenProvider,
    this.roomOptions = const RoomOptions(adaptiveStream: true, dynacast: true),
    this.connectOptions = const ConnectOptions(autoSubscribe: true),
  }) : _http = httpClient ?? http.Client();

  final RtcConfiguration config;
  final http.Client _http;
  final RtcTokenProvider? tokenProvider;
  final RoomOptions roomOptions;
  final ConnectOptions connectOptions;

  /// Calls the application's token provider. Project-key authentication is
  /// retained for trusted test tools; production apps should use a provider.
  Future<RtcTokenResult> requestToken(RtcTokenRequest request) async {
    final provider = tokenProvider;
    if (provider != null) {
      final result = await provider(request);
      if (!result.success || result.token.isEmpty) {
        throw const RtcSdkException('Token provider returned no valid token.');
      }
      return result;
    }
    final projectKey = config.projectKey;
    if (projectKey == null) {
      throw const RtcSdkException(
        'Configure a tokenProvider that calls your application backend.',
      );
    }
    final response = await _http.post(
      config.tokenEndpoint,
      headers: <String, String>{
        'Content-Type': 'application/json',
        'Authorization': 'Bearer $projectKey',
      },
      body: jsonEncode(request.toJson()),
    );

    final body = response.body;
    final int status = response.statusCode;
    if (status < 200 || status >= 300) {
      String message = body;
      try {
        final decoded = jsonDecode(body);
        if (decoded is Map<String, dynamic>) {
          message = decoded['error']?.toString() ?? body;
        }
      } catch (_) {
        // Keep the raw body as the error message.
      }
      throw RtcApiException(status, message);
    }

    final decoded = jsonDecode(body);
    if (decoded is! Map<String, dynamic>) {
      throw const RtcSdkException('Token API returned an invalid response.');
    }
    return RtcTokenResult.fromJson(decoded);
  }

  /// Requests a token, connects to LiveKit, and publishes local media.
  Future<RtcSession> _connectLiveKit({
    required String roomName,
    required String participantName,
    String? participantIdentity,
    String role = 'host',
    String roomType = 'default',
    bool publishCamera = true,
    bool publishMicrophone = true,
    bool requestPermissions = true,
  }) async {
    final request = RtcTokenRequest(
      roomName: roomName,
      participantName: participantName,
      participantIdentity: participantIdentity,
      role: role,
      roomType: roomType,
    );

    if (requestPermissions && (publishCamera || publishMicrophone)) {
      final permissions = <Permission>[];
      if (publishMicrophone) permissions.add(Permission.microphone);
      if (publishCamera) permissions.add(Permission.camera);
      final statuses = await permissions.request();
      if (publishMicrophone && !statuses[Permission.microphone]!.isGranted) {
        throw const RtcPermissionException(
          'Microphone permission is required.',
        );
      }
      if (publishCamera && !statuses[Permission.camera]!.isGranted) {
        throw const RtcPermissionException('Camera permission is required.');
      }
    }

    final tokenResult = await requestToken(request);
    final room = Room(roomOptions: roomOptions);
    final listener = room.createListener();

    try {
      await room.connect(
        config.livekitUrl.toString(),
        tokenResult.token,
        connectOptions: connectOptions,
      );

      final local = room.localParticipant;
      if (local == null) {
        throw const RtcSdkException('No local participant after connecting.');
      }
      if (publishMicrophone) {
        final audio = await LocalAudioTrack.create(
          roomOptions.defaultAudioCaptureOptions,
        );
        await local.publishAudioTrack(audio);
      }
      if (publishCamera) {
        final video = await LocalVideoTrack.createCameraTrack(
          roomOptions.defaultCameraCaptureOptions,
        );
        await local.publishVideoTrack(video);
      }
    } catch (error) {
      try {
        await RtcSession(
          room: room,
          listener: listener,
          tokenResult: tokenResult,
        ).close();
      } catch (_) {
        // Preserve the original connection or publishing error.
      }
      rethrow;
    }

    return RtcSession(room: room, listener: listener, tokenResult: tokenResult);
  }

  /// Connects to a room. The backend selects the media plane automatically.
  ///
  /// The backend decides the media plane from [expectedSize]. LiveKit rooms
  /// keep the existing token/budget flow; mediasoup rooms use Dart WebRTC
  /// directly. Falls back to LiveKit if `/api/media/join` is unavailable.
  Future<RtcCallSession> connect({
    required String roomName,
    required String participantName,
    required int expectedSize,
    String? participantIdentity,
    String role = 'host',
    String roomType = 'default',
    bool publishCamera = true,
    bool publishMicrophone = true,
    bool requestPermissions = true,
  }) async {
    if (requestPermissions && (publishCamera || publishMicrophone)) {
      final permissions = <Permission>[];
      if (publishMicrophone) permissions.add(Permission.microphone);
      if (publishCamera) permissions.add(Permission.camera);
      final statuses = await permissions.request();
      if (publishMicrophone && !statuses[Permission.microphone]!.isGranted) {
        throw const RtcPermissionException('Microphone permission is required.');
      }
      if (publishCamera && !statuses[Permission.camera]!.isGranted) {
        throw const RtcPermissionException('Camera permission is required.');
      }
    }

    Map<String, dynamic>? decision;
    try {
      final headers = <String, String>{'Content-Type': 'application/json'};
      final key = config.projectKey;
      if (key != null) headers['Authorization'] = 'Bearer $key';
      final response = await _http.post(
        Uri.parse('${config.apiBase}/media/join'),
        headers: headers,
        body: jsonEncode(<String, dynamic>{
          'roomName': roomName,
          'participantName': participantName,
          'expectedSize': expectedSize,
        }),
      );
      if (response.statusCode >= 200 && response.statusCode < 300) {
        final decoded = jsonDecode(response.body);
        if (decoded is Map<String, dynamic>) decision = decoded;
      }
    } catch (_) {
      // Older backends have no routing endpoint; stay on LiveKit.
    }

    if (decision != null && decision['plane'] == 'mediasoup') {
      final signalUrl = decision['signalUrl']?.toString();
      if (signalUrl == null || signalUrl.isEmpty) {
        throw const RtcSdkException('mediasoup join response has no signalUrl.');
      }
      final ms = await RtcMediasoupSession.connect(
        signalUrl: signalUrl,
        roomId: decision['roomId']?.toString() ?? roomName,
        displayName: decision['displayName']?.toString() ?? participantName,
        publishAudio: publishMicrophone,
        publishVideo: publishCamera,
      );
      return RtcCallSession.fromMediasoup(ms);
    }

    final session = await _connectLiveKit(
      roomName: roomName,
      participantName: participantName,
      participantIdentity: participantIdentity,
      role: role,
      roomType: roomType,
      publishCamera: publishCamera,
      publishMicrophone: publishMicrophone,
      requestPermissions: false,
    );
    return RtcCallSession.fromLiveKit(session);
  }

  /// Closes the underlying HTTP client. Call when the SDK client is no longer
  /// needed.
  void close() => _http.close();
}
