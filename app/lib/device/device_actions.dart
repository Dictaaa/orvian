import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:share_plus/share_plus.dart';
import 'package:url_launcher/url_launcher.dart';

import 'notifications.dart';

/// Resultado real de una acción:
/// - done: el sistema confirmó que se abrió o se programó
/// - needs_user: quedó preparado y falta un gesto del usuario
/// - failed / unsupported: no ocurrió
typedef ActionResult = Map<String, dynamic>;

ActionResult _r(String status, [String detail = '']) => {'status': status, 'detail': detail};

enum Host { android, ios, web, other }

Host get host => kIsWeb
    ? Host.web
    : switch (defaultTargetPlatform) {
        TargetPlatform.android => Host.android,
        TargetPlatform.iOS => Host.ios,
        _ => Host.other,
      };

class DeviceActions {
  DeviceActions(this._notifications, {Host? platform}) : platform = platform ?? host;

  final Notifications _notifications;
  final Host platform;
  static const _channel = MethodChannel('orvian/device');

  static const _links = {'open_url', 'youtube_search', 'spotify_search', 'open_maps', 'compose_message', 'share_text'};
  static const _alerts = {'schedule_notification', 'cancel_notification'};
  static const _androidOnly = {'open_app', 'set_alarm', 'set_timer', 'open_camera', 'add_calendar_event'};

  Set<String> get capabilities => switch (platform) {
        Host.android => {..._links, ..._alerts, ..._androidOnly},
        Host.ios => {..._links, ..._alerts, 'open_app'},
        _ => _links,
      };

  /// Motivos que el asistente puede explicar al usuario.
  Map<String, String> get unsupported => switch (platform) {
        Host.android => const {},
        Host.ios => const {
            'set_alarm': 'iOS no deja que otras apps creen alarmas en Reloj; ofrece un recordatorio de Orvian',
            'set_timer': 'iOS no deja iniciar el temporizador de Reloj; ofrece un recordatorio de Orvian',
            'open_camera': 'iOS no ofrece un enlace público para abrir Cámara',
            'add_calendar_event': 'aún no implementado en iOS; usa Google Calendar si está conectado',
          },
        _ => const {
            'open_app': 'un navegador no puede abrir apps instaladas',
            'set_alarm': 'solo disponible en la app de Android',
            'set_timer': 'solo disponible en la app de Android',
            'open_camera': 'solo disponible en la app de Android',
            'schedule_notification': 'los avisos se programan en la app móvil',
          },
      };

  Future<ActionResult> run(String action, Map<String, dynamic> p) async {
    if (!capabilities.contains(action)) return _r('unsupported', unsupported[action] ?? 'No disponible aquí.');
    try {
      switch (action) {
        case 'open_url':
          final u = Uri.tryParse('${p['url']}');
          if (u == null || !(u.isScheme('https') || u.isScheme('http'))) return _r('failed', 'Enlace no válido.');
          return await _open([u]);
        case 'youtube_search':
          return await _open([Uri.https('www.youtube.com', '/results', {'search_query': '${p['query']}'})]);
        case 'spotify_search':
          final q = Uri.encodeComponent('${p['query']}');
          final r = await _open([
            if (platform != Host.web) Uri.parse('spotify:search:$q'),
            Uri.parse('https://open.spotify.com/search/$q'),
          ]);
          return r['status'] == 'done' ? _r('needs_user', 'Búsqueda abierta; falta pulsar reproducir.') : r;
        case 'open_maps':
          final q = '${p['query']}';
          return await _open([
            p['directions'] == true
                ? Uri.https('www.google.com', '/maps/dir/',
                    {'api': '1', 'destination': q, if (p['mode'] != null) 'travelmode': '${p['mode']}'})
                : Uri.https('www.google.com', '/maps/search/', {'api': '1', 'query': q}),
          ]);
        case 'compose_message':
          return await _compose(p);
        case 'share_text':
          final r = await SharePlus.instance.share(ShareParams(text: '${p['text']}'));
          return switch (r.status) {
            ShareResultStatus.success => _r('done', 'El usuario eligió dónde compartirlo.'),
            ShareResultStatus.dismissed => _r('failed', 'El usuario cerró el menú sin compartir.'),
            ShareResultStatus.unavailable => _r('needs_user', 'Menú de compartir abierto.'),
          };
        case 'schedule_notification':
          return await _notifications.schedule(
              taskId: '${p['task_id']}', title: '${p['title']}', body: '${p['body'] ?? ''}',
              at: DateTime.parse('${p['at']}'));
        case 'cancel_notification':
          await _notifications.cancel('${p['task_id']}');
          return _r('done');
        case 'open_app' when platform == Host.ios:
          return await _openIosApp('${p['name']}');
        case 'add_calendar_event':
          return await _native(action, {
            ...p,
            'start_ms': DateTime.parse('${p['start']}').millisecondsSinceEpoch,
            'end_ms': DateTime.parse('${p['end']}').millisecondsSinceEpoch,
          });
        default:
          return await _native(action, p);
      }
    } on PlatformException catch (e) {
      return _r('failed', e.message ?? e.code);
    } on MissingPluginException {
      return _r('unsupported', 'Falta el componente nativo.');
    } on FormatException {
      return _r('failed', 'Datos no válidos.');
    }
  }

