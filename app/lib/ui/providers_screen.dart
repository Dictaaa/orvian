import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../core/api.dart';
import '../core/theme.dart';
import 'widgets.dart';

final providersProvider = FutureProvider<List<Map<String, dynamic>>>(
    (ref) async => (await ref.watch(apiProvider).call('GET', '/v1/providers') as List).cast(),
    retry: (_, _) => null);

class ProvidersScreen extends StatelessWidget {
  const ProvidersScreen({super.key});
  @override
  Widget build(BuildContext context) =>
      const AppPage(title: 'Cerebro', child: Padding(padding: EdgeInsets.all(20), child: ProvidersBody()));
}

class ProvidersBody extends ConsumerWidget {
  const ProvidersBody({super.key});

  Future<void> _setBrain(BuildContext context, WidgetRef ref, String slot, Map<String, String>? brain) async {
    await attempt(context, () => ref.read(apiProvider).call('PATCH', '/v1/me/prefs', {slot: brain}));
    ref.invalidate(meProvider);
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final list = ref.watch(providersProvider), me = ref.watch(meProvider);
    if (list.hasError || me.hasError) {
      return Retry(list.error ?? me.error!, () {
        ref.invalidate(providersProvider);
        ref.invalidate(meProvider);
      });
    }
    if (!list.hasValue || !me.hasValue) return const Center(child: CircularProgressIndicator(strokeWidth: 2));
    final all = list.value!, prefs = me.value!['prefs'] as Map<String, dynamic>;
    final active = (me.value!['active_brains'] as List).cast<Map<String, dynamic>>();
    final ready = all.where((p) => p['key'] != null).toList();

    Widget slot(String key, String title, String empty) {
      final b = prefs[key] as Map<String, dynamic>?;
      final p = all.where((p) => p['id'] == b?['provider']).firstOrNull;
      return ListTile(
        title: Text(title),
        subtitle: Text(b == null ? empty : '${p?['name']} · ${b['model']}', style: const TextStyle(color: C.dim)),
        trailing: const Icon(Icons.chevron_right_rounded, color: C.dim),
        onTap: ready.isEmpty
            ? () => toast(context, 'Añade primero la clave de un proveedor.')
            : () async {
                final r = await showModalBottomSheet<Map<String, String>>(
                    context: context, isScrollControlled: true,
                    builder: (_) => _ModelPicker(ready, optional: key == 'fallback' && b != null));
                if (r != null && context.mounted) await _setBrain(context, ref, key, r.isEmpty ? null : r);
              },
      );
    }

    return ListView(children: [
      if (active.isEmpty)
        const _Advisor()
      else
        Section('Activo ahora: ${active.first['provider_name']} · ${active.first['model']}', [
          slot('primary', 'Principal', 'Automático'),
          slot('fallback', 'Alternativo', 'Ninguno. Entra en acción si el principal falla.'),
        ]),
      Section('Claves', [
        for (final p in all)
          ListTile(
            title: Text('${p['name']}'),
            subtitle: Text(
                switch (p['key']) {
                  'own' => 'Tu clave ${p['key_hint']}, cifrada en el servidor',
                  'server' => 'Clave del servidor',
                  _ => 'Sin clave',
                },
                style: const TextStyle(color: C.dim)),
            trailing: Icon(p['key'] == null ? Icons.add_rounded : Icons.check_rounded,
                color: p['key'] == null ? C.accent : C.ok),
            onTap: () async {
              await showModalBottomSheet<void>(
                  context: context, isScrollControlled: true, builder: (_) => _KeySheet(p));
              ref.invalidate(providersProvider);
              ref.invalidate(meProvider);
            },
          ),
      ]),
      if (active.isNotEmpty) const _Advisor(),
    ]);
  }
}

/// Recomendación según prioridades.
class _Advisor extends ConsumerStatefulWidget {
  const _Advisor();
  @override
  ConsumerState<_Advisor> createState() => _AdvisorState();
}

class _AdvisorState extends ConsumerState<_Advisor> {
  String? _priority;
  Map<String, dynamic>? _result;

  Future<void> _ask(String p) async {
    setState(() => _priority = p);
    await attempt(context, () async {
      final r = await ref.read(apiProvider).call('GET', '/v1/providers/recommend?priority=$p') as Map<String, dynamic>;
      if (mounted && _priority == p) setState(() => _result = r);
    });
  }

