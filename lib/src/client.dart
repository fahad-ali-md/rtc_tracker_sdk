import 'dart:async';
import 'dart:convert';
import 'dart:ui' show VoidCallback;

import 'package:http/http.dart' as http;
import 'package:livekit_client/livekit_client.dart';
import 'package:permission_handler/permission_handler.dart';

import 'config.dart';
import 'diagnostics.dart';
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
  CallDiagnostics? _diagnostics;

  Future<void> close() => _closing ??= _close();

  Future<void> _close() async {
    _diagnostics?.close();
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
  Future<RtcTokenResult> requestToken(RtcTokenRequest request) =>
      _requestToken(request);

  Future<RtcTokenResult> _requestToken(
    RtcTokenRequest request, {
    int? expectedSize,
  }) async {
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
    final response = await _http
        .post(
          config.tokenEndpoint,
          headers: <String, String>{
            'Content-Type': 'application/json',
            'Authorization': 'Bearer $projectKey',
            if (expectedSize != null) 'X-RTC-Routing': '1',
            if (expectedSize != null) 'X-RTC-Expected-Size': '$expectedSize',
          },
          body: jsonEncode(request.toJson()),
        )
        .timeout(const Duration(seconds: 15));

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
    required RtcTokenResult issuedToken,
    required String participantName,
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
        throw const RtcPermissionException(
          'Microphone permission is required.',
        );
      }
      if (publishCamera && !statuses[Permission.camera]!.isGranted) {
        throw const RtcPermissionException('Camera permission is required.');
      }
    }

    final tokenResult = issuedToken;
    final room = Room(roomOptions: roomOptions);
    final listener = room.createListener();

    // Opening the camera is slow, so do it while the room connects. ignore()
    // keeps an early failure from going unhandled; the await below still throws.
    final Future<LocalVideoTrack?> camera = publishCamera
        ? LocalVideoTrack.createCameraTrack(
            roomOptions.defaultCameraCaptureOptions,
          )
        : Future<LocalVideoTrack?>.value();
    camera.ignore();
    LocalAudioTrack? audio;

    try {
      await room
          .connect(
            config.livekitUrl.toString(),
            tokenResult.token,
            connectOptions: connectOptions,
          )
          .timeout(const Duration(seconds: 15));

      final local = room.localParticipant;
      if (local == null) {
        throw const RtcSdkException('No local participant after connecting.');
      }
      if (publishMicrophone) {
        audio = await LocalAudioTrack.create(
          roomOptions.defaultAudioCaptureOptions,
        );
        await local.publishAudioTrack(audio);
      }
      final video = await camera;
      if (video != null) await local.publishVideoTrack(video);
    } catch (error) {
      // A track that never got published is not released by the room. Not
      // awaited: a camera that is still opening must not delay the error.
      camera.then((track) async => track?.stop()).ignore();
      audio?.stop().ignore();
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

    final session = RtcSession(
      room: room,
      listener: listener,
      tokenResult: tokenResult,
    );
    session._diagnostics = CallDiagnostics(
      room,
      Uri.parse('${config.apiBase}/diagnostics/quality'),
      tokenResult.token,
    )..start();
    return session;
  }

  /// Connects to a room. The backend selects the media plane automatically.
  ///
  /// The backend persists the first room assignment; [expectedSize] is only
  /// a placement hint for a new room. Routing failures propagate to the caller.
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
        throw const RtcPermissionException(
          'Microphone permission is required.',
        );
      }
      if (publishCamera && !statuses[Permission.camera]!.isGranted) {
        throw const RtcPermissionException('Camera permission is required.');
      }
    }

    // Request through the existing trusted provider first. Its signed token
    // defines the canonical project room; no project secret goes to /media/join.
    final issuedToken = await _requestToken(
      RtcTokenRequest(
        roomName: roomName,
        participantName: participantName,
        participantIdentity: participantIdentity,
        role: role,
        roomType: roomType,
      ),
      expectedSize: expectedSize,
    );
    final response = await _http
        .post(
          Uri.parse('${config.apiBase}/media/join'),
          headers: <String, String>{
            'Content-Type': 'application/json',
            'Authorization': 'Bearer ${issuedToken.token}',
          },
          body: jsonEncode(<String, dynamic>{
            'roomName': roomName,
            'participantName': participantName,
            'expectedSize': expectedSize,
          }),
        )
        .timeout(const Duration(seconds: 10));
    if (response.statusCode != 200) {
      throw RtcApiException(
        response.statusCode,
        'Room assignment unavailable.',
      );
    }
    final decoded = jsonDecode(response.body);
    if (decoded is! Map<String, dynamic> ||
        decoded['success'] != true ||
        !<String>['livekit', 'mediasoup'].contains(decoded['plane'])) {
      throw const RtcSdkException('Invalid room assignment response.');
    }
    final decision = decoded;

    if (decision['plane'] == 'mediasoup') {
      final signalUrl = decision['signalUrl']?.toString();
      if (signalUrl == null || signalUrl.isEmpty) {
        throw const RtcSdkException(
          'mediasoup join response has no signalUrl.',
        );
      }
      final ms = await RtcMediasoupSession.connect(
        signalUrl: _signalUri(signalUrl).toString(),
        roomId: decision['roomId']?.toString() ?? roomName,
        displayName: decision['displayName']?.toString() ?? participantName,
        publishAudio: publishMicrophone,
        publishVideo: publishCamera,
      );
      return RtcCallSession.fromMediasoup(ms);
    }

    final session = await _connectLiveKit(
      issuedToken: issuedToken,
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

  Uri _signalUri(String value) {
    final base = config.apiBase;
    final resolved = base.resolve(value);
    final uri = resolved.replace(
      scheme: resolved.scheme == 'https'
          ? 'wss'
          : resolved.scheme == 'http'
          ? 'ws'
          : resolved.scheme,
    );
    final expectedScheme = base.scheme == 'https' ? 'wss' : 'ws';
    if (uri.scheme != expectedScheme ||
        uri.host != base.host ||
        uri.port != base.replace(scheme: expectedScheme).port ||
        uri.userInfo.isNotEmpty) {
      throw const RtcSdkException('Untrusted media signalling origin.');
    }
    return uri;
  }

  /// Closes the underlying HTTP client. Call when the SDK client is no longer
  /// needed.
  void close() => _http.close();
}
