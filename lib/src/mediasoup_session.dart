import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter_webrtc/flutter_webrtc.dart';

import 'mediasoup/signalling.dart';
import 'mediasoup/sdp.dart';

class MsRemoteTrack {
  MsRemoteTrack({
    required this.id,
    required this.kind,
    required this.track,
    required this.peerId,
    required this.peerName,
    this.stream,
  });

  final String id;
  final String kind;
  final MediaStreamTrack track;
  final String peerId;
  final String peerName;
  final MediaStream? stream;
}

class MsParticipant {
  MsParticipant({required this.id, required this.name});
  final String id;
  final String name;
  final List<MsRemoteTrack> tracks = <MsRemoteTrack>[];
}

/// A mediasoup-backed call session. Mirrors the subset of [RtcSession] that
/// the ready-made UI needs, without depending on LiveKit.
class RtcMediasoupSession {
  RtcMediasoupSession._({
    required this.signal,
    required this.roomId,
    required this.displayName,
    required this.rtpCapabilities,
  });

  final MsSignal signal;
  final String roomId;
  final String displayName;
  final Map<String, dynamic> rtpCapabilities;

  final ValueNotifier<int> revision = ValueNotifier<int>(0);
  final Map<String, MsParticipant> participants = <String, MsParticipant>{};
  final List<RTCPeerConnection> _peerConnections = <RTCPeerConnection>[];
  final Set<String> _consumers = <String>{};
  StreamSubscription<Map<String, dynamic>>? _noticeSubscription;

  MediaStream? _localStream;
  MediaStreamTrack? localAudioTrack;
  MediaStreamTrack? localVideoTrack;
  String? sendTransportId;
  String? recvTransportId;
  bool _closed = false;

  static Future<RtcMediasoupSession> connect({
    required String signalUrl,
    required String roomId,
    required String displayName,
    required bool publishAudio,
    required bool publishVideo,
  }) async {
    final signal = await MsSignal.connect(signalUrl);
    try {
      final caps = await signal.call('getRouterRtpCapabilities');
      final session = RtcMediasoupSession._(
        signal: signal,
        roomId: roomId,
        displayName: displayName,
        rtpCapabilities: caps is Map<String, dynamic>
            ? caps
            : <String, dynamic>{},
      );

      if (publishAudio || publishVideo) {
        final stream = await navigator.mediaDevices.getUserMedia(
          <String, dynamic>{
            'audio': publishAudio,
            'video': publishVideo,
          },
        );
        session._localStream = stream;
        if (publishAudio && stream.getAudioTracks().isNotEmpty) {
          session.localAudioTrack = stream.getAudioTracks().first;
        }
        if (publishVideo && stream.getVideoTracks().isNotEmpty) {
          session.localVideoTrack = stream.getVideoTracks().first;
        }
      }

      await session._setupSendTransport();
      await session._setupRecvTransport();

      session._noticeSubscription = signal.notices.listen(session._onNotice);
      final producers = await signal.call('getProducers');
      if (producers is List) {
        for (final raw in producers) {
          if (raw is Map<String, dynamic>) session._consume(raw);
        }
      }
      return session;
    } catch (error) {
      await signal.close();
      rethrow;
    }
  }

  Map<String, dynamic> _asMap(dynamic value) =>
      value is Map<String, dynamic> ? value : <String, dynamic>{};

  Future<Map<String, dynamic>> _createTransport(bool producer) async {
    final result = await signal.call('createWebRtcTransport', <String, dynamic>{
      'producer': producer,
    });
    final data = _asMap(result);
    if (data['id'] == null) {
      throw const RtcMsException('createWebRtcTransport returned no id');
    }
    return data;
  }

  Future<void> _connectTransport(String transportId, Map<String, dynamic> params) async {
    await signal.call('connectWebRtcTransport', <String, dynamic>{
      'transportId': transportId,
      'dtlsParameters': params,
    });
  }

  Future<void> _setupSendTransport() async {
    if (localAudioTrack == null && localVideoTrack == null) return;
    final transport = await _createTransport(true);
    sendTransportId = transport['id']?.toString();
    final pc = await createPeerConnection(<String, dynamic>{});
    _peerConnections.add(pc);
    final stream = _localStream;
    if (localAudioTrack != null) {
      if (stream != null) {
        await pc.addTrack(localAudioTrack!, stream);
      } else {
        await pc.addTrack(localAudioTrack!);
      }
    }
    if (localVideoTrack != null) {
      if (stream != null) {
        await pc.addTrack(localVideoTrack!, stream);
      } else {
        await pc.addTrack(localVideoTrack!);
      }
    }
    final offer = await pc.createOffer();
    await pc.setLocalDescription(offer);
    final localSdp = parseSdp(offer.sdp ?? '');
    await _connectTransport(
      sendTransportId!,
      localDtlsParameters(localSdp),
    );
    final answer = buildRemoteAnswer(
      localOffer: localSdp,
      iceParameters: _asMap(transport['iceParameters']),
      iceCandidates: (transport['iceCandidates'] as List?) ?? const <dynamic>[],
      dtlsParameters: _asMap(transport['dtlsParameters']),
    );
    await pc.setRemoteDescription(
      RTCSessionDescription(answer, 'answer'),
    );

    for (final track in <MediaStreamTrack?>[localAudioTrack, localVideoTrack]) {
      if (track == null) continue;
      final kind = track.kind ?? 'video';
      final media = mediaOfKind(localSdp, kind);
      if (media == null) continue;
      await signal.call('produce', <String, dynamic>{
        'transportId': sendTransportId,
        'kind': kind,
        'rtpParameters': rtpParametersFromMedia(media, kind: kind),
      });
    }
  }

