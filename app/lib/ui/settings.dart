import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:share_plus/share_plus.dart';

import '../core/api.dart';
import '../core/theme.dart';
import '../voice/natural_speaker.dart';
import 'memory.dart';
import 'providers_screen.dart';
import 'setup.dart';
import 'widgets.dart';

class SettingsScreen extends ConsumerWidget {
  const SettingsScreen({super.key, required this.onSignOut});
  final VoidCallback onSignOut;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final me = ref.watch(meProvider), api = ref.read(apiProvider);
    void go(Widget w) => Navigator.push(context, MaterialPageRoute<void>(builder: (_) => w));

    Future<void> pref(String key, Object? value) async {
      await attempt(context, () => api.call('PATCH', '/v1/me/prefs', {key: value}));
      ref.invalidate(meProvider);
    }

    return AppPage(
      title: 'Configuración',
      child: me.when(
        skipLoadingOnRefresh: true,
        loading: () => const Center(child: CircularProgressIndicator(strokeWidth: 2)),
        error: (e, _) => Retry(e, () => ref.invalidate(meProvider)),
        data: (d) {
          final prefs = d['prefs'] as Map<String, dynamic>, i = d['integrations'] as Map<String, dynamic>;
          final brains = (d['active_brains'] as List).cast<Map<String, dynamic>>();
          final live = d['live_voice_available'] == true, usage = d['usage'] as Map<String, dynamic>;
          final natural = d['speech']?['available'] == true;
          final modes = {
            if (live) 'auto': 'En directo', if (natural) 'natural': 'Natural', 'device': 'Voz del dispositivo',
          };
          // «auto» sin OpenAI equivale a la mejor de las que quedan
          final mode = modes.containsKey(prefs['voice_mode']) ? '${prefs['voice_mode']}' : modes.keys.first;
          return ListView(padding: const EdgeInsets.all(20), children: [
            Section('Inteligencia', [
              ListTile(
                title: const Text('Cerebro'),
                subtitle: Text(brains.isEmpty ? 'Sin configurar' : '${brains.first['provider_name']} · ${brains.first['model']}',
                    style: TextStyle(color: brains.isEmpty ? C.danger : C.dim)),
                trailing: const Icon(Icons.chevron_right_rounded, color: C.dim),
                onTap: () => go(const ProvidersScreen()),
              ),
              _Choice(
                title: 'Profundidad', value: '${prefs['effort']}', onChanged: (v) => pref('effort', v),
                options: const {'low': 'Respuesta rápida', 'medium': 'Equilibrada', 'high': 'Reflexiva'},
              ),
              ListTile(
                title: const Text('Gasto de hoy'),
                subtitle: Text('Límite diario: ${usage['limit_usd']} \$', style: const TextStyle(color: C.dim)),
                trailing: Text('${(usage['today_usd'] as num).toStringAsFixed(3)} \$'),
              ),
            ]),
            Section('Voz', [
              _Choice(
                title: 'Modo', value: mode, onChanged: modes.length > 1 ? (v) => pref('voice_mode', v) : null,
                options: modes,
                note: live ? null : 'La voz en directo se activa al añadir una clave de OpenAI.',
              ),
              if (mode == 'auto')
                _Choice(
                    title: 'Voz', value: '${prefs['live_voice']}', onChanged: (v) => pref('live_voice', v),
                    options: (d['voices'] as Map).cast<String, String>()),
              if (mode == 'natural') ...[
                _Choice(
                    title: 'Voz', value: '${prefs['speech_voice']}', onChanged: (v) => pref('speech_voice', v),
                    options: (d['speech']['voices'] as Map).cast<String, String>()),
                const _TryVoice(),
              ],
              SwitchListTile(
                title: const Text('Hablar siempre'), value: prefs['read_aloud'] != false,
                subtitle: const Text('Lee en voz alta también las respuestas a lo que escribes', style: TextStyle(color: C.dim)),
                onChanged: (v) => pref('read_aloud', v),
              ),
            ]),
            Section('Memoria', [
              SwitchListTile(
                title: const Text('Aprender de mí'), value: prefs['memory_enabled'] == true,
                subtitle: const Text('Recuerda datos útiles de tus conversaciones', style: TextStyle(color: C.dim)),
                onChanged: (v) => pref('memory_enabled', v),
              ),
              ListTile(
                  title: const Text('Ver y corregir recuerdos'), onTap: () => go(const MemoryScreen()),
                  trailing: const Icon(Icons.chevron_right_rounded, color: C.dim)),
            ]),
            Section('Conexiones', [
              ListTile(
                title: const Text('Google Calendar y Gmail'),
                subtitle: Text(
                    i['google_configured'] != true
                        ? 'Falta configurar OAuth en el servidor'
                        : i['google_connected'] == true ? 'Conectado' : 'Sin conectar',
                    style: const TextStyle(color: C.dim)),
                trailing: i['google_configured'] != true
                    ? null
                    : TextButton(
                        onPressed: () => attempt(context, () async {
                              if (i['google_connected'] == true) {
                                await api.call('DELETE', '/v1/google');
                                ref.invalidate(meProvider);
                              } else {
                                final r = await api.call('GET', '/v1/google/connect') as Map<String, dynamic>;
                                await openLink('${r['url']}');
                              }
                            }),
                        child: Text(i['google_connected'] == true ? 'Desconectar' : 'Conectar')),
              ),
              ListTile(
                title: const Text('Búsqueda en Internet'),
                subtitle: Text(i['web_search'] == true ? 'Activa' : 'Falta la clave de Tavily en el servidor',
                    style: const TextStyle(color: C.dim)),
              ),
            ]),
            const Section('Permisos', [PermissionTiles()]),
            Section('Tus datos', [
              ListTile(
                title: const Text('Exportar mis datos'),
                subtitle: const Text('Conversaciones, recuerdos y tareas en un archivo JSON', style: TextStyle(color: C.dim)),
                onTap: () => attempt(context, () async {
                  final data = await api.call('GET', '/v1/me/export');
                  final bytes = utf8.encode(const JsonEncoder.withIndent('  ').convert(data));
                  await SharePlus.instance.share(ShareParams(
                      files: [XFile.fromData(bytes, mimeType: 'application/json', name: 'orvian.json')],
                      fileNameOverrides: ['orvian.json']));
                }),
              ),
              ListTile(
                title: const Text('Borrar mi cuenta', style: TextStyle(color: C.danger)),
                onTap: () async {
                  final deleted = await showDialog<bool>(context: context, builder: (_) => const _DeleteAccount());
                  if (deleted == true) {
                    await api.signOut();
                    onSignOut();
                  }
                },
              ),
            ]),
            Section('${d['email']}', [
              ListTile(
                title: const Text('Cerrar sesión'),
                onTap: () async {
                  await api.signOut();
                  onSignOut();
                },
              ),
            ]),
          ]);
        },
      ),
    );
  }
}

