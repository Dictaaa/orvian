import 'dart:async';
import 'dart:typed_data';

import 'package:audioplayers/audioplayers.dart';

import 'natural_speaker.dart';

void prepareAudio() {}

/// Salida de audio en Android e iOS.
class PcmOutput {
  final _player = AudioPlayer();
  StreamSubscription<void>? _end;

  Future<void> start(Uint8List pcm, void Function() onEnded) async {
    await _end?.cancel();
    _end = _player.onPlayerComplete.listen((_) => onEnded());
    await _player.play(BytesSource(wav(pcm), mimeType: 'audio/wav'));
  }

  Future<void> stop() => _player.stop();

  Future<void> dispose() async {
    await _end?.cancel();
    await _player.dispose();
  }
}
