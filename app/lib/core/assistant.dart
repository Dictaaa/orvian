import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_timezone/flutter_timezone.dart';

import '../device/device_actions.dart';
import '../device/notifications.dart';
import '../voice/device_voice.dart';
import '../voice/live_voice.dart';
import '../voice/reply_reader.dart';
import '../voice/voice_engine.dart';
import 'api.dart';
import 'realtime.dart';

enum Phase { offline, idle, listening, thinking, speaking }

class ChatMessage {
  const ChatMessage(this.role, this.text, {this.sources = const [], this.actions = const []});
  final String role, text;
  final List<Map<String, dynamic>> sources, actions;

  static List<Map<String, dynamic>> maps(Object? v) =>
      (v as List? ?? const []).map((e) => Map<String, dynamic>.from(e as Map)).toList();

  ChatMessage copyWith({String? text, List<Map<String, dynamic>>? sources, List<Map<String, dynamic>>? actions}) =>
      ChatMessage(role, text ?? this.text, sources: sources ?? this.sources, actions: actions ?? this.actions);
}

class ConfirmRequest {
  const ConfirmRequest(this.id, this.title, this.details);
  final String id, title;
  final List<String> details;
}

class AssistantState {
  const AssistantState({
    this.phase = Phase.offline, this.online = false, this.messages = const [], this.conversationId, this.activity,
    this.confirm, this.voiceOn = false, this.live = false, this.partial = '', this.error, this.errorCode, this.notice,
  });
  final Phase phase;
  final bool online, voiceOn, live;
  final List<ChatMessage> messages;
  final String? conversationId, activity, error, errorCode, notice;
  final String partial;
  final ConfirmRequest? confirm;

  AssistantState copyWith({
    Phase? phase, bool? online, bool? voiceOn, bool? live, List<ChatMessage>? messages, String? partial,
    String? Function()? conversationId, String? Function()? activity, String? Function()? error,
    String? Function()? errorCode, String? Function()? notice, ConfirmRequest? Function()? confirm,
  }) =>
      AssistantState(
        phase: phase ?? this.phase, online: online ?? this.online, voiceOn: voiceOn ?? this.voiceOn,
        live: live ?? this.live, messages: messages ?? this.messages, partial: partial ?? this.partial,
        conversationId: conversationId != null ? conversationId() : this.conversationId,
        activity: activity != null ? activity() : this.activity,
        error: error != null ? error() : this.error,
        errorCode: errorCode != null ? errorCode() : this.errorCode,
        notice: notice != null ? notice() : this.notice,
        confirm: confirm != null ? confirm() : this.confirm,
      );
}

final notificationsProvider = Provider((ref) => Notifications());
final assistantProvider = NotifierProvider<Assistant, AssistantState>(Assistant.new);

/// Une el canal en tiempo real, la voz y las acciones del teléfono en un único estado para la interfaz.
class Assistant extends Notifier<AssistantState> implements VoiceHost {
  late Api _api;
  late Notifications _notifications;
  late DeviceActions _device;
  late Realtime _rt;
  VoiceEngine? _voice;
  ReplyReader? _reader; // lee las respuestas a mensajes escritos, fuera de una charla por voz
  ProviderSubscription<AsyncValue<Map<String, dynamic>>>? _me; // mantiene cargadas las preferencias
  bool _starting = false;

  /// Amplitud de voz para el núcleo (fuera del estado: cambia muchas veces por segundo).
  final ValueNotifier<double> level = ValueNotifier(0);

  @override
  AssistantState build() {
    _api = ref.read(apiProvider);
    _notifications = ref.read(notificationsProvider);
    _device = DeviceActions(_notifications);
    _rt = Realtime(_api, hello: _hello, onEvent: handle, onOnline: _onOnline);
    ref.onDispose(() {
      _rt.close();
      _voice?.stop();
      _reader?.dispose();
    });
    return const AssistantState();
  }

