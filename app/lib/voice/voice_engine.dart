import 'package:flutter/foundation.dart';

/// Lo que un motor de voz comunica al asistente.
abstract interface class VoiceHost {
  void onVoicePhase(VoicePhase phase);
  void onVoiceEnded([String? reason]);

  /// Solo motor del teléfono: el usuario terminó una frase.
  void onUserSaid(String text);
  void onPartial(String text);
  void onVoiceNotice(String text);

  /// Solo voz en directo: negociación WebRTC a través del backend.
  void sendVoiceOffer(String sdp);
}

enum VoicePhase { listening, thinking, speaking }

abstract class VoiceEngine {
  /// Amplitud 0..1 de quien esté hablando; mueve el núcleo sin reconstruir la interfaz.
  final ValueNotifier<double> level = ValueNotifier(0);

  Future<void> start();
  Future<void> stop();

  /// El usuario toca el núcleo mientras el asistente habla.
  Future<void> interrupt();
}

class VoiceUnavailable implements Exception {
  VoiceUnavailable(this.message);
  final String message;
}
