import 'dart:convert';

/// Base exception for the RTC Tracker SDK.
class RtcSdkException implements Exception {
  const RtcSdkException(this.message);

  final String message;

  @override
  String toString() => 'RtcSdkException: $message';
}

/// A non-2xx or unsuccessful response from the token API.
class RtcApiException extends RtcSdkException {
  const RtcApiException(this.statusCode, String message) : super(message);

  final int statusCode;

  @override
  String toString() => 'RtcApiException($statusCode): $message';
}

/// Camera/microphone permission was denied.
class RtcPermissionException extends RtcSdkException {
  const RtcPermissionException(String message) : super(message);

  @override
  String toString() => 'RtcPermissionException: $message';
}

/// Parameters for one token request.
class RtcTokenRequest {
  RtcTokenRequest({
    required this.roomName,
    required this.participantName,
    String? participantIdentity,
    this.role = 'host',
    this.roomType = 'default',
  })  : participantIdentity = participantIdentity ??
            'flutter-${DateTime.now().microsecondsSinceEpoch}' {
    if (roomName.trim().isEmpty) {
      throw const RtcSdkException('roomName cannot be empty.');
    }
    if (!RegExp(r'^[A-Za-z0-9_-]+$').hasMatch(roomName.trim())) {
      throw const RtcSdkException(
        'roomName may contain only letters, numbers, hyphen and underscore.',
      );
    }
    if (participantName.trim().isEmpty) {
      throw const RtcSdkException('participantName cannot be empty.');
    }
  }

  final String roomName;
  final String participantName;
  final String participantIdentity;
  final String role;
  final String roomType;

  Map<String, dynamic> toJson() => <String, dynamic>{
        'roomName': roomName.trim(),
        'participantName': participantName.trim(),
        'participantIdentity': participantIdentity,
        'role': role,
        'roomType': roomType,
      };

  @override
  String toString() => jsonEncode(toJson());
}

/// Parsed token response from the tracker.
class RtcTokenResult {
  const RtcTokenResult({
    required this.success,
    required this.token,
    required this.room,
    required this.livekitRoom,
    required this.projectId,
    required this.participant,
    required this.participantIdentity,
    required this.role,
    required this.roomType,
    required this.minuteBudget,
    required this.usedMinutes,
  });

  final bool success;
  final String token;
  final String room;
  final String livekitRoom;
  final String projectId;
  final String participant;
  final String participantIdentity;
  final String role;
  final String roomType;
  final int minuteBudget;
  final double usedMinutes;

  /// Minutes left in the project budget at token issue time.
  ///
  /// Returns null when the project is unlimited (budget 0).
  double? get minutesLeft {
    if (minuteBudget <= 0) return null;
    final left = minuteBudget - usedMinutes;
    return left > 0 ? left : 0;
  }

  factory RtcTokenResult.fromJson(Map<String, dynamic> json) {
    final success = json['success'] is bool ? json['success'] as bool : false;
    final error = json['error']?.toString() ?? '';
    final token = json['token']?.toString() ?? '';

    if (!success || token.isEmpty) {
      throw RtcSdkException(
        error.isEmpty ? 'Token API returned no token.' : error,
      );
    }

    return RtcTokenResult(
      success: success,
      token: token,
      room: json['room']?.toString() ?? '',
      livekitRoom: json['livekitRoom']?.toString() ?? '',
      projectId: json['projectId']?.toString() ?? '',
      participant: json['participant']?.toString() ?? '',
      participantIdentity: json['participantIdentity']?.toString() ?? '',
      role: json['role']?.toString() ?? '',
      roomType: json['roomType']?.toString() ?? '',
      minuteBudget: _asInt(json['minuteBudget']),
      usedMinutes: _asDouble(json['usedMinutes']),
    );
  }

  static int _asInt(Object? value) {
    if (value is int) return value;
    if (value is num) return value.toInt();
    return int.tryParse(value?.toString() ?? '') ?? 0;
  }

  static double _asDouble(Object? value) {
    if (value is num) return value.toDouble();
    return double.tryParse(value?.toString() ?? '') ?? 0;
  }
}
