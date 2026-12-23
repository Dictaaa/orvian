import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../core/api.dart';
import '../core/assistant.dart';
import '../core/theme.dart';
import 'widgets.dart';

String shortDate(String iso) {
  final d = DateTime.parse(iso).toLocal(), n = DateTime.now();
  final days = DateTime(n.year, n.month, n.day).difference(DateTime(d.year, d.month, d.day)).inDays;
  final hm = '${d.hour.toString().padLeft(2, '0')}:${d.minute.toString().padLeft(2, '0')}';
  return days == 0 ? 'Hoy, $hm' : days == 1 ? 'Ayer, $hm' : '${d.day}/${d.month}/${d.year}';
}

class HistoryScreen extends ConsumerStatefulWidget {
  const HistoryScreen({super.key});
  @override
  ConsumerState<HistoryScreen> createState() => _HistoryScreenState();
}

class _HistoryScreenState extends ConsumerState<HistoryScreen> {
  List<Map<String, dynamic>>? _items;
  Object? _error;
  String _q = '';
  Timer? _wait;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    _wait?.cancel();
    super.dispose();
  }

  Future<void> _load() async {
    final q = _q;
    try {
      final r = await ref.read(apiProvider).call('GET', '/v1/conversations?q=${Uri.encodeQueryComponent(q)}') as List;
      if (mounted && q == _q) {
        setState(() {
          _items = r.cast();
          _error = null;
        });
      }
    } on ApiException catch (e) {
      if (mounted) setState(() => _error = e);
    }
  }

  Future<void> _delete(Map<String, dynamic> c) async {
    if (!await confirmDialog(context, 'Borrar conversación', 'Se borrará «${c['title']}». Lo que Orvian ya aprendió de ella '
        'sigue en Memoria.', 'Borrar')) {
      return;
    }
    if (!mounted) return;
    await attempt(context, () => ref.read(apiProvider).call('DELETE', '/v1/conversations/${c['id']}'));
    if (ref.read(assistantProvider).conversationId == c['id']) ref.read(assistantProvider.notifier).newConversation();
    _load();
  }

  @override
  Widget build(BuildContext context) => AppPage(
        title: 'Historial',
        child: Column(children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 8, 20, 12),
            child: TextField(
              decoration: const InputDecoration(
                  hintText: 'Buscar en las conversaciones', prefixIcon: Icon(Icons.search_rounded, color: C.dim)),
              onChanged: (v) {
                _q = v;
                _wait?.cancel();
                _wait = Timer(const Duration(milliseconds: 300), _load);
              },
            ),
          ),
          Expanded(
            child: _error != null
                ? Retry(_error!, _load)
                : _items == null
                    ? const Center(child: CircularProgressIndicator(strokeWidth: 2))
                    : _items!.isEmpty
                        ? Center(child: Text(_q.isEmpty ? 'Aquí aparecerán tus conversaciones.' : 'Sin resultados.',
                            style: const TextStyle(color: C.dim)))
                        : ListView.builder(
                            itemCount: _items!.length,
                            itemBuilder: (_, i) {
                              final c = _items![i];
                              return ListTile(
                                contentPadding: const EdgeInsets.symmetric(horizontal: 24, vertical: 4),
                                title: Text('${c['title']}', maxLines: 1, overflow: TextOverflow.ellipsis),
                                subtitle: Text(shortDate('${c['updated_at']}'), style: const TextStyle(color: C.dim)),
                                trailing: IconButton(
                                    tooltip: 'Borrar', icon: const Icon(Icons.delete_outline_rounded, color: C.dim),
                                    onPressed: () => _delete(c)),
                                onTap: () async {
                                  final ok = await attempt(context,
                                      () => ref.read(assistantProvider.notifier).openConversation('${c['id']}'));
                                  if (ok && context.mounted) {
                                    Navigator.pushReplacement(
                                        context, MaterialPageRoute<void>(builder: (_) => const TranscriptScreen()));
                                  }
                                },
                              );
                            }),
          ),
        ]),
      );
}

/// Conversación completa. Volver atrás permite continuarla.
class TranscriptScreen extends ConsumerWidget {
  const TranscriptScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final messages = ref.watch(assistantProvider.select((s) => s.messages));
    return AppPage(
      title: 'Conversación',
      child: ListView.builder(
        reverse: true, padding: const EdgeInsets.fromLTRB(24, 12, 24, 32), itemCount: messages.length,
        itemBuilder: (_, i) {
          final m = messages[messages.length - 1 - i], mine = m.role == 'user';
          return Padding(
            padding: const EdgeInsets.only(top: 22),
            child: Column(crossAxisAlignment: mine ? CrossAxisAlignment.end : CrossAxisAlignment.start, children: [
              Padding(
                padding: EdgeInsets.only(left: mine ? 56 : 0),
                child: SelectionArea(
                  child: RichReply(m.text, align: mine ? TextAlign.end : TextAlign.start,
                      style: TextStyle(fontSize: 16.5, height: 1.5, color: mine ? C.accent : C.text)),
                ),
              ),
              ActionsTaken(m.actions),
              if (m.sources.isNotEmpty) Padding(padding: const EdgeInsets.only(top: 10), child: Sources(m.sources)),
            ]),
          );
        },
      ),
    );
  }
}
