import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter_tts/flutter_tts.dart';

import '../core/api.dart';
import 'natural_speaker.dart';

/// Separa el texto que llega a trozos en frases completas, para empezar a hablar antes de recibirlo todo.
class SentenceSplitter {
  String _buffer = '';
  static final _end = RegExp(r'[.!?…]+["»)]?\s+|\n+');

  List<String> add(String delta) {
    _buffer += delta;
    final out = <String>[];
    var from = 0;
    for (final m in _end.allMatches(_buffer)) {
      final s = _buffer.substring(from, m.end).trim();
      if (s.length < 12) continue; // "Sr. " o "1. " no son frases: se unen a la siguiente
      out.add(s);
      from = m.end;
    }
    _buffer = _buffer.substring(from);
    return out;
  }

  String flush() {
    final s = _buffer.trim();
    _buffer = '';
    return s;
  }
}

String speakable(String s) => s
    .replaceAllMapped(RegExp(r'\[([^\]]+)\]\([^)]*\)'), (m) => m[1]!)
    .replaceAll(RegExp(r'https?://\S+'), '')
    .replaceAll(RegExp(r'[*_`#>|]+'), '')
    .trim();

/// Una frase por decir y su audio, si lo pone el servidor.
class _Line {
  _Line(this.text);
  final String text;
  Future<Uint8List>? audio;
}

/// Lee en voz alta una respuesta según llega, con la voz natural del servidor o, si no la hay, la del dispositivo.
/// Solo atiende al texto recibido entre [begin] y [end].
class ReplyReader {
  ReplyReader(this.level, {
    this.synthesize, this.locale = 'es_ES', required this.onSpeaking, required this.onNotice, required this.onFinished,
    this.onWaiting, @visibleForTesting this.play,
  });
  final ValueNotifier<double> level;
  final String locale;
  final VoidCallback onSpeaking, onFinished;

  /// Dijo todo lo recibido, pero la respuesta aún no ha terminado.
  final VoidCallback? onWaiting;
  final void Function(String text) onNotice;
  final Future<void> Function(Uint8List pcm)? play;

  /// Pide el audio de una frase al servidor. Una frase que falla la dice el dispositivo; tras dos seguidas, se anula.
  Future<Uint8List> Function(String text)? synthesize;
  NaturalSpeaker? _natural;
  FlutterTts? _tts;
  Timer? _decay;
  int _failures = 0, _turn = 0;
  final _queue = <_Line>[];
  var _splitter = SentenceSplitter();
  bool _speaking = false, _done = true;

  /// Queda algo por leer o por recibir.
  bool get busy => _speaking || !_done;

  void begin() {
    _queue.clear();
    _splitter = SentenceSplitter();
    _done = false;
  }

  void add(String text) {
    if (_done) return;
    _splitter.add(text).forEach(_say);
    _pump();
  }

  /// La respuesta terminó (o falló, con el motivo que hay que decir).
  void end([String? say]) {
    if (_done) return;
    _done = true;
    final rest = _splitter.flush();
    if (rest.isNotEmpty) _say(rest);
    if (say != null) _say(say);
    _pump();
  }

  /// Calla en el acto y descarta lo pendiente. No llama a [onFinished].
  Future<void> stop() async {
    _turn++;
    _queue.clear();
    _done = true;
    _speaking = false;
    _decay?.cancel();
    level.value = 0;
    await _natural?.stop();
    await _tts?.stop();
  }

  Future<void> dispose() async {
    await stop();
    final natural = _natural;
    _natural = null;
    await natural?.dispose();
  }

  void _say(String text) {
    final s = speakable(text);
    if (s.isNotEmpty) _queue.add(_Line(s));
    _prefetch();
  }

  /// Las dos primeras frases se sintetizan por adelantado para que no haya pausas entre ellas.
  void _prefetch() {
    final fetch = synthesize;
    if (fetch == null) return;
    for (final l in _queue.take(2)) {
      l.audio ??= fetch(l.text)..ignore();
    }
  }

  Future<void> _pump() async {
    if (_speaking) return;
    final turn = _turn;
    _speaking = true;
    while (_queue.isNotEmpty && turn == _turn) {
      final line = _queue.removeAt(0);
      _prefetch();
      try {
        await _speak(line, turn);
      } catch (e) {
        debugPrint('Voz: $e'); // una frase sin voz no detiene el resto
      }
    }
    if (turn != _turn) return; // interrumpido: el nuevo turno ya manda
    _speaking = false;
    level.value = 0;
    _done ? onFinished() : onWaiting?.call();
  }

  Future<void> _speak(_Line line, int turn) async {
    final audio = line.audio;
    if (audio != null && synthesize != null) {
      try {
        final pcm = await audio;
        if (turn != _turn) return;
        _failures = 0;
        onSpeaking();
        return await (play ?? (_natural ??= NaturalSpeaker(level)).play)(pcm);
      } catch (e) {
        if (turn != _turn) return;
        debugPrint('Voz natural: $e');
        if (++_failures == 2) {
          synthesize = null;
          onNotice('${e is ApiException ? e.message : 'La voz natural ha fallado.'} Sigo con la del dispositivo.');
        }
      }
    }
    final tts = _tts ?? await _setupVoice();
    if (turn != _turn) return;
    onSpeaking();
    _decay = Timer.periodic(const Duration(milliseconds: 60), (_) => level.value *= .86);
    try {
      // En algunos navegadores un error de la voz no se notifica: sin tope, la charla quedaría parada
      await tts.speak(line.text).timeout(Duration(seconds: 8 + line.text.length ~/ 6), onTimeout: () => tts.stop());
    } finally {
      if (turn == _turn) _decay?.cancel();
    }
  }

  Future<FlutterTts> _setupVoice() async {
    final tts = _tts = FlutterTts();
    await tts.awaitSpeakCompletion(true);
    final voices = (await tts.getVoices as List?)?.whereType<Map>().toList() ?? [];
    final lang = locale.split('_').first;
    int score(Map v) {
      final name = '${v['name']}'.toLowerCase(), gender = '${v['gender'] ?? ''}'.toLowerCase();
      final male = gender == 'male' ||
          RegExp(r'\b(jorge|juan|diego|carlos|pablo|raul|raúl|alvaro|enrique|male)\b').hasMatch(name);
      return (male ? 4 : 0) +
          (RegExp('enhanced|premium|neural|natural|online').hasMatch('$name ${v['quality']}'.toLowerCase()) ? 2 : 0) +
          ('${v['locale']}'.replaceAll('-', '_') == locale ? 1 : 0);
    }

    final own = voices.where((v) => '${v['locale']}'.toLowerCase().startsWith(lang)).toList()
      ..sort((a, b) => score(b).compareTo(score(a)));
    if (own.isEmpty) {
      await tts.setLanguage(locale.replaceAll('_', '-'));
    } else {
      await tts.setVoice({'name': '${own.first['name']}', 'locale': '${own.first['locale']}'});
    }
    await tts.setPitch(.92);
    // El sistema avisa al pronunciar cada palabra: el núcleo late con ellas
    tts.setProgressHandler((_, start, end, word) => level.value = (.45 + word.length * .06).clamp(0.0, 1.0));
    return tts;
  }
}
