import 'dart:async';
import 'dart:convert';

import 'package:http/http.dart' as http;
import 'package:livekit_client/livekit_client.dart';
import 'package:permission_handler/permission_handler.dart';

import 'config.dart';
import 'models.dart';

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
  Future<RtcSession> connect({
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

  /// Closes the underlying HTTP client. Call when the SDK client is no longer
  /// needed.
  void close() => _http.close();
}
