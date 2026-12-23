import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:url_launcher/url_launcher.dart';

import '../core/api.dart';
import '../core/theme.dart';

Future<void> openLink(String url) async {
  final u = Uri.tryParse(url);
  if (u != null && (u.isScheme('https') || u.isScheme('http'))) {
    await launchUrl(u, mode: LaunchMode.externalApplication);
  }
}

void toast(BuildContext context, String text) => ScaffoldMessenger.of(context)
  ..hideCurrentSnackBar()
  ..showSnackBar(SnackBar(content: Text(text)));

/// Ejecuta una operación contra el servidor y muestra el motivo si falla.
Future<bool> attempt(BuildContext context, Future<void> Function() f) async {
  try {
    await f();
    return true;
  } on ApiException catch (e) {
    if (context.mounted) toast(context, e.message);
    return false;
  }
}

Future<bool> confirmDialog(BuildContext context, String title, String body, String action) async =>
    await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        title: Text(title),
        content: Text(body, style: const TextStyle(color: C.dim)),
        actions: [
          TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Cancelar')),
          TextButton(
              onPressed: () => Navigator.pop(c, true), child: Text(action, style: const TextStyle(color: C.danger))),
        ],
      ),
    ) ??
    false;

/// Negrita y enlaces, lo único que el asistente usa con frecuencia al escribir.
class RichReply extends StatefulWidget {
  const RichReply(this.text, {super.key, this.style, this.align = TextAlign.start});
  final String text;
  final TextStyle? style;
  final TextAlign align;

  @override
  State<RichReply> createState() => _RichReplyState();
}

class _RichReplyState extends State<RichReply> {
  static final _re = RegExp(r'\[([^\]]+)\]\((https?://[^)\s]+)\)|\*\*([^*]+)\*\*');
  final _taps = <TapGestureRecognizer>[];

  @override
  void dispose() {
    for (final t in _taps) {
      t.dispose();
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    for (final t in _taps) {
      t.dispose();
    }
    _taps.clear();
    final text = widget.text.replaceAll(RegExp(r'^#{1,4} ', multiLine: true), '');
    final spans = <InlineSpan>[];
    var from = 0;
    for (final m in _re.allMatches(text)) {
      spans.add(TextSpan(text: text.substring(from, m.start)));
      if (m[3] != null) {
        spans.add(TextSpan(text: m[3], style: outfit(weight: FontWeight.w600)));
      } else {
        final tap = TapGestureRecognizer()..onTap = () => openLink(m[2]!);
        _taps.add(tap);
        spans.add(TextSpan(
            text: m[1], recognizer: tap,
            style: const TextStyle(color: C.accent, decoration: TextDecoration.underline, decorationColor: C.line)));
      }
      from = m.end;
    }
    spans.add(TextSpan(text: text.substring(from)));
    return Text.rich(TextSpan(children: spans), style: widget.style, textAlign: widget.align);
  }
}

class Sources extends StatelessWidget {
  const Sources(this.items, {super.key});
  final List<Map<String, dynamic>> items;

  @override
  Widget build(BuildContext context) => SizedBox(
        height: 48,
        child: ListView.separated(
          scrollDirection: Axis.horizontal, shrinkWrap: true, padding: const EdgeInsets.symmetric(horizontal: 4),
          itemCount: items.length, separatorBuilder: (_, _) => const SizedBox(width: 8),
          itemBuilder: (_, i) {
            final s = items[i], video = s['kind'] == 'video';
            final where = Uri.tryParse('${s['url']}')?.host.replaceFirst('www.', '') ?? '';
            return ActionChip(
              backgroundColor: C.surface.withValues(alpha: .8), side: const BorderSide(color: C.line),
              avatar: Icon(video ? Icons.play_arrow_rounded : Icons.link_rounded, size: 18, color: C.accent),
              label: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 210),
                child: Text(video ? '${s['title']}' : where, overflow: TextOverflow.ellipsis),
              ),
              tooltip: '${s['title']}', onPressed: () => openLink('${s['url']}'),
            );
          },
        ),
      );
}

/// Resultado real de las acciones en el teléfono.
class ActionsTaken extends StatelessWidget {
  const ActionsTaken(this.items, {super.key});
  final List<Map<String, dynamic>> items;

  @override
  Widget build(BuildContext context) => Column(children: [
        for (final a in items)
          Padding(
            padding: const EdgeInsets.only(top: 6),
            child: Row(mainAxisSize: MainAxisSize.min, children: [
              Icon(
                switch (a['status']) {
                  'done' => Icons.check_circle_outline_rounded,
                  'needs_user' => Icons.touch_app_outlined,
                  _ => Icons.error_outline_rounded,
                },
                size: 17,
                color: switch (a['status']) { 'done' => C.ok, 'needs_user' => C.accent, _ => C.danger },
              ),
              const SizedBox(width: 8),
              Flexible(
                child: Text(
                    '${a['label']} · ${switch (a['status']) {
                      'done' => 'hecho',
                      'needs_user' => 'falta tu toque final',
                      'unknown' => 'sin confirmar',
                      _ => 'no se pudo',
                    }}',
                    style: const TextStyle(color: C.dim, fontSize: 13)),
              ),
            ]),
          ),
      ]);
}

class Section extends StatelessWidget {
  const Section(this.title, this.children, {super.key});
  final String title;
  final List<Widget> children;

  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.only(bottom: 26),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          if (title.isNotEmpty) Padding(
            padding: const EdgeInsets.only(left: 4, bottom: 10),
            child: Text(title, style: const TextStyle(color: C.dim, fontSize: 14)),
          ),
          Material(
            color: C.surface, borderRadius: BorderRadius.circular(18), clipBehavior: Clip.antiAlias,
            child: Column(children: children),
          ),
        ]),
      );
}

/// Contenido de anchura cómoda también en tableta.
class AppPage extends StatelessWidget {
  const AppPage({super.key, required this.title, required this.child, this.actions});
  final String title;
  final Widget child;
  final List<Widget>? actions;

  @override
  Widget build(BuildContext context) => Scaffold(
        appBar: AppBar(title: Text(title), actions: actions),
        body: SafeArea(
            child: Center(child: ConstrainedBox(constraints: const BoxConstraints(maxWidth: 640), child: child))),
      );
}

class Retry extends StatelessWidget {
  const Retry(this.error, this.onRetry, {super.key});
  final Object error;
  final VoidCallback onRetry;

  @override
  Widget build(BuildContext context) => Center(
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          Text('$error', textAlign: TextAlign.center, style: const TextStyle(color: C.dim)),
          const SizedBox(height: 16),
          OutlinedButton(onPressed: onRetry, child: const Text('Reintentar')),
        ]),
      );
}
