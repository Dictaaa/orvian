import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:http/http.dart' as http;

/// Un servidor gratuito dormido puede tardar más de un minuto en despertar.
const _patience = Duration(seconds: 120);

class ApiException implements Exception {
  ApiException(this.status, this.message);
  final int status;
  final String message;
  @override
  String toString() => message;
}

const _configured = String.fromEnvironment('ORVIAN_SERVER');

/// En el navegador, el mismo servidor que entrega la página: así vale igual en este PC que en el móvil.
final defaultServer = _configured.isNotEmpty ? _configured : kIsWeb ? Uri.base.origin : 'http://localhost:8000';

/// Solo se admite HTTP sin cifrar hacia el propio equipo o la red local (desarrollo).
String? validateServer(String value) {
  final u = Uri.tryParse(value.trim());
  if (u == null || !u.hasAuthority || !(u.isScheme('https') || u.isScheme('http'))) {
    return 'Escribe una dirección completa, como https://orvian.midominio.com';
  }
  final local = u.host == 'localhost' ||
      u.host.endsWith('.local') ||
      RegExp(r'^(127|10)\.\d+\.\d+\.\d+$|^192\.168\.\d+\.\d+$|^172\.(1[6-9]|2\d|3[01])\.\d+\.\d+$').hasMatch(u.host);
  return u.isScheme('http') && !local ? 'Fuera de tu red local el servidor debe usar https' : null;
}

class Api {
  Api({http.Client? client, FlutterSecureStorage? storage})
      : _http = client ?? http.Client(),
        _storage = storage ?? const FlutterSecureStorage();

  final http.Client _http;
  final FlutterSecureStorage _storage;
  String server = defaultServer;
  String? _access;
  DateTime _expires = DateTime(0);
  String? _refresh;
  Future<void>? _refreshing;

  /// Se invoca cuando el servidor da la sesión por terminada.
  void Function()? onSignedOut;

  bool get signedIn => _refresh != null;

  Future<void> restore() async {
    server = await _storage.read(key: 'server') ?? defaultServer;
    _refresh = await _storage.read(key: 'refresh');
  }

  Future<void> _save(Map<String, dynamic> t) async {
    _access = t['access_token'] as String;
    _refresh = t['refresh_token'] as String;
    _expires = DateTime.now().add(Duration(seconds: (t['expires_in'] as int) - 30));
    await _storage.write(key: 'refresh', value: _refresh);
  }

  Future<void> _clear() async {
    _access = _refresh = null;
    await _storage.delete(key: 'refresh');
  }

  Future<void> authenticate(String serverUrl, String email, String password, {required bool register}) async {
    server = serverUrl.trim().replaceAll(RegExp(r'/+$'), '');
    final r = await _send('POST', register ? '/v1/auth/register' : '/v1/auth/login',
        {'email': email.trim(), 'password': password, 'device': 'Orvian app'}, null);
    await _storage.write(key: 'server', value: server);
    await _save(r as Map<String, dynamic>);
  }

  Future<void> signOut() async {
    try {
      await call('POST', '/v1/auth/logout');
    } on ApiException {
      // Sin conexión se cierra igualmente en este dispositivo
    }
    await _clear();
  }

  /// Token vigente. El de refresco vale una sola vez, así que las peticiones simultáneas comparten la renovación.
  Future<String> token() async {
    if (_access == null || DateTime.now().isAfter(_expires)) {
      await (_refreshing ??= _renew().whenComplete(() => _refreshing = null));
    }
    return _access!;
  }

  Future<void> _renew() async {
    if (_refresh == null) throw ApiException(401, 'Inicia sesión.');
    try {
      await _save(await _send('POST', '/v1/auth/refresh', {'refresh_token': _refresh}, null) as Map<String, dynamic>);
    } on ApiException catch (e) {
      if (e.status == 401) {
        await _clear();
        onSignedOut?.call();
      }
      rethrow;
    }
  }

  Future<dynamic> call(String method, String path, [Object? body]) async =>
      _send(method, path, body, await token());

  /// Audio de una frase: PCM de 16 bits, mono, 24 kHz.
  Future<Uint8List> speech(String text) async =>
      await _send('POST', '/v1/speech', {'text': text}, await token(), raw: true) as Uint8List;

  Future<dynamic> _send(String method, String path, Object? body, String? token, {bool raw = false}) async {
    final req = http.Request(method, Uri.parse('$server$path'));
    if (token != null) req.headers['Authorization'] = 'Bearer $token';
    if (body != null) {
      req.headers['Content-Type'] = 'application/json';
      req.body = jsonEncode(body);
    }
    final http.Response r;
    try {
      r = await http.Response.fromStream(await _http.send(req).timeout(_patience));
    } on Exception {
      throw ApiException(0, 'No hay conexión con el servidor.');
    }
    if (raw && r.statusCode < 300) return r.bodyBytes;
    final text = utf8.decode(r.bodyBytes, allowMalformed: true);
    dynamic data;
    try {
      data = text.isEmpty ? null : jsonDecode(text);
    } on FormatException {
      data = null;
    }
    if (r.statusCode < 300) return data;
    final detail = data is Map ? data['detail'] : null;
    throw ApiException(
        r.statusCode,
        detail is String
            ? detail
            : r.statusCode == 422
                ? 'Revisa los datos: algún campo no es válido.'
                : 'El servidor devolvió un error (${r.statusCode}).');
  }
}

final apiProvider = Provider<Api>((ref) => Api());

/// Perfil, proveedores activos e integraciones. Se invalida tras cada cambio de configuración.
final meProvider = FutureProvider<Map<String, dynamic>>(
    (ref) async => await ref.watch(apiProvider).call('GET', '/v1/me') as Map<String, dynamic>,
    retry: (_, _) => null);
