import 'dart:async';
import 'dart:convert';

import 'package:web_socket_channel/io.dart';
import 'package:web_socket_channel/web_socket_channel.dart';

/// JSON-RPC style signalling for the Go mediasoup plane.
class MsSignal {
  MsSignal._(this._channel) {
    _channel.stream.listen(_onMessage, onError: _onError, onDone: _onDone);
  }

  final WebSocketChannel _channel;
  int _nextId = 1;
  final Map<int, Completer<dynamic>> _pending = <int, Completer<dynamic>>{};
  final StreamController<Map<String, dynamic>> _notices =
      StreamController<Map<String, dynamic>>.broadcast();

  Stream<Map<String, dynamic>> get notices => _notices.stream;

  static Future<MsSignal> connect(String url) async {
    final channel = IOWebSocketChannel.connect(Uri.parse(url));
    await channel.ready;
    return MsSignal._(channel);
  }

  void _onMessage(dynamic raw) {
    Map<String, dynamic> msg;
    try {
      final decoded = jsonDecode(raw as String);
      if (decoded is! Map<String, dynamic>) return;
      msg = decoded;
    } catch (_) {
      return;
    }
    final id = msg['id'];
    if (id is int && _pending.containsKey(id)) {
      final completer = _pending.remove(id)!;
      final ok = msg['ok'] == true;
      if (ok) {
        completer.complete(msg['data']);
      } else {
        completer.completeError(RtcMsException(msg['error']?.toString() ?? 'signalling failed'));
      }
      return;
    }
    if (msg['method'] is String) {
      _notices.add(msg);
    }
  }

  void _onError(Object error, [StackTrace? stackTrace]) {
    for (final completer in _pending.values) {
      if (!completer.isCompleted) completer.completeError(error, stackTrace);
    }
    _pending.clear();
    _notices.addError(error, stackTrace);
  }

  void _onDone() {
    _onError(const RtcMsException('signalling closed'));
  }

  Future<dynamic> call(String method, [Map<String, dynamic>? data]) {
    final id = _nextId++;
    final completer = Completer<dynamic>();
    _pending[id] = completer;
    _channel.sink.add(jsonEncode(<String, dynamic>{
      'id': id,
      'method': method,
      'data': data ?? <String, dynamic>{},
    }));
    return completer.future;
  }

  Future<void> close() async {
    await _channel.sink.close();
    await _notices.close();
  }
}

class RtcMsException implements Exception {
  const RtcMsException(this.message);
  final String message;
  @override
  String toString() => 'RtcMsException: $message';
}