class _TryVoice extends ConsumerStatefulWidget {
  const _TryVoice();
  @override
  ConsumerState<_TryVoice> createState() => _TryVoiceState();
}

class _TryVoiceState extends ConsumerState<_TryVoice> {
  final _speaker = NaturalSpeaker(ValueNotifier(0));
  bool _busy = false;

  @override
  void dispose() {
    _speaker.dispose();
    super.dispose();
  }

  Future<void> _play() async {
    setState(() => _busy = true);
    await attempt(context, () async {
      final audio = await ref.read(apiProvider).speech('Todo en orden, señor. Cuando usted diga.');
      if (mounted) await _speaker.play(audio);
    });
    if (mounted) setState(() => _busy = false);
  }

  @override
  Widget build(BuildContext context) => ListTile(
        title: Text(_busy ? 'Un momento…' : 'Escuchar esta voz'),
        trailing: const Icon(Icons.volume_up_outlined, color: C.accent), onTap: _busy ? null : _play,
      );
}

class _Choice extends StatelessWidget {
  const _Choice({required this.title, required this.value, required this.options, this.onChanged, this.note});
  final String title, value;
  final Map<String, String> options;
  final ValueChanged<String>? onChanged;
  final String? note;

  @override
  Widget build(BuildContext context) => ListTile(
        title: Text(title),
        subtitle: note == null ? null : Text(note!, style: const TextStyle(color: C.dim)),
        trailing: DropdownButton<String>(
          value: options.containsKey(value) ? value : null, underline: const SizedBox.shrink(), dropdownColor: C.surface,
          items: [for (final e in options.entries) DropdownMenuItem(value: e.key, child: Text(e.value))],
          onChanged: onChanged == null ? null : (v) => onChanged!(v!),
        ),
      );
}

class _DeleteAccount extends ConsumerStatefulWidget {
  const _DeleteAccount();
  @override
  ConsumerState<_DeleteAccount> createState() => _DeleteAccountState();
}

class _DeleteAccountState extends ConsumerState<_DeleteAccount> {
  final _password = TextEditingController();
  String? _error;

  @override
  void dispose() {
    _password.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
        title: const Text('Borrar mi cuenta'),
        content: Column(mainAxisSize: MainAxisSize.min, children: [
          const Text('Se borran para siempre tus conversaciones, recuerdos, tareas y claves.', style: TextStyle(color: C.dim)),
          const SizedBox(height: 16),
          TextField(
              controller: _password, obscureText: true,
              decoration: InputDecoration(labelText: 'Contraseña', errorText: _error)),
        ]),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('Cancelar')),
          TextButton(
            onPressed: () async {
              try {
                await ref.read(apiProvider).call('POST', '/v1/me/delete', {'password': _password.text});
                if (context.mounted) Navigator.pop(context, true);
              } on ApiException catch (e) {
                if (mounted) setState(() => _error = e.message);
              }
            },
            child: const Text('Borrar para siempre', style: TextStyle(color: C.danger)),
          ),
        ],
      );
}
