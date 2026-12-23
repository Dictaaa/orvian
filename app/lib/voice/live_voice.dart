import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter_webrtc/flutter_webrtc.dart';

import 'voice_engine.dart';

/// Conversación en tiempo real (GPT-Live). El audio viaja por WebRTC; turnos, silencios e interrupciones
/// los gestiona el modelo, que oye siempre. La clave y la lógica están en el backend.
class LiveVoice extends VoiceEngine {
  LiveVoice(this._host);
  final VoiceHost _host;
  RTCPeerConnection? _pc;
  MediaStream? _mic;
  RTCVideoRenderer? _speaker; // en web hace falta un elemento que reproduzca el audio
  Timer? _meter;
  bool _busy = false, _measuring = false, _ended = false;
  DateTime _lastSpoke = DateTime(0);
  VoicePhase? _phase;

  @override
  Future<void> start() async {
    try {
      _mic = await navigator.mediaDevices.getUserMedia({
        'audio': {'echoCancellation': true, 'noiseSuppression': true, 'autoGainControl': true},
        'video': false,
      });
    } catch (_) {
      throw VoiceUnavailable('Necesito permiso para usar el micrófono.');
    }
    final pc = _pc = await createPeerConnection({'sdpSemantics': 'unified-plan'});
    for (final t in _mic!.getAudioTracks()) {
      await pc.addTrack(t, _mic!);
    }
    await pc.createDataChannel('oai-events', RTCDataChannelInit());
    pc.onTrack = (e) async {
      if (kIsWeb && e.streams.isNotEmpty) {
        _speaker = RTCVideoRenderer();
        await _speaker!.initialize();
        _speaker!.srcObject = e.streams.first;
      }
    };
    pc.onConnectionState = (s) {
      if (s == RTCPeerConnectionState.RTCPeerConnectionStateFailed) _end('Se perdió la conexión de voz.');
    };
    final gathered = Completer<void>();
    pc.onIceGatheringState = (s) {
      if (s == RTCIceGatheringState.RTCIceGatheringStateComplete && !gathered.isCompleted) gathered.complete();
    };
    await pc.setLocalDescription(await pc.createOffer());
    await gathered.future.timeout(const Duration(seconds: 3), onTimeout: () {});
    final offer = await pc.getLocalDescription();
    _host.sendVoiceOffer(offer!.sdp!);
  }

  Future<void> onAnswer(String sdp) async {
    final pc = _pc;
    if (pc == null) return;
    await pc.setRemoteDescription(RTCSessionDescription(sdp, 'answer'));
    if (!kIsWeb) await Helper.setSpeakerphoneOn(true);
    _emit(VoicePhase.listening);
    _meter = Timer.periodic(const Duration(milliseconds: 80), (_) => _measure());
  }

  /// El backend está consultando a su agente.
  set working(bool v) => _busy = v;

  Future<void> _measure() async {
    if (_measuring || _pc == null) return;
    _measuring = true;
    try {
      double mine = 0, theirs = 0;
      for (final r in await _pc!.getStats()) {
        final v = r.values['audioLevel'];
        if (v is! num) continue;
        if (r.type == 'inbound-rtp') theirs = v.toDouble();
        if (r.type == 'media-source') mine = v.toDouble();
      }
      final now = DateTime.now();
      if (theirs > 0.012) _lastSpoke = now;
      final speaking = now.difference(_lastSpoke) < const Duration(milliseconds: 550);
      _emit(speaking ? VoicePhase.speaking : _busy ? VoicePhase.thinking : VoicePhase.listening);
      level.value = ((speaking ? theirs : mine) * 3.2).clamp(0.0, 1.0);
    } catch (_) {
      // La conexión se cerró durante la medición
    } finally {
      _measuring = false;
    }
  }

  void _emit(VoicePhase p) {
    if (p != _phase) _host.onVoicePhase(_phase = p);
  }

  @override
  Future<void> interrupt() async {} // basta con hablar

  void _end(String reason) {
    if (_ended) return;
    stop().whenComplete(() => _host.onVoiceEnded(reason));
  }

  @override
  Future<void> stop() async {
    if (_ended) return;
    _ended = true;
    _meter?.cancel();
    level.value = 0;
    for (final t in _mic?.getTracks() ?? <MediaStreamTrack>[]) {
      await t.stop();
    }
    await _mic?.dispose();
    await _pc?.close();
    _pc = null;
    _speaker?.srcObject = null;
    await _speaker?.dispose();
  }
}