  Future<ActionResult> _native(String action, Map<String, dynamic> p) async {
    final r = await _channel.invokeMapMethod<String, dynamic>(action, p);
    return r ?? _r('failed', 'El sistema no respondió.');
  }

  /// Prueba cada dirección en orden y solo dice "done" si el sistema aceptó abrirla.
  Future<ActionResult> _open(List<Uri> options) async {
    for (final u in options) {
      try {
        if (await launchUrl(u, mode: LaunchMode.externalApplication)) {
          return platform == Host.web
              ? _r('needs_user', 'Se pidió abrir una pestaña; el navegador puede haberla bloqueado.')
              : _r('done');
        }
      } on PlatformException {
        continue;
      }
    }
    return _r('failed', 'Ninguna aplicación pudo abrirlo.');
  }

  Future<ActionResult> _compose(Map<String, dynamic> p) async {
    final text = '${p['text']}', to = '${p['to'] ?? ''}'.trim();
    // Uri codifica los espacios como "+", que SMS y correo muestran tal cual: se codifica a mano
    String enc(String s) => Uri.encodeComponent(s);
    final uri = switch (p['channel']) {
      'whatsapp' => Uri.parse('https://wa.me/${to.replaceAll(RegExp(r'\D'), '')}?text=${enc(text)}'),
      'sms' => Uri.parse('sms:${to.replaceAll(RegExp(r'[^\d+]'), '')}${platform == Host.ios ? '&' : '?'}body=${enc(text)}'),
      _ => Uri.parse('mailto:${enc(to).replaceAll('%40', '@')}?subject=${enc('${p['subject'] ?? ''}')}&body=${enc(text)}'),
    };
    final r = await _open([uri]);
    return r['status'] == 'done' ? _r('needs_user', 'Mensaje preparado. NO enviado: falta que el usuario pulse enviar.') : r;
  }

  /// iOS no permite listar apps: solo se pueden abrir las que publican un esquema de URL conocido.
  static const iosSchemes = {
    'youtube': 'youtube://', 'spotify': 'spotify://', 'whatsapp': 'whatsapp://', 'google maps': 'comgooglemaps://',
    'gmail': 'googlegmail://', 'instagram': 'instagram://', 'telegram': 'tg://', 'facebook': 'fb://',
    'mapas': 'maps://', 'maps': 'maps://', 'calendario': 'calshow://', 'calendar': 'calshow://',
    'mensajes': 'sms:', 'teléfono': 'tel:', 'correo': 'mailto:', 'mail': 'mailto:', 'música': 'music://',
  };

  Future<ActionResult> _openIosApp(String name) async {
    final scheme = iosSchemes[name.toLowerCase().trim()];
    if (scheme == null) return _r('unsupported', 'iOS solo deja abrir apps con enlace público y «$name» no está en la lista.');
    final r = await _open([Uri.parse(scheme)]);
    return r['status'] == 'done' ? r : _r('failed', '«$name» no está instalada o no se dejó abrir.');
  }
}
