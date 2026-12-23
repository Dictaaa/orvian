import 'dart:async';
import 'dart:convert';

import 'package:web_socket_channel/web_socket_channel.dart';

import 'api.dart';

/// Canal permanente con el backend. Se reconecta solo, con espera creciente.
class Realtime {
  Realtime(this._api, {required this.hello, required this.onEvent, required this.onOnline});
  final Api _api;
  final Future<Map<String, dynamic>> Function() hello;
  final void Function(Map<String, dynamic>) onEvent;
  final void Function(bool online) onOnline;

  WebSocketChannel? _ws;
  Timer? _retry, _ping;
  DateTime _lastSeen = DateTime.now();
  int _attempt = 0;
  bool _wanted = false, online = false;

  void open() {
    if (_wanted) return;
    _wanted = true;
    _connect();
  }

  Future<void> _connect() async {
    if (!_wanted) return;
    try {
      final token = await _api.token();
      final ws = _ws = WebSocketChannel.connect(Uri.parse('${_api.server.replaceFirst('http', 'ws')}/v1/ws'));
      await ws.ready.timeout(const Duration(seconds: 10));
      ws.stream.listen((raw) {
        _lastSeen = DateTime.now();
        final m = jsonDecode(raw as String) as Map<String, dynamic>;
        if (m['type'] == 'ready') {
          _attempt = 0;
          _set(true);
        } else if (m['type'] != 'pong') {
          onEvent(m);
        }
      }, onDone: () => _lost(ws), onError: (_) => _lost(ws), cancelOnError: true);
      ws.sink.add(jsonEncode({'type': 'auth', 'token': token, 'hello': await hello()}));
      _ping?.cancel();
      _lastSeen = DateTime.now();
      _ping = Timer.periodic(const Duration(seconds: 20), (_) {
        // En móvil un socket puede morir sin avisar al cambiar de red
        if (DateTime.now().difference(_lastSeen) > const Duration(seconds: 50)) {
          ws.sink.close();
          _lost(ws);
        } else {
          send({'type': 'ping'});
        }
      });
    } catch (_) {
      _lost(_ws);
    }
  }

  void _set(bool v) {
    if (online != v) onOnline(online = v);
  }

  void _lost(WebSocketChannel? ws) {
    if (ws != _ws) return;
    _ws = null;
    _ping?.cancel();
    _set(false);
    if (!_wanted || !_api.signedIn) return;
    _retry?.cancel();
    _retry = Timer(Duration(seconds: [1, 2, 4, 8, 15][_attempt.clamp(0, 4)]), _connect);
    _attempt++;
  }

  /// Al volver a primer plano no se espera al siguiente intento.
  void nudge() {
    if (_wanted && _ws == null) {
      _retry?.cancel();
      _connect();
    }
  }

  void send(Map<String, dynamic> m) => _ws?.sink.add(jsonEncode(m));

  void close() {
    _wanted = false;
    _retry?.cancel();
    _ping?.cancel();
    _ws?.sink.close();
    _ws = null;
    _set(false);
  }
}
