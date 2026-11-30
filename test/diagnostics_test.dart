import 'dart:convert';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_webrtc/flutter_webrtc.dart' as rtc;
import 'package:rtc_tracker_sdk/src/diagnostics.dart';

void main() {
  rtc.StatsReport stat(String id, String type, Map<String, dynamic> v) =>
      rtc.StatsReport(id, type, 0, v);

  test('selected transport pair wins; candidate addresses are never emitted', () {
    final stats = QualityStats().extract([
      stat('nominated', 'candidate-pair', {'nominated': true}),
      stat('transport', 'transport', {'selectedCandidatePairId': 'selected'}),
      stat('selected', 'candidate-pair', {
        'localCandidateId': 'local', 'remoteCandidateId': 'remote',
        'currentRoundTripTime': 0.05,
      }),
      stat('local', 'local-candidate', {
        'candidateType': 'relay', 'protocol': 'udp', 'relayProtocol': 'tls',
        'address': '192.0.2.1', 'port': 12345,
      }),
      stat('remote', 'remote-candidate', {'candidateType': 'host'}),
    ]);
    expect(stats['route'], {
      'localType': 'relay', 'remoteType': 'host', 'protocol': 'udp',
      'relayProtocol': 'tls', 'rttMs': 50.0,
    });
    expect(jsonEncode(stats), isNot(contains('192.0.2.1')));
    expect(jsonEncode(stats), isNot(contains('12345')));
    final unknown = QualityStats().extract([
      stat('pair', 'candidate-pair', {'nominated': true, 'localCandidateId': 'local'}),
      stat('local', 'local-candidate', {'candidateType': 'relay'}),
    ]);
    expect(unknown['route']['localType'], 'unknown');
  });

  test('loss uses interval counters; first sample and resets stay unknown', () {
    final q = QualityStats();
    Map<String, dynamic> sample(int received, int lost) => q.extract([
      stat('rtp', 'inbound-rtp', {
        'packetsReceived': received, 'packetsLost': lost,
        'kind': 'audio', 'jitter': 0.003,
      }),
    ]);
    expect(sample(100, 10)['rtp'][0].containsKey('lossPercent'), false);
    final next = sample(199, 11)['rtp'][0];
    expect(next['lossPercent'], 1.0);
    expect(next['jitterMs'], 3.0);
    expect(sample(1, 0)['rtp'][0].containsKey('lossPercent'), false);
  });
}