  Future<Map<String, dynamic>> _hello() async {
    String zone = 'UTC';
    try {
      zone = (await FlutterTimezone.getLocalTimezone()).identifier;
    } catch (_) {
      // Sin zona horaria el servidor usa UTC
    }
    return {
      'platform': host.name, 'timezone': zone, 'capabilities': _device.capabilities.toList(),
      'unsupported': _device.unsupported,
    };
  }

  void connect() => _rt.open();
  void resume() => _rt.nudge();

  Future<void> disconnect() async {
    _hush();
    _me?.close();
    _me = null;
    await stopVoice();
    _rt.close();
    state = const AssistantState();
  }

  void _onOnline(bool on) {
    if (!ref.mounted) return;
    if (on) {
      _me ??= ref.listen(meProvider, (_, _) {});
      state = state.copyWith(online: true, phase: Phase.idle, error: () => null, errorCode: () => null);
      _syncReminders();
    } else {
      _releaseVoice();
      _hush();
      state = state.copyWith(
          online: false, phase: Phase.offline, voiceOn: false, live: false, activity: () => null, confirm: () => null);
    }
  }

  Future<void> _syncReminders() async {
    try {
      await _notifications.sync(await _api.call('GET', '/v1/tasks') as List);
    } catch (e) {
      debugPrint('No se pudieron sincronizar los recordatorios: $e');
    }
  }

  // --- Conversación ---------------------------------------------------------

  void newConversation() {
    _hush();
    if (state.voiceOn) stopVoice();
    _rt.send({'type': 'cancel'});
    state = AssistantState(online: state.online, phase: state.online ? Phase.idle : Phase.offline);
  }

  Future<void> openConversation(String id) async {
    _hush();
    await stopVoice();
    _rt.send({'type': 'cancel'});
    final c = await _api.call('GET', '/v1/conversations/$id') as Map<String, dynamic>;
    state = AssistantState(
      online: state.online, phase: state.online ? Phase.idle : Phase.offline, conversationId: id,
      messages: [
        for (final m in c['messages'] as List)
          ChatMessage(m['role'] as String, m['text'] as String,
              sources: ChatMessage.maps(m['meta']?['sources']), actions: ChatMessage.maps(m['meta']?['actions'])),
      ],
    );
  }

  void _hush() {
    _reader?.dispose();
    _reader = null;
  }

  Future<Uint8List> Function(String)? _naturalVoice(Map? me) =>
      me == null || (me['speech']?['available'] == true && me['prefs']['voice_mode'] != 'device') ? _api.speech : null;

  void _readTyped() {
    final voice = _voice;
    if (voice is DeviceVoice) {
      voice.onTyped();
      return;
    }
    final me = ref.read(meProvider).value;
    if (voice != null || me?['prefs']['read_aloud'] == false) return;
    _reader = ReplyReader(level, synthesize: _naturalVoice(me), onSpeaking: () {}, onNotice: onVoiceNotice, onFinished: () {
      if (!state.voiceOn && state.phase == Phase.speaking) state = state.copyWith(phase: Phase.idle);
    });
  }

  bool sendText(String text, {bool spoken = false}) {
    if (text.trim().isEmpty || !state.online) return false;
    state = state.copyWith(
      messages: [...state.messages, ChatMessage('user', text.trim())], phase: Phase.thinking, partial: '',
      error: () => null, errorCode: () => null, notice: () => null, activity: () => null,
    );
    _hush();
    if (!spoken) _readTyped();
    _rt.send({'type': 'user_message', 'text': text.trim(), 'conversation_id': state.conversationId, 'spoken': spoken});
    return true;
  }

  void cancel() {
    _hush();
    _rt.send({'type': 'cancel'});
    state = state.copyWith(phase: state.online ? Phase.idle : Phase.offline, activity: () => null, confirm: () => null);
  }

  void answerConfirm(bool approved) {
    final c = state.confirm;
    if (c == null) return;
    _rt.send({'type': 'result', 'id': c.id, 'result': {'approved': approved}});
    state = state.copyWith(confirm: () => null);
  }

