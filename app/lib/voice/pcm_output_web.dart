import 'dart:js_interop';
import 'dart:typed_data';

import 'package:web/web.dart' as web;

import 'natural_speaker.dart';

web.AudioContext? _shared;
web.AudioContext get _context => _shared ??= web.AudioContext();

/// Safari en iPhone solo deja sonar lo que nace de un toque, y la voz llega segundos después. Un único contexto,
/// despertado con cada toque o tecla, puede sonar luego cuando haga falta.
void prepareAudio() {
  final wake = ((web.Event _) {
    if (_context.state != 'running') _context.resume();
  }).toJS;
  for (final event in const ['touchend', 'pointerup', 'keydown']) {
    web.document.addEventListener(event, wake, true.toJS);
  }
}

/// Salida de audio en el navegador.
class PcmOutput {
  web.AudioBufferSourceNode? _source;

  Future<void> start(Uint8List pcm, void Function() onEnded) async {
    final context = _context;
    if (context.state != 'running') {
      // Sin un toque previo la promesa no se resuelve nunca
      await context.resume().toDart.timeout(const Duration(seconds: 1));
    }
    final data = ByteData.sublistView(pcm), samples = Float32List(pcm.length ~/ 2);
    for (var i = 0; i < samples.length; i++) {
      samples[i] = data.getInt16(i * 2, Endian.little) / 32768;
    }
    final buffer = context.createBuffer(1, samples.length, speechRate)..copyToChannel(samples.toJS, 0);
    final source = _source = context.createBufferSource()..buffer = buffer;
    source.connect(context.destination);
    source.onended = ((web.Event _) => onEnded()).toJS;
    source.start();
  }

  Future<void> stop() async {
    final source = _source;
    _source = null;
    source?.onended = null;
    source?.stop();
  }

  Future<void> dispose() => stop();
}
