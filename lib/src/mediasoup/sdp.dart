import 'dart:convert';

import 'package:sdp_transform/sdp_transform.dart' as sdp;

/// Helpers for mediasoup's "plain SDP" negotiation.
///
/// The Go plane sends ICE/DTLS parameters as JSON. We merge those into a
/// browser-generated SDP instead of porting the full ORTC model.
Map<String, dynamic> parseSdp(String value) => sdp.parse(value);

String writeSdp(Map<String, dynamic> session) => sdp.write(session, null);

Map<String, dynamic> cloneMap(Map<String, dynamic> value) =>
    jsonDecode(jsonEncode(value)) as Map<String, dynamic>;

List<Map<String, dynamic>> mediaSections(Map<String, dynamic> session) {
  final raw = session['media'];
  if (raw is! List) return <Map<String, dynamic>>[];
  return raw.whereType<Map<String, dynamic>>().toList();
}

Map<String, dynamic>? mediaOfKind(Map<String, dynamic> session, String kind) {
  for (final media in mediaSections(session)) {
    if (media['type'] == kind) return media;
  }
  return null;
}

/// DTLS parameters the browser sends to `connectWebRtcTransport`.
Map<String, dynamic> localDtlsParameters(Map<String, dynamic> localSdp) {
  final media = mediaSections(localSdp).firstWhere(
    (m) => m['fingerprint'] is Map<String, dynamic>,
    orElse: () => <String, dynamic>{},
  );
  final fingerprint = media['fingerprint'];
  if (fingerprint is! Map<String, dynamic>) {
    throw const FormatException('local SDP has no fingerprint');
  }
  return <String, dynamic>{
    'role': 'client',
    'fingerprints': <Map<String, dynamic>>[
      <String, dynamic>{
        'algorithm': fingerprint['type']?.toString() ?? 'sha-256',
        'value': fingerprint['hash']?.toString() ?? '',
      },
    ],
  };
}

/// RTP parameters sent to `produce` for one local media section.
Map<String, dynamic> rtpParametersFromMedia(
  Map<String, dynamic> media, {
  required String kind,
}) {
  final codecs = <Map<String, dynamic>>[];
  final rtp = (media['rtp'] as List?) ?? const <dynamic>[];
  final fmtp = (media['fmtp'] as List?) ?? const <dynamic>[];
  final rtcpFb = (media['rtcpFb'] as List?) ?? const <dynamic>[];

  for (final rawCodec in rtp) {
    if (rawCodec is! Map<String, dynamic>) continue;
    final payload = rawCodec['payload']?.toString() ?? '0';
    final name = (rawCodec['codec']?.toString() ?? '').toLowerCase();
    final mimeType = kind == 'audio'
        ? (name == 'opus' ? 'audio/opus' : 'audio/$name')
        : 'video/${name.isEmpty ? 'VP8' : name.toUpperCase()}';

    Map<String, dynamic>? params;
    for (final rawFmtp in fmtp) {
      if (rawFmtp is! Map<String, dynamic>) continue;
      if (rawFmtp['payload']?.toString() != payload) continue;
      params = <String, dynamic>{};
      final config = rawFmtp['config']?.toString() ?? '';
      for (final part in config.split(';')) {
        final index = part.indexOf('=');
        if (index <= 0) continue;
        params[part.substring(0, index).trim()] = int.tryParse(
              part.substring(index + 1).trim(),
            ) ??
            part.substring(index + 1).trim();
      }
    }

    final feedback = <Map<String, dynamic>>[];
    for (final rawFb in rtcpFb) {
      if (rawFb is! Map<String, dynamic>) continue;
      if (rawFb['payload']?.toString() != payload) continue;
      feedback.add(<String, dynamic>{
        'type': rawFb['type'],
        if (rawFb['subtype'] != null) 'parameter': rawFb['subtype'],
      });
    }

    codecs.add(<String, dynamic>{
      'mimeType': mimeType,
      'payloadType': int.tryParse(payload) ?? 0,
      if (params != null) 'parameters': params,
      'clockRate': int.tryParse(rawCodec['rate']?.toString() ?? '') ?? 90000,
      if (kind == 'audio') 'channels': 2,
      if (feedback.isNotEmpty) 'rtcpFeedback': feedback,
    });
  }

  final extensions = <Map<String, dynamic>>[];
  final exts = (media['ext'] as List?) ?? const <dynamic>[];
  for (final rawExt in exts) {
    if (rawExt is! Map<String, dynamic>) continue;
    final uri = rawExt['uri']?.toString();
    if (uri == null || uri.isEmpty) continue;
    extensions.add(<String, dynamic>{
      'uri': uri,
      'id': int.tryParse(rawExt['value']?.toString() ?? '') ?? 0,
      if (rawExt['direction'] != null) 'direction': rawExt['direction'],
    });
  }

  return <String, dynamic>{
    'mid': media['mid']?.toString() ?? (kind == 'audio' ? '0' : '1'),
    'codecs': codecs,
    'encodings': <Map<String, dynamic>>[<String, dynamic>{}],
    'headerExtensions': extensions,
  };
}

Map<String, dynamic> _serverCandidate(Map<String, dynamic> candidate) {
  return <String, dynamic>{
    'foundation': candidate['foundation'] ?? '1',
    'component': candidate['component'] ?? 1,
    'transport': candidate['protocol'] ?? 'udp',
    'priority': candidate['priority'] ?? 1,
    'ip': candidate['address'] ?? candidate['ip'] ?? '127.0.0.1',
    'port': candidate['port'] ?? 1,
    'type': candidate['type'] ?? 'host',
    if (candidate['tcpType'] != null) 'tcptype': candidate['tcpType'],
  };
}