  void _append(String delta) {
    final m = [...state.messages];
    if (m.isEmpty || m.last.role != 'assistant') {
      m.add(ChatMessage('assistant', delta.trimLeft()));
    } else {
      m.last = m.last.copyWith(text: m.last.text + delta);
    }
    state = state.copyWith(messages: m, activity: () => null, phase: state.voiceOn ? null : Phase.speaking);
  }

  void _transcript(String role, String text) {
    final m = [...state.messages];
    if (m.isNotEmpty && m.last.role == role) {
      m.last = m.last.copyWith(text: text.trimLeft());
    } else {
      m.add(ChatMessage(role, text.trimLeft()));
    }
    state = state.copyWith(messages: m);
  }

  void _attach(Map<String, dynamic> e) {
    final sources = ChatMessage.maps(e['sources']), actions = ChatMessage.maps(e['actions']);
    if (sources.isEmpty && actions.isEmpty) return;
    final m = [...state.messages];
    if (m.isEmpty || m.last.role != 'assistant') m.add(const ChatMessage('assistant', ''));
    m.last = m.last.copyWith(sources: sources, actions: actions);
    state = state.copyWith(messages: m);
  }

  @visibleForTesting
  void handle(Map<String, dynamic> e) {
    final voice = _voice;
    switch (e['type']) {
      case 'conversation':
        state = state.copyWith(conversationId: () => e['id'] as String);
        _reader?.begin(); // antes de esto podrían llegar restos de una respuesta cancelada
      case 'status':
        if (voice is LiveVoice) voice.working = true;
        if (!state.voiceOn) state = state.copyWith(phase: Phase.thinking);
      case 'tool':
        if (e['state'] == 'start') {
          state = state.copyWith(activity: () => e['label'] as String, phase: state.voiceOn ? null : Phase.thinking);
        } else {
          state = state.copyWith(activity: () => null);
        }
      case 'delta':
        _append(e['text'] as String);
        if (voice is DeviceVoice) voice.onDelta(e['text'] as String);
        _reader?.add(e['text'] as String);
      case 'done':
        _attach(e);
        if (voice is DeviceVoice) voice.onReplyDone();
        _reader?.end();
        state = state.copyWith(activity: () => null,
            phase: state.voiceOn ? null : (_reader?.busy ?? false) ? Phase.speaking : Phase.idle);
        ref.invalidate(meProvider);
      case 'sources':
        if (voice is LiveVoice) voice.working = false;
        _attach(e);
        state = state.copyWith(activity: () => null);
      case 'transcript':
        _transcript(e['role'] as String, e['text'] as String);
      case 'voice_answer':
        if (voice is LiveVoice) voice.onAnswer(e['sdp'] as String);
      case 'voice_state':
        if (e['state'] == 'ended' && voice is LiveVoice) {
          _releaseVoice();
          state = state.copyWith(voiceOn: false, live: false, phase: Phase.idle);
        }
      case 'device_action':
        _runAction(e);
      case 'confirm':
        state = state.copyWith(
            confirm: () => ConfirmRequest(e['id'] as String, e['title'] as String, (e['details'] as List).cast<String>()));
      case 'request_expired':
        if (state.confirm?.id == e['id']) state = state.copyWith(confirm: () => null);
      case 'memory_updated':
        state = state.copyWith(notice: () => 'Memoria actualizada');
      case 'notice':
        state = state.copyWith(notice: () => e['text'] as String);
      case 'provider_switched':
        state = state.copyWith(notice: () => 'El proveedor principal falló. Continúa el alternativo.');
      case 'error':
        _fail(e['message'] as String, e['code'] as String?);
    }
  }