  Future<void> _setupRecvTransport() async {
    final transport = await _createTransport(false);
    recvTransportId = transport['id']?.toString();
    // A probe connection gives us a valid base SDP for the consumer offer.
    final probe = await createPeerConnection(<String, dynamic>{});
    await probe.addTransceiver(
      kind: RTCRtpMediaType.RTCRtpMediaTypeAudio,
      init: RTCRtpTransceiverInit(direction: TransceiverDirection.RecvOnly),
    );
    final probeOffer = await probe.createOffer();
    await probe.close();
    _probeOfferSdp = parseSdp(probeOffer.sdp ?? '');
    await _connectTransport(
      recvTransportId!,
      localDtlsParameters(_probeOfferSdp!),
    );
    _recvTransport = transport;
  }

  Map<String, dynamic>? _probeOfferSdp;
  Map<String, dynamic>? _recvTransport;

  void _onNotice(Map<String, dynamic> notice) {
    final method = notice['method']?.toString();
    final data = _asMap(notice['data']);
    if (method == 'peerJoined' || method == 'newProducer') {
      final peerId = data['peerId']?.toString();
      final name = data['peerName']?.toString() ?? peerId ?? 'peer';
      if (peerId != null) {
        participants.putIfAbsent(
          peerId,
          () => MsParticipant(id: peerId, name: name),
        );
      }
      if (method == 'newProducer') _consume(data);
    } else if (method == 'peerLeft') {
      final peerId = data['peerId']?.toString();
      if (peerId != null) participants.remove(peerId);
    }
    revision.value++;
  }

  Future<void> _consume(Map<String, dynamic> producer) async {
    if (_closed) return;
    final producerId = producer['producerId']?.toString();
    if (producerId == null || _consumers.contains(producerId)) return;
    _consumers.add(producerId);
    final transport = _recvTransport;
    if (transport == null || _probeOfferSdp == null) return;

    try {
      final result = await signal.call('consume', <String, dynamic>{
        'transportId': recvTransportId,
        'producerId': producerId,
        'rtpCapabilities': rtpCapabilities,
      });
      final consumer = _asMap(result);
      final consumerId = consumer['id']?.toString();
      final kind = consumer['kind']?.toString() ?? 'video';
      final params = _asMap(consumer['rtpParameters']);
      if (consumerId == null) return;

      final pc = await createPeerConnection(<String, dynamic>{});
      _peerConnections.add(pc);
      final offer = buildRemoteOffer(
        probeOffer: _probeOfferSdp!,
        kind: kind,
        iceParameters: _asMap(transport['iceParameters']),
        iceCandidates: (transport['iceCandidates'] as List?) ?? const <dynamic>[],
        dtlsParameters: _asMap(transport['dtlsParameters']),
        rtpParameters: params,
        consumerId: consumerId,
      );
      await pc.setRemoteDescription(RTCSessionDescription(offer, 'offer'));
      final answer = await pc.createAnswer();
      await pc.setLocalDescription(answer);
      pc.onTrack = (event) {
        final track = event.track;
        final peerId = producer['peerId']?.toString() ?? 'peer';
        final peerName = producer['peerName']?.toString() ?? peerId;
        final participant = participants.putIfAbsent(
          peerId,
          () => MsParticipant(id: peerId, name: peerName),
        );
        participant.tracks.add(MsRemoteTrack(
          id: track.id ?? consumerId,
          kind: kind,
          track: track,
          peerId: peerId,
          peerName: peerName,
          stream: event.streams.isNotEmpty ? event.streams.first : null,
        ));
        revision.value++;
      };
      await signal.call('resumeConsumer', <String, dynamic>{
        'consumerId': consumerId,
      });
    } catch (error) {
      debugPrint('mediasoup consume failed: $error');
      _consumers.remove(producerId);
    }
  }

  void toggleAudio() {
    final track = localAudioTrack;
    if (track != null) track.enabled = !track.enabled;
    revision.value++;
  }

  void toggleVideo() {
    final track = localVideoTrack;
    if (track != null) track.enabled = !track.enabled;
    revision.value++;
  }

  List<MsRemoteTrack> get remoteTracks {
    final tracks = <MsRemoteTrack>[];
    for (final participant in participants.values) {
      tracks.addAll(participant.tracks);
    }
    return tracks;
  }

  Future<void> close() async {
    if (_closed) return;
    _closed = true;
    await _noticeSubscription?.cancel();
    for (final pc in _peerConnections) {
      try {
        await pc.close();
      } catch (_) {}
    }
    _peerConnections.clear();
    try {
      await _localStream?.dispose();
    } catch (_) {}
    await signal.close();
    revision.dispose();
  }
}
