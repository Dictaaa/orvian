import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../core/api.dart';
import '../core/theme.dart';
import 'widgets.dart';

const memoryKinds = {
  'profile': 'Sobre ti', 'preference': 'Preferencias', 'project': 'Proyectos', 'goal': 'Objetivos',
  'habit': 'Hábitos', 'decision': 'Decisiones', 'fact': 'Otros datos',
};

class MemoryScreen extends ConsumerStatefulWidget {
  const MemoryScreen({super.key});
  @override
  ConsumerState<MemoryScreen> createState() => _MemoryScreenState();
}

class _MemoryScreenState extends ConsumerState<MemoryScreen> {
  List<Map<String, dynamic>>? _items;
  Object? _error;
  Api get _api => ref.read(apiProvider);

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      final r = await _api.call('GET', '/v1/memories') as List;
      if (mounted) {
        setState(() {
          _items = r.cast();
          _error = null;
        });
      }
    } on ApiException catch (e) {
      if (mounted) setState(() => _error = e);
    }
  }

  Future<void> _edit([Map<String, dynamic>? m]) async {
    final saved = await showModalBottomSheet<bool>(
        context: context, isScrollControlled: true, builder: (_) => _MemorySheet(m));
    if (saved == true) _load();
  }

  Future<void> _deleteAll() async {
    if (!await confirmDialog(context, 'Borrar toda la memoria',
        'Orvian olvidará todo lo que sabe de ti. No se puede deshacer. Las conversaciones se conservan.', 'Borrar todo')) {
      return;
    }
    if (mounted) await attempt(context, () => _api.call('DELETE', '/v1/memories'));
    _load();
  }

  @override
  Widget build(BuildContext context) => AppPage(
        title: 'Memoria',
        actions: [
          if (_items?.isNotEmpty ?? false)
            IconButton(tooltip: 'Borrar todo', icon: const Icon(Icons.delete_sweep_outlined, color: C.dim), onPressed: _deleteAll),
          IconButton(tooltip: 'Añadir recuerdo', icon: const Icon(Icons.add_rounded), onPressed: _edit),
        ],
        child: _error != null
            ? Retry(_error!, _load)
            : _items == null
                ? const Center(child: CircularProgressIndicator(strokeWidth: 2))
                : _items!.isEmpty
                    ? const Center(
                        child: Padding(
                            padding: EdgeInsets.all(32),
                            child: Text('Todavía no sé nada de ti. Aprenderé conversando, o puedes contármelo con el botón +.',
                                textAlign: TextAlign.center, style: TextStyle(color: C.dim))))
                    : ListView(padding: const EdgeInsets.all(20), children: [
                        for (final MapEntry(:key, :value) in memoryKinds.entries)
                          if (_items!.where((m) => m['kind'] == key).toList() case final group when group.isNotEmpty)
                            Section(value, [
                              for (final m in group)
                                ListTile(
                                  title: Text('${m['text']}'),
                                  subtitle: m['source'] == 'auto'
                                      ? const Text('Aprendido conversando', style: TextStyle(color: C.dim, fontSize: 13))
                                      : null,
                                  onTap: () => _edit(m),
                                  trailing: IconButton(
                                    tooltip: 'Olvidar', icon: const Icon(Icons.close_rounded, color: C.dim, size: 20),
                                    onPressed: () async {
                                      await attempt(context, () => _api.call('DELETE', '/v1/memories/${m['id']}'));
                                      _load();
                                    },
                                  ),
                                ),
                            ]),
                      ]),
      );
}

class _MemorySheet extends ConsumerStatefulWidget {
  const _MemorySheet(this.memory);
  final Map<String, dynamic>? memory;
  @override
  ConsumerState<_MemorySheet> createState() => _MemorySheetState();
}

class _MemorySheetState extends ConsumerState<_MemorySheet> {
  late final _text = TextEditingController(text: widget.memory?['text'] as String?);
  late String _kind = widget.memory?['kind'] as String? ?? 'preference';

  @override
  void dispose() {
    _text.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    if (_text.text.trim().length < 2) return;
    final m = widget.memory;
    final ok = await attempt(context, () => ref.read(apiProvider).call(
        m == null ? 'POST' : 'PUT', m == null ? '/v1/memories' : '/v1/memories/${m['id']}',
        {'kind': _kind, 'text': _text.text.trim()}));
    if (ok && mounted) Navigator.pop(context, true);
  }

  @override
  Widget build(BuildContext context) => Padding(
        padding: EdgeInsets.fromLTRB(24, 0, 24, 24 + MediaQuery.viewInsetsOf(context).bottom),
        child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          TextField(
              controller: _text, autofocus: true, minLines: 2, maxLines: 5, maxLength: 1000,
              decoration: const InputDecoration(labelText: 'Qué debo recordar')),
          DropdownButtonFormField<String>(
            initialValue: _kind, dropdownColor: C.surface, decoration: const InputDecoration(labelText: 'Tipo'),
            items: [for (final e in memoryKinds.entries) DropdownMenuItem(value: e.key, child: Text(e.value))],
            onChanged: (v) => _kind = v!,
          ),
          const SizedBox(height: 18),
          FilledButton(onPressed: _save, child: const Text('Guardar')),
        ]),
      );
}
