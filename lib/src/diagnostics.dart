// livekit_client 2.13.1 exposes dual-PC stats only through these internals.
// Keep this adapter pinned and verify it when upgrading the SDK.
// ignore_for_file: invalid_use_of_internal_member

import 'dart:async';
import 'dart:convert';

import 'package:flutter_webrtc/flutter_webrtc.dart' as rtc;
import 'package:http/http.dart' as http;
import 'package:livekit_client/livekit_client.dart';

/// Internal, best-effort telemetry. Never sends candidates' addresses, SDP,
/// tokens in the body, track IDs or media. A failure cannot fail a call.
class CallDiagnostics {
  CallDiagnostics(this.room, this.endpoint, this.token);

  final Room room;
  final Uri endpoint;
  final String token;
  final _http = http.Client();
  final _extractors = <String, QualityStats>{};
  final _connections = <String, rtc.RTCPeerConnection>{};
  Timer? _timer;
  bool _busy = false;
  bool _closed = false;

  void start() {
    // Do not transmit join credentials to a cleartext remote endpoint.
    if (endpoint.scheme != 'https' &&
        !const ['localhost', '127.0.0.1', '::1'].contains(endpoint.host)) {
      close();
      return;
    }
    _timer = Timer.periodic(const Duration(seconds: 15), (_) => _sample());
  }

  Future<void> _sample() async {
    if (_closed || _busy) return;
    if (room.connectionState == ConnectionState.disconnected) {
      close();
      return;
    }
    _busy = true;
    try {
      final reports = <Map<String, dynamic>>[];
      final pcs = <String, rtc.RTCPeerConnection?>{
        'publisher': room.engine.publisher?.pc,
        'subscriber': room.engine.subscriber?.pc,
      };
      for (final entry in pcs.entries) {
        final pc = entry.value;
        if (pc == null) continue;
        if (!identical(_connections[entry.key], pc)) {
          _connections[entry.key] = pc;
          _extractors[entry.key] = QualityStats();
        }
        final stats = await pc.getStats().timeout(const Duration(seconds: 2));
        reports.add({
          'transport': entry.key,
          ..._extractors[entry.key]!.extract(stats),
        });
      }
      if (_closed || reports.isEmpty) return;
      final response = await _http
          .post(
            endpoint,
            headers: {
              'Authorization': 'Bearer $token',
              'Content-Type': 'application/json',
            },
            body: jsonEncode({
              'version': 1,
              'sampledAt': DateTime.now().toUtc().toIso8601String(),
              'nodeId': room.engine.serverInfo?.nodeId ?? '',
              'reports': reports,
            }),
          )
          .timeout(const Duration(seconds: 3));
      // Older deployments and expired tokens should not be polled forever.
      if (const [401, 403, 404, 405].contains(response.statusCode)) close();
    } catch (_) {
      // No retries within a sample and no dependency on telemetry availability.
    } finally {
      _busy = false;
    }
  }

  void close() {
    if (_closed) return;
    _closed = true;
    _timer?.cancel();
    _http.close();
    _extractors.clear();
    _connections.clear();
  }
}

/// Converts WebRTC counters to interval deltas. Kept separate for deterministic
/// tests: counter resets, missing routes and unknown values are not zero loss.
class QualityStats {
  Map<String, Map<String, dynamic>> _previous = {};

  Map<String, dynamic> extract(List<rtc.StatsReport> stats) {
    final byId = {for (final s in stats) s.id: s};
    rtc.StatsReport? pair;
    for (final s in stats.where((s) => s.type == 'transport')) {
      final selected = byId[s.values['selectedCandidatePairId']];
      if (selected?.type == 'candidate-pair') {
        pair = selected;
        break;
      }
    }
    // Legacy native reports use selected=true. Nominated alone is insufficient.
    for (final s in stats) {
      if (pair == null &&
          s.type == 'candidate-pair' &&
          s.values['selected'] == true) {
        pair = s;
      }
    }
    final local = byId[pair?.values['localCandidateId']]?.values;
    final remote = byId[pair?.values['remoteCandidateId']]?.values;
    String choice(dynamic value, List<String> allowed) =>
        allowed.contains(value) ? value as String : 'unknown';
    final rtp = <Map<String, dynamic>>[];
    final next = <String, Map<String, dynamic>>{};
    for (final s in stats) {
      if (!const ['inbound-rtp', 'remote-inbound-rtp'].contains(s.type))
        continue;
      if (rtp.length >= 32) break;
      final v = Map<String, dynamic>.from(s.values);
      next[s.id] = v;
      final old = _previous[s.id];
      final received = _delta(v, old, 'packetsReceived');
      final lost = _delta(v, old, 'packetsLost');
      rtp.add({
        'direction': s.type == 'inbound-rtp' ? 'receive' : 'send-feedback',
        'kind': choice(v['kind'] ?? v['mediaType'], ['audio', 'video']),
        if (received != null) 'receivedDelta': received,
        if (lost != null) 'lostDelta': lost,
        if (received != null && lost != null && received + lost > 0)
          'lossPercent': 100 * lost / (received + lost),
        if (_ms(v['jitter']) case final jitter?) 'jitterMs': jitter,
        if (_ms(v['roundTripTime']) case final rtt?) 'rttMs': rtt,
      });
    }
    _previous = next;
    return {
      'route': {
        'localType': choice(local?['candidateType'], [
          'host',
          'srflx',
          'prflx',
          'relay',
        ]),
        'remoteType': choice(remote?['candidateType'], [
          'host',
          'srflx',
          'prflx',
          'relay',
        ]),
        'protocol': choice(local?['protocol'], ['udp', 'tcp']),
        'relayProtocol': choice(local?['relayProtocol'], ['udp', 'tcp', 'tls']),
        if (_ms(pair?.values['currentRoundTripTime']) case final rtt?)
          'rttMs': rtt,
      },
      'rtp': rtp,
    };
  }

  static int? _delta(
    Map<String, dynamic> now,
    Map<String, dynamic>? old,
    String key,
  ) {
    final current = now[key];
    final previous = old?[key];
    if (current is! num ||
        previous is! num ||
        !current.isFinite ||
        !previous.isFinite ||
        current < 0 ||
        previous < 0 ||
        current < previous)
      return null;
    return (current - previous).toInt();
  }

  static double? _ms(dynamic seconds) =>
      seconds is num && seconds.isFinite && seconds >= 0 && seconds <= 3600
      ? seconds.toDouble() * 1000
      : null;
}