/// Applies server ICE/DTLS/codec parameters to a browser-generated SDP.
void applyServerParameters(
  Map<String, dynamic> session, {
  required Map<String, dynamic> iceParameters,
  required List<dynamic> iceCandidates,
  required Map<String, dynamic> dtlsParameters,
  required String direction,
  String? kind,
  String? mid,
  String? msid,
  Map<String, dynamic>? consumerRtpParameters,
}) {
  final fingerprints = (dtlsParameters['fingerprints'] as List?) ?? const <dynamic>[];
  final fingerprint = fingerprints.isNotEmpty && fingerprints.first is Map
      ? (fingerprints.first as Map).cast<String, dynamic>()
      : <String, dynamic>{'algorithm': 'sha-256', 'value': ''};
  final candidates = iceCandidates
      .whereType<Map<String, dynamic>>()
      .map(_serverCandidate)
      .toList();

  for (final media in mediaSections(session)) {
    if (kind != null && media['type'] != kind) continue;
    media['iceUfrag'] = iceParameters['usernameFragment'];
    media['icePwd'] = iceParameters['password'];
    if (iceParameters['iceLite'] == true) media['icelite'] = 'ice-lite';
    media['fingerprint'] = <String, dynamic>{
      'type': (fingerprint['algorithm'] ?? 'sha-256').toString().toUpperCase(),
      'hash': fingerprint['value'] ?? '',
    };
    // Our browser is the DTLS client, so the server is passive.
    media['setup'] = 'passive';
    media['direction'] = direction;
    media['candidates'] = candidates;
    if (mid != null) media['mid'] = mid;
    if (msid != null) media['msid'] = msid;

    final params = consumerRtpParameters;
    if (params == null) continue;
    final codecs = (params['codecs'] as List?) ?? const <dynamic>[];
    final payloads = <String>[];
    final rtp = <Map<String, dynamic>>[];
    final fmtp = <Map<String, dynamic>>[];
    final feedback = <Map<String, dynamic>>[];
    for (final raw in codecs) {
      if (raw is! Map<String, dynamic>) continue;
      final mime = raw['mimeType']?.toString() ?? '';
      final slash = mime.indexOf('/');
      final name = slash >= 0 ? mime.substring(slash + 1) : mime;
      final payload = raw['payloadType']?.toString() ?? '0';
      payloads.add(payload);
      rtp.add(<String, dynamic>{
        'payload': int.tryParse(payload) ?? 0,
        'codec': name,
        'rate': raw['clockRate'] ?? (mime.startsWith('audio/') ? 48000 : 90000),
        if (raw['channels'] != null) 'encoding': raw['channels'],
      });
      final parameters = raw['parameters'];
      if (parameters is Map) {
        fmtp.add(<String, dynamic>{
          'payload': int.tryParse(payload) ?? 0,
          'config': parameters.entries
              .map((e) => '${e.key}=${e.value}')
              .join(';'),
        });
      }
      final rtcpFeedback = raw['rtcpFeedback'];
      if (rtcpFeedback is List) {
        for (final fb in rtcpFeedback) {
          if (fb is! Map<String, dynamic>) continue;
          feedback.add(<String, dynamic>{
            'payload': int.tryParse(payload) ?? 0,
            'type': fb['type'],
            if (fb['parameter'] != null) 'subtype': fb['parameter'],
          });
        }
      }
    }
    if (payloads.isNotEmpty) {
      media['payloads'] = payloads.join(' ');
      media['rtp'] = rtp;
      media['fmtp'] = fmtp;
      media['rtcpFb'] = feedback;
    }
    final headers = (params['headerExtensions'] as List?) ?? const <dynamic>[];
    final exts = <Map<String, dynamic>>[];
    for (final raw in headers) {
      if (raw is! Map<String, dynamic>) continue;
      final uri = raw['uri']?.toString();
      if (uri == null || uri.isEmpty) continue;
      exts.add(<String, dynamic>{
        'value': raw['id'] ?? 0,
        'uri': uri,
        'direction': raw['direction'] ?? 'recvonly',
      });
    }
    if (exts.isNotEmpty) media['ext'] = exts;
  }
}

String buildRemoteAnswer({
  required Map<String, dynamic> localOffer,
  required Map<String, dynamic> iceParameters,
  required List<dynamic> iceCandidates,
  required Map<String, dynamic> dtlsParameters,
}) {
  final session = cloneMap(localOffer);
  applyServerParameters(
    session,
    iceParameters: iceParameters,
    iceCandidates: iceCandidates,
    dtlsParameters: dtlsParameters,
    direction: 'recvonly',
  );
  return writeSdp(session);
}

String buildRemoteOffer({
  required Map<String, dynamic> probeOffer,
  required String kind,
  required Map<String, dynamic> iceParameters,
  required List<dynamic> iceCandidates,
  required Map<String, dynamic> dtlsParameters,
  required Map<String, dynamic> rtpParameters,
  required String consumerId,
}) {
  final session = cloneMap(probeOffer);
  final keep = mediaOfKind(session, kind);
  if (keep != null) session['media'] = <dynamic>[keep];
  applyServerParameters(
    session,
    iceParameters: iceParameters,
    iceCandidates: iceCandidates,
    dtlsParameters: dtlsParameters,
    direction: 'sendonly',
    kind: kind,
    mid: rtpParameters['mid']?.toString(),
    msid: '$consumerId $consumerId',
    consumerRtpParameters: rtpParameters,
  );
  return writeSdp(session);
}
