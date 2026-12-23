import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../core/assistant.dart';
import '../core/theme.dart';
import 'core_view.dart';
import 'history.dart';
import 'providers_screen.dart';
import 'settings.dart';
import 'widgets.dart';

class Home extends ConsumerStatefulWidget {
  const Home({super.key, required this.onSignOut});
  final VoidCallback onSignOut;
  @override
  ConsumerState<Home> createState() => _HomeState();
}

class _HomeState extends ConsumerState<Home> {
  final _text = TextEditingController();
  final _focus = FocusNode();
  bool _typing = false;

  @override
  void dispose() {
    _text.dispose();
    _focus.dispose();
    super.dispose();
  }

  void _push(Widget w) => Navigator.push(context, MaterialPageRoute<void>(builder: (_) => w));

  void _toggleTyping() {
    setState(() => _typing = !_typing);
    _typing ? _focus.requestFocus() : _focus.unfocus();
  }

  void _send() {
    final a = ref.read(assistantProvider.notifier);
    if (ref.read(assistantProvider).live) a.stopVoice();
    if (a.sendText(_text.text)) {
      _text.clear();
    } else if (_text.text.trim().isNotEmpty) {
      toast(context, 'Sin conexión con el servidor.');
    }
    _focus.requestFocus();
  }

  @override
  Widget build(BuildContext context) {
    final s = ref.watch(assistantProvider), a = ref.read(assistantProvider.notifier);
    ref.listen(assistantProvider.select((s) => s.notice), (_, n) {
      if (n != null) toast(context, n);
    });
    final keyboard = MediaQuery.viewInsetsOf(context).bottom > 0;

    return Scaffold(
      body: Stack(children: [
        Positioned.fill(
          child: Semantics(
            button: true, label: s.voiceOn ? 'Núcleo. Toca para interrumpir o terminar' : 'Núcleo. Toca para conversar',
            child: GestureDetector(
              behavior: HitTestBehavior.opaque, onTap: _typing && !s.voiceOn && (s.phase == Phase.idle || s.phase == Phase.offline) ? _toggleTyping : a.talk,
              child: CoreView(phase: s.phase, level: a.level, center: Alignment(0, keyboard ? -.5 : -.24)),
            ),
          ),
        ),
        SafeArea(
          child: Column(children: [
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
              child: Row(children: [
                IconButton(
                    tooltip: 'Historial', icon: const Icon(Icons.history_rounded, color: C.dim),
                    onPressed: () => _push(const HistoryScreen())),
                Expanded(
                    child: Text('orvian', textAlign: TextAlign.center,
                        style: outfit(size: 19, weight: FontWeight.w300, spacing: 6))),
                IconButton(
                    tooltip: 'Configuración', icon: const Icon(Icons.tune_rounded, color: C.dim),
                    onPressed: () => _push(SettingsScreen(onSignOut: widget.onSignOut))),
              ]),
            ),
            const Spacer(),
            _Status(s),
            const SizedBox(height: 14),
            ConstrainedBox(
              constraints: BoxConstraints(maxHeight: MediaQuery.sizeOf(context).height * .25, maxWidth: 620),
              child: _Caption(s, onOpen: () => _push(const TranscriptScreen()), onFix: () => _push(const ProvidersScreen())),
            ),
            const SizedBox(height: 14),
            AnimatedSwitcher(
              duration: const Duration(milliseconds: 260),
              child: s.confirm != null
                  ? _Confirm(s.confirm!, a.answerConfirm)
                  : _typing
                      ? _Composer(_text, _focus, _send, _toggleTyping)
                      : _Controls(s, onTalk: a.talk, onType: _toggleTyping,
                          onNew: s.messages.isEmpty ? null : a.newConversation),
            ),
            const SizedBox(height: 18),
          ]),
        ),
      ]),
    );
  }
}

class _Status extends StatelessWidget {
  const _Status(this.s);
  final AssistantState s;

  @override
  Widget build(BuildContext context) {
    final label = s.activity ??
        switch (s.phase) {
          Phase.offline => 'Conectando con el servidor',
          Phase.idle => 'Disponible',
          Phase.listening => 'Escuchando',
          Phase.thinking => 'Pensando',
          Phase.speaking => s.voiceOn ? 'Hablando' : 'Respondiendo',
        };
    return Semantics(
      liveRegion: true,
      child: AnimatedSwitcher(
        duration: const Duration(milliseconds: 300),
        child: Text(label, key: ValueKey(label), style: const TextStyle(color: C.dim, fontSize: 15)),
      ),
    );
  }
}

/// Lo último dicho. El historial completo queda a un toque, sin competir con el núcleo.
class _Caption extends StatelessWidget {
  const _Caption(this.s, {required this.onOpen, required this.onFix});
  final AssistantState s;
  final VoidCallback onOpen, onFix;