  void _fail(String message, String? code) {
    _hush();
    final voice = _voice;
    if (voice is DeviceVoice) voice.onReplyDone(message);
    if (voice is LiveVoice) {
      voice.working = false;
      if (const {'voice_unavailable', 'provider_auth', 'budget'}.contains(code)) {
        _releaseVoice();
        state = state.copyWith(voiceOn: false, live: false);
      }
    }
    state = state.copyWith(
      error: () => message, errorCode: () => code, activity: () => null,
      phase: state.voiceOn ? null : (state.online ? Phase.idle : Phase.offline),
    );
  }

  Future<void> _runAction(Map<String, dynamic> e) async {
    ActionResult r;
    try {
      r = await _device.run(e['action'] as String, Map<String, dynamic>.from(e['params'] as Map));
    } catch (err) {
      r = {'status': 'failed', 'detail': '$err'};
    }
    _rt.send({'type': 'result', 'id': e['id'], 'result': r});
  }

  // --- Voz ------------------------------------------------------------------

  /// Botón principal: empieza a conversar, interrumpe si está hablando o termina si escucha.
  Future<void> talk() async {
    if (_starting) return;
    if (!state.online) return resume();
    if (state.voiceOn) {
      if (_voice is DeviceVoice && state.phase != Phase.listening) {
        _rt.send({'type': 'cancel'});
        return _voice!.interrupt();
      }
      return stopVoice();
    }
    if (state.phase != Phase.idle) return cancel();

    _starting = true;
    try {
      final me = await ref.read(meProvider.future);
      final live = me['live_voice_available'] == true && me['prefs']['voice_mode'] == 'auto';
      final engine = _voice = live ? LiveVoice(this) : DeviceVoice(this, synthesize: _naturalVoice(me));
      engine.level.addListener(() => level.value = engine.level.value);
      state = state.copyWith(voiceOn: true, live: live, phase: live ? Phase.thinking : Phase.listening,
          error: () => null, errorCode: () => null, activity: () => live ? 'Conectando la voz' : null);
      await engine.start();
    } on VoiceUnavailable catch (e) {
      await stopVoice();
      state = state.copyWith(error: () => e.message);
    } on ApiException catch (e) {
      state = state.copyWith(error: () => e.message);
    } catch (e) {
      debugPrint('Voz: $e');
      await stopVoice();
      state = state.copyWith(error: () => 'No se pudo iniciar la voz en este dispositivo.');
    } finally {
      _starting = false;
    }
  }

  void _releaseVoice() {
    _voice?.stop();
    _voice = null;
    level.value = 0;
  }

  Future<void> stopVoice() async {
    final v = _voice;
    if (v == null) return;
    _voice = null;
    if (v is LiveVoice) _rt.send({'type': 'voice_stop'});
    if (v is DeviceVoice) _rt.send({'type': 'cancel'});
    state = state.copyWith(voiceOn: false, live: false, partial: '', activity: () => null,
        phase: state.online ? Phase.idle : Phase.offline);
    level.value = 0;
    await v.stop();
  }

  @override
  void onVoicePhase(VoicePhase p) {
    if (!state.voiceOn) return;
    state = state.copyWith(
      phase: switch (p) {
        VoicePhase.listening => Phase.listening,
        VoicePhase.thinking => Phase.thinking,
        VoicePhase.speaking => Phase.speaking,
      },
      activity: p == VoicePhase.thinking ? null : () => null,
    );
  }

  @override
  void onVoiceEnded([String? reason]) {
    if (_voice is LiveVoice) _rt.send({'type': 'voice_stop'});
    _voice = null;
    state = state.copyWith(voiceOn: false, live: false, partial: '', error: () => reason,
        phase: state.online ? Phase.idle : Phase.offline);
  }

  @override
  void onUserSaid(String text) {
    if (!sendText(text, spoken: true)) stopVoice();
  }

  @override
  void onVoiceNotice(String text) => state = state.copyWith(notice: () => text);

  @override
  void onPartial(String text) => state = state.copyWith(partial: text);

  @override
  void sendVoiceOffer(String sdp) =>
      _rt.send({'type': 'voice_start', 'sdp': sdp, 'conversation_id': state.conversationId});
}
