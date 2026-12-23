import 'dart:async';
import 'dart:math';
import 'dart:typed_data';

import 'package:flutter/foundation.dart';

import 'pcm_output_native.dart' if (dart.library.js_interop) 'pcm_output_web.dart';

export 'pcm_output_native.dart' if (dart.library.js_interop) 'pcm_output_web.dart' show prepareAudio;

const speechRate = 24000;
const _step = Duration(milliseconds: 40);

/// Añade la cabecera WAV al PCM de 16 bits mono que envía el servidor.
Uint8List wav(Uint8List pcm) {
  final h = ByteData(44);
  void tag(int at, String s) {
    for (var i = 0; i < 4; i++) {
      h.setUint8(at + i, s.codeUnitAt(i));
    }
  }

  tag(0, 'RIFF');
  h.setUint32(4, 36 + pcm.length, Endian.little);
  tag(8, 'WAVE');
  tag(12, 'fmt ');
  h.setUint32(16, 16, Endian.little);
  h.setUint16(20, 1, Endian.little);
  h.setUint16(22, 1, Endian.little);
  h.setUint32(24, speechRate, Endian.little);
  h.setUint32(28, speechRate * 2, Endian.little);
  h.setUint16(32, 2, Endian.little);
  h.setUint16(34, 16, Endian.little);
  tag(36, 'data');
  h.setUint32(40, pcm.length, Endian.little);
  return (BytesBuilder()..add(h.buffer.asUint8List())..add(pcm)).toBytes();
}

/// Volumen real de la voz cada 40 ms, de 0 a 1: mueve el núcleo al compás del audio.
List<double> envelope(Uint8List pcm) {
  final d = ByteData.sublistView(pcm), n = pcm.length ~/ 2, size = speechRate * _step.inMilliseconds ~/ 1000;
  return [
    for (var i = 0; i < n; i += size)
      () {
        final end = min(n, i + size);
        var sum = 0.0;
        for (var j = i; j < end; j++) {
          final v = d.getInt16(j * 2, Endian.little) / 32768;
          sum += v * v;
        }
        return (sqrt(sum / (end - i)) * 4.5).clamp(0.0, 1.0);
      }(),
  ];
}

/// Reproduce frases ya sintetizadas por Fish Audio.
class NaturalSpeaker {
  NaturalSpeaker(this.level);
  final ValueNotifier<double> level;
  final _output = PcmOutput();
  Completer<void>? _done;

  /// Termina al acabar la frase o al llamar a [stop].
  Future<void> play(Uint8List pcm) async {
    if (pcm.length < 2) return;
    final shape = envelope(pcm), done = _done = Completer<void>(), clock = Stopwatch();
    final length = Duration(microseconds: pcm.length * 1000000 ~/ (speechRate * 2));
    Timer? meter;
    try {
      await _output.start(pcm, () => done.isCompleted ? null : done.complete());
      if (done.isCompleted) return await _output.stop(); // interrumpido mientras arrancaba
      clock.start();
      meter = Timer.periodic(_step, (_) {
        final i = clock.elapsedMilliseconds ~/ _step.inMilliseconds;
        level.value = i < shape.length ? shape[i] : 0;
      });
      // Algún sistema no avisa del final: la duración conocida hace de red
      await done.future.timeout(length + const Duration(seconds: 2), onTimeout: () {});
    } finally {
      meter?.cancel();
      level.value = 0;
    }
  }

  Future<void> stop() async {
    final d = _done;
    if (d != null && !d.isCompleted) d.complete();
    await _output.stop();
  }

  Future<void> dispose() async {
    await stop();
    await _output.dispose();
  }
}