  @override
  Widget build(BuildContext context) {
    if (s.error != null) {
      final fix = s.errorCode == 'no_provider' || s.errorCode == 'provider_auth';
      return Column(mainAxisSize: MainAxisSize.min, children: [
        Padding(
            padding: const EdgeInsets.symmetric(horizontal: 28),
            child: Text(s.error!, textAlign: TextAlign.center, style: const TextStyle(color: C.danger, fontSize: 16))),
        if (fix) TextButton(onPressed: onFix, child: const Text('Elegir proveedor')),
      ]);
    }
    if (s.partial.isNotEmpty) {
      return Padding(
          padding: const EdgeInsets.symmetric(horizontal: 28),
          child: Text(s.partial, textAlign: TextAlign.center, style: const TextStyle(fontSize: 19, color: C.dim)));
    }
    if (s.messages.isEmpty) return const SizedBox.shrink();
    final m = s.messages.last;
    return SingleChildScrollView(
      reverse: s.phase == Phase.speaking,
      padding: const EdgeInsets.symmetric(horizontal: 28),
      child: Column(children: [
        GestureDetector(
          onTap: onOpen,
          child: RichReply(m.text, align: TextAlign.center, style: outfit(
              size: m.text.length > 220 ? 16 : 19, height: 1.45, weight: FontWeight.w300,
              color: m.role == 'user' ? C.dim : C.text)),
        ),
        ActionsTaken(m.actions),
        if (m.sources.isNotEmpty) Padding(padding: const EdgeInsets.only(top: 10), child: Sources(m.sources)),
      ]),
    );
  }
}

class _Controls extends StatelessWidget {
  const _Controls(this.s, {required this.onTalk, required this.onType, this.onNew});
  final AssistantState s;
  final VoidCallback onTalk, onType;
  final VoidCallback? onNew;

  @override
  Widget build(BuildContext context) {
    final busy = !s.voiceOn && (s.phase == Phase.thinking || s.phase == Phase.speaking);
    final on = s.voiceOn || busy;
    // Con la voz del teléfono, el primer toque interrumpe; escuchando, termina
    final (icon, label) = !s.voiceOn
        ? (busy ? (Icons.stop_rounded, 'Detener') : (Icons.mic_none_rounded, 'Conversar'))
        : (!s.live && s.phase != Phase.listening ? (Icons.front_hand_outlined, 'Interrumpir') : (Icons.close_rounded, 'Terminar'));
    return Row(mainAxisAlignment: MainAxisAlignment.center, children: [
      SizedBox(
          width: 56,
          child: onNew == null ? null : IconButton(
              tooltip: 'Nueva conversación', onPressed: onNew, icon: const Icon(Icons.add_rounded, color: C.dim))),
      const SizedBox(width: 22),
      Semantics(
        button: true, label: label,
        child: Tooltip(
          message: label,
          child: InkResponse(
            radius: 48,
            onTap: () {
              HapticFeedback.lightImpact();
              onTalk();
            },
            child: AnimatedContainer(
              duration: const Duration(milliseconds: 350), width: 76, height: 76,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                color: on ? C.accent.withValues(alpha: .16) : C.surface.withValues(alpha: .7),
                border: Border.all(color: on ? C.accent : C.line, width: 1.2),
              ),
              child: Icon(icon, size: 30, color: C.text),
            ),
          ),
        ),
      ),
      const SizedBox(width: 22),
      SizedBox(
          width: 56,
          child: IconButton(
              tooltip: 'Escribir', onPressed: onType, icon: const Icon(Icons.keyboard_alt_outlined, color: C.dim))),
    ]);
  }
}

class _Composer extends StatelessWidget {
  const _Composer(this.text, this.focus, this.onSend, this.onClose);
  final TextEditingController text;
  final FocusNode focus;
  final VoidCallback onSend, onClose;

  @override
  Widget build(BuildContext context) => ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 640),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12),
          child: Row(crossAxisAlignment: CrossAxisAlignment.end, children: [
            IconButton(tooltip: 'Volver a la voz', onPressed: onClose, icon: const Icon(Icons.mic_none_rounded, color: C.dim)),
            Expanded(
              child: TextField(
                controller: text, focusNode: focus, minLines: 1, maxLines: 5, textInputAction: TextInputAction.send,
                onSubmitted: (_) => onSend(), textCapitalization: TextCapitalization.sentences,
                decoration: const InputDecoration(hintText: 'Escribe a Orvian'),
              ),
            ),
            IconButton(tooltip: 'Enviar', onPressed: onSend, icon: const Icon(Icons.arrow_upward_rounded, color: C.accent)),
          ]),
        ),
      );
}

class _Confirm extends StatelessWidget {
  const _Confirm(this.c, this.onAnswer);
  final ConfirmRequest c;
  final void Function(bool) onAnswer;

  @override
  Widget build(BuildContext context) => ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 460),
        child: Container(
          margin: const EdgeInsets.symmetric(horizontal: 20), padding: const EdgeInsets.all(20),
          decoration: BoxDecoration(
              color: C.surface, borderRadius: BorderRadius.circular(22), border: Border.all(color: C.accent.withValues(alpha: .5))),
          child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(c.title, style: const TextStyle(fontSize: 18)),
            const SizedBox(height: 8),
            ConstrainedBox(
              constraints: const BoxConstraints(maxHeight: 160),
              child: SingleChildScrollView(
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  for (final d in c.details)
                    Padding(padding: const EdgeInsets.only(bottom: 4), child: Text(d, style: const TextStyle(color: C.dim))),
                ]),
              ),
            ),
            const SizedBox(height: 14),
            Row(children: [
              Expanded(child: OutlinedButton(onPressed: () => onAnswer(false), child: const Text('No'))),
              const SizedBox(width: 12),
              Expanded(
                  child: FilledButton(
                      style: FilledButton.styleFrom(minimumSize: const Size(48, 48)),
                      onPressed: () => onAnswer(true), child: const Text('Confirmar'))),
            ]),
          ]),
        ),
      );
}