  @override
  Widget build(BuildContext context) => Section('¿Cuál me conviene?', [
        Padding(
          padding: const EdgeInsets.all(16),
          child: SizedBox(width: double.infinity, child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Wrap(spacing: 8, runSpacing: 8, children: [
              for (final (id, name) in const [
                ('quality', 'La mejor calidad'), ('balance', 'Equilibrio'), ('budget', 'Gastar poco'), ('free', 'Gratis'),
              ])
                ChoiceChip(
                    label: Text(name), selected: _priority == id, onSelected: (_) => _ask(id), showCheckmark: false,
                    backgroundColor: C.bg, side: const BorderSide(color: C.line)),
            ]),
            if (_result case final r?) ...[
              const SizedBox(height: 16),
              Text('${r['model']}', style: const TextStyle(fontSize: 18)),
              const SizedBox(height: 6),
              Text('${r['why']}', style: const TextStyle(color: C.dim)),
              for (final n in r['notes'] as List)
                Padding(padding: const EdgeInsets.only(top: 8), child: Text('$n', style: const TextStyle(color: C.dim))),
            ],
          ])),
        ),
      ]);
}

class _KeySheet extends ConsumerStatefulWidget {
  const _KeySheet(this.provider);
  final Map<String, dynamic> provider;
  @override
  ConsumerState<_KeySheet> createState() => _KeySheetState();
}

class _KeySheetState extends ConsumerState<_KeySheet> {
  final _key = TextEditingController();
  bool _busy = false;
  String? _error;

  @override
  void dispose() {
    _key.dispose();
    super.dispose();
  }

  Future<void> _run(Future<void> Function(Api) f) async {
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await f(ref.read(apiProvider));
      if (mounted) Navigator.pop(context);
    } on ApiException catch (e) {
      if (mounted) setState(() => _error = e.message);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final p = widget.provider, path = '/v1/providers/${p['id']}/key';
    return Padding(
      padding: EdgeInsets.fromLTRB(24, 0, 24, 24 + MediaQuery.viewInsetsOf(context).bottom),
      child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Text('${p['name']}', style: const TextStyle(fontSize: 22)),
        const SizedBox(height: 8),
        const Text('La clave se comprueba, se cifra y se guarda en el servidor. No queda en el teléfono.',
            style: TextStyle(color: C.dim)),
        const SizedBox(height: 18),
        TextField(
            controller: _key, obscureText: true, autocorrect: false, enableSuggestions: false,
            decoration: InputDecoration(labelText: 'Clave API', errorText: _error, errorMaxLines: 3)),
        const SizedBox(height: 16),
        FilledButton(
            onPressed: _busy ? null : () => _run((api) => api.call('PUT', path, {'key': _key.text.trim()})),
            child: Text(_busy ? 'Comprobando…' : 'Guardar clave')),
        TextButton(onPressed: () => openLink('${p['key_url']}'), child: const Text('Conseguir una clave')),
        if (p['key'] == 'own')
          TextButton(
              onPressed: _busy ? null : () => _run((api) => api.call('DELETE', path)),
              child: const Text('Quitar mi clave', style: TextStyle(color: C.danger))),
      ]),
    );
  }
}

class _ModelPicker extends ConsumerStatefulWidget {
  const _ModelPicker(this.providers, {required this.optional});
  final List<Map<String, dynamic>> providers;
  final bool optional;
  @override
  ConsumerState<_ModelPicker> createState() => _ModelPickerState();
}

class _ModelPickerState extends ConsumerState<_ModelPicker> {
  final _more = <String, List<String>>{};

  @override
  Widget build(BuildContext context) => SafeArea(
        child: ConstrainedBox(
          constraints: BoxConstraints(maxHeight: MediaQuery.sizeOf(context).height * .75),
          child: ListView(shrinkWrap: true, padding: const EdgeInsets.only(bottom: 16), children: [
            if (widget.optional)
              ListTile(
                  title: const Text('Sin alternativo'), onTap: () => Navigator.pop(context, <String, String>{})),
            for (final p in widget.providers) ...[
              Padding(
                  padding: const EdgeInsets.fromLTRB(16, 14, 16, 4),
                  child: Text('${p['name']}', style: const TextStyle(color: C.dim))),
              for (final m in (p['models'] as List).cast<Map<String, dynamic>>())
                ListTile(
                  title: Text('${m['name']}'),
                  subtitle: Text('${m['about']} · ${m['input_usd']} \$ / ${m['output_usd']} \$ por millón de tokens',
                      style: const TextStyle(color: C.dim)),
                  onTap: () => Navigator.pop(context, {'provider': '${p['id']}', 'model': '${m['id']}'}),
                ),
              if (_more[p['id']] case final ids?)
                for (final id in ids)
                  ListTile(dense: true, title: Text(id),
                      onTap: () => Navigator.pop(context, {'provider': '${p['id']}', 'model': id}))
              else
                ListTile(
                  dense: true, leading: const Icon(Icons.expand_more_rounded, color: C.dim),
                  title: const Text('Ver todos los que admite mi clave', style: TextStyle(color: C.dim)),
                  onTap: () => attempt(context, () async {
                    final r = await ref.read(apiProvider).call('GET', '/v1/providers/${p['id']}/models') as List;
                    if (mounted) setState(() => _more['${p['id']}'] = r.cast());
                  }),
                ),
            ],
          ]),
        ),
      );
}
