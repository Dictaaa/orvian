import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:speech_to_text/speech_to_text.dart';

import 'reply_reader.dart';
import 'voice_engine.dart';

/// Motivo por el que el reconocimiento no puede seguir, o null si solo hubo silencio o un tropiezo pasajero.
/// Los códigos vienen de Android, iOS y el navegador.
String? recognitionProblem(String code) {
  final c = code.toLowerCase();
  if (c.contains('permission') || c.contains('not-allowed') || c.contains('service-not-allowed')) {
    return 'Orvian no tiene permiso para usar el micrófono. Puedes darlo en los ajustes, o escribirme.';
  }
  if (c.contains('language')) return 'Este dispositivo no tiene instalado el reconocimiento de voz en español.';
  if (c.contains('network')) return 'El reconocimiento de voz del dispositivo necesita conexión a Internet.';
  if (c.contains('audio-capture') || c.contains('error_audio')) return 'No se pudo usar el micrófono.';
  return null;
}

/// Reconocimiento del dispositivo y voz natural del servidor o, si no la hay, la del propio dispositivo.
/// Conversa de forma continua, por turnos: mientras habla no escucha (se oiría a sí mismo), y se le interrumpe tocando el núcleo.
class DeviceVoice extends VoiceEngine {
  DeviceVoice(this._host, {this.locale = 'es_ES', Future<Uint8List> Function(String text)? synthesize}) {
    _reader = ReplyReader(level, locale: locale, synthesize: synthesize,
        onSpeaking: () => _host.onVoicePhase(VoicePhase.speaking), onWaiting: () => _host.onVoicePhase(VoicePhase.thinking),
        onNotice: _host.onVoiceNotice, onFinished: _listen);
  }
  final VoiceHost _host;
  final String locale;
  late final ReplyReader _reader;
  final _stt = SpeechToText();
  bool _active = false, _handled = false;
  int _silences = 0, _session = 0;
  String _heard = '';

  @override
  Future<void> start() async {
    final ok = await _stt.initialize(onStatus: _onStatus, onError: (e) {
      final problem = recognitionProblem(e.errorMsg);
      problem == null ? _onSilence() : _end(problem);
    });
    if (!ok) throw VoiceUnavailable('No hay reconocimiento de voz disponible o falta el permiso del micrófono.');
    _active = true;
    await _listen();
  }

  Future<void> _listen() async {
    if (!_active) return;
    _session++;
    _heard = '';
    _handled = false;
    _host.onVoicePhase(VoicePhase.listening);
    try {
      await _startListening();
    } catch (e) {
      debugPrint('Reconocimiento: $e');
      await _end('No se pudo iniciar el reconocimiento de voz.');
    }
  }

  Future<void> _startListening() => _stt.listen(
      onResult: (r) {
        _heard = r.recognizedWords;
        _host.onPartial(_heard);
        if (r.finalResult) _finishTurn();
      },
      // El micrófono informa en escalas distintas: Android ~ -2..10 dB, iOS ~ -50..0
      onSoundLevelChange: (db) => level.value = (db < -10 ? (db + 50) / 50 : (db + 2) / 12).clamp(0.0, 1.0),
      listenOptions: SpeechListenOptions(
        partialResults: true, cancelOnError: true, listenMode: ListenMode.dictation, localeId: locale,
        pauseFor: const Duration(milliseconds: 1400), listenFor: const Duration(minutes: 1),
      ),
    );

  Future<void> _end([String? reason]) async {
    if (!_active) return;
    await stop();
    _host.onVoiceEnded(reason);
  }

  void _onStatus(String s) {
    if (s != SpeechToText.doneStatus) return;
    // Algunos teléfonos terminan sin enviar resultado final. El aviso puede llegar cuando ya se escucha de nuevo.
    final session = _session;
    Future.delayed(const Duration(milliseconds: 250), () {
      if (session == _session) _finishTurn();
    });
  }

  void _finishTurn() {
    if (_handled || !_active) return;
    if (_heard.trim().isEmpty) return _onSilence();
    _awaitReply();
    _host.onVoicePhase(VoicePhase.thinking);
    _host.onUserSaid(_heard.trim());
  }

  void _awaitReply() {
    _handled = true;
    _silences = 0;
    level.value = 0;
    _reader.begin();
  }

  /// El usuario escribió en plena charla: deja de escuchar y contesta a eso en voz alta.
  Future<void> onTyped() async {
    if (!_active) return;
    await _reader.stop();
    _awaitReply();
    await _stt.cancel();
  }

  void onDelta(String text) => _reader.add(text);
  void onReplyDone([String? say]) => _reader.end(say);

  void _onSilence() {
    if (_handled || !_active) return;
    _handled = true;
    if (++_silences >= 3) {
      _end();
    } else {
      Future.delayed(const Duration(milliseconds: 300), _listen); // deja que el sistema suelte el micrófono
    }
  }

  @override
  Future<void> interrupt() async {
    await _reader.stop();
    await _listen();
  }

  @override
  Future<void> stop() async {
    _active = false;
    level.value = 0;
    await _stt.cancel();
    await _reader.dispose();
  }
}
