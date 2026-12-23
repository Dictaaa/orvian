import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:permission_handler/permission_handler.dart';

import '../core/assistant.dart';
import '../core/theme.dart';
import '../device/device_actions.dart';
import '../device/notifications.dart';
import 'providers_screen.dart';
import 'widgets.dart';

/// Permisos, uno a uno y explicando para qué sirve cada uno. Todos se pueden omitir.
class PermissionTiles extends ConsumerStatefulWidget {
  const PermissionTiles({super.key});
  @override
  ConsumerState<PermissionTiles> createState() => _PermissionTilesState();
}

class _PermissionTilesState extends ConsumerState<PermissionTiles> {
  final _state = <Permission, PermissionStatus>{};

  List<(Permission, IconData, String, String)> get _items => [
        (Permission.microphone, Icons.mic_none_rounded, 'Micrófono', 'Para conversar. Solo escucha mientras hablas con Orvian.'),
        if (host == Host.ios)
          (Permission.speech, Icons.graphic_eq_rounded, 'Reconocimiento de voz', 'Convierte tu voz en texto con el sistema.'),
        if (Notifications.supported)
          (Permission.notification, Icons.notifications_none_rounded, 'Notificaciones', 'Para avisarte aunque la app esté cerrada.'),
        if (host == Host.android)
          (Permission.scheduleExactAlarm, Icons.schedule_rounded, 'Avisos puntuales', 'Sin él, Android puede retrasar unos minutos.'),
      ];

  @override
  void initState() {
    super.initState();
    _refresh();
  }

  Future<void> _refresh() async {
    for (final (p, _, _, _) in _items) {
      try {
        _state[p] = await p.status;
      } catch (_) {
        // El navegador no siempre permite consultarlo; se pedirá al usarlo
      }
    }
    if (mounted) setState(() {});
  }

  Future<void> _ask(Permission p) async {
    try {
      if (_state[p] == PermissionStatus.permanentlyDenied) {
        await openAppSettings();
      } else if (p == Permission.notification) {
        await ref.read(notificationsProvider).requestPermission();
      } else {
        await p.request();
      }
    } catch (_) {
      if (mounted) toast(context, 'El sistema no permitió pedir ese permiso.');
    }
    await _refresh();
  }

  @override
  Widget build(BuildContext context) => Column(children: [
        for (final (p, icon, title, why) in _items)
          ListTile(
            leading: Icon(icon, color: C.accent), title: Text(title),
            subtitle: Text(why, style: const TextStyle(color: C.dim)),
            trailing: kIsWeb && _state[p] == PermissionStatus.permanentlyDenied
                ? const Text('Bloqueado', style: TextStyle(color: C.dim))
                : _state[p]?.isGranted == true
                ? const Icon(Icons.check_rounded, color: C.ok, semanticLabel: 'Concedido')
                : TextButton(
                    onPressed: () => _ask(p),
                    child: Text(_state[p] == PermissionStatus.permanentlyDenied ? 'Abrir ajustes' : 'Permitir')),
          ),
      ]);
}

class SetupScreen extends StatefulWidget {
  const SetupScreen({super.key, required this.onDone});
  final VoidCallback onDone;
  @override
  State<SetupScreen> createState() => _SetupScreenState();
}

class _SetupScreenState extends State<SetupScreen> {
  int _step = 0;

  @override
  Widget build(BuildContext context) => Scaffold(
        body: SafeArea(
          child: Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 560),
              child: Padding(
                padding: const EdgeInsets.fromLTRB(20, 32, 20, 20),
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Text(_step == 0 ? 'Permisos' : 'Elige mi cerebro',
                      style: outfit(size: 30, weight: FontWeight.w300)),
                  const SizedBox(height: 8),
                  Text(
                      _step == 0
                          ? 'Concede solo los que quieras. Puedes cambiarlos más tarde en Configuración.'
                          : 'Necesito al menos un proveedor de IA. Podrás cambiarlo cuando quieras.',
                      style: const TextStyle(color: C.dim, fontSize: 16)),
                  const SizedBox(height: 24),
                  Expanded(
                    child: AnimatedSwitcher(
                      duration: const Duration(milliseconds: 350),
                      layoutBuilder: (now, old) =>
                          Stack(alignment: Alignment.topCenter, children: [...old, ?now]),
                      child: _step == 0
                          ? const SingleChildScrollView(child: Section('', [PermissionTiles()]))
                          : const ProvidersBody(),
                    ),
                  ),
                  const SizedBox(height: 12),
                  FilledButton(
                    onPressed: () => _step == 0 ? setState(() => _step = 1) : widget.onDone(),
                    child: Text(_step == 0 ? 'Continuar' : 'Empezar'),
                  ),
                ]),
              ),
            ),
          ),
        ),
      );
}
