import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:orvian/core/api.dart';
import 'package:orvian/device/device_actions.dart';
import 'package:orvian/device/notifications.dart';
import 'package:orvian/voice/device_voice.dart';
import 'package:orvian/voice/natural_speaker.dart';
import 'package:orvian/voice/reply_reader.dart';

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  const native = MethodChannel('orvian/device');

  test('la voz recibe frases completas mientras el texto sigue llegando', () {
    final s = SentenceSplitter();
    final out = [for (final d in ['Hola, Sr. Pér', 'ez, buenos días. Hoy tie', 'ne dos citas. La pri']) ...s.add(d)];
    expect(out, ['Hola, Sr. Pérez, buenos días.', 'Hoy tiene dos citas.']);
    expect(s.flush(), 'La pri');
    expect(s.flush(), '');
  });

  test('el audio natural lleva cabecera WAV y su volumen real', () {
    final pcm = Uint8List(speechRate * 2); // 1 s: medio en silencio, medio sonando
    final d = ByteData.sublistView(pcm);
    for (var i = speechRate ~/ 2; i < speechRate; i++) {
      d.setInt16(i * 2, i.isEven ? 6000 : -6000, Endian.little);
    }
    final w = wav(pcm), shape = envelope(pcm);
    expect(String.fromCharCodes(w.sublist(0, 4)), 'RIFF');
    expect(ByteData.sublistView(w).getUint32(40, Endian.little), pcm.length);
    expect(shape.length, 25);
    expect(shape.first, 0);
    expect(shape.last, closeTo(.82, .02));
  });

  test('lee la respuesta por frases y en orden; al callar descarta el resto', () async {
    final said = <String>[], playing = <Completer<void>>[];
    var finished = 0;
    final r = ReplyReader(ValueNotifier(0),
        synthesize: (t) async => utf8.encode(t), onSpeaking: () {}, onNotice: (_) {}, onFinished: () => finished++,
        play: (pcm) {
          said.add(utf8.decode(pcm));
          playing.add(Completer());
          return playing.last.future;
        });
    r.add('Restos de otra respuesta. ');
    await pumpEventQueue();
    expect(said, isEmpty);
    r.begin();
    r.add('Tiene dos reuniones. La primera ');
    r.add('es a las diez.');
    r.end();
    await pumpEventQueue();
    expect(said, ['Tiene dos reuniones.']);
    expect(r.busy, true);
    playing.last.complete();
    await pumpEventQueue();
    expect(said.last, 'La primera es a las diez.');
    playing.last.complete();
    await pumpEventQueue();
    expect([r.busy, finished], [false, 1]);

    r.begin();
    r.add('Esta frase se corta. Esta no se dice. ');
    await pumpEventQueue();
    await r.stop();
    playing.last.complete();
    await pumpEventQueue();
    expect([said.last, r.busy, finished], ['Esta frase se corta.', false, 1]);
  });

  test('no se leen en voz alta enlaces ni formato', () {
    expect(speakable('**Mira** [El País](https://elpais.com/a) o https://x.com/b'), 'Mira El País o');
  });

  test('un micrófono bloqueado se explica y un silencio no', () {
    for (final c in ['not-allowed', 'error_permission', 'error_language_unavailable', 'network', 'audio-capture']) {
      expect(recognitionProblem(c), isNotNull, reason: c);
    }
    for (final c in ['no-speech', 'error_no_match', 'error_speech_timeout', 'error_busy']) {
      expect(recognitionProblem(c), isNull, reason: c);
    }
  });

  test('HTTP sin cifrar solo en red local', () {
    for (final ok in ['https://a.com', 'http://localhost:8000', 'http://192.168.1.4:8000', 'http://10.0.2.2:8000']) {
      expect(validateServer(ok), isNull, reason: ok);
    }
    for (final bad in ['', 'a.com', 'http://a.com', 'ftp://localhost', 'http://10.evil.com', 'http://172.40.0.1']) {
      expect(validateServer(bad), isNotNull, reason: bad);
    }
  });

  group('acciones del dispositivo', () {
    test('cada plataforma declara solo lo que puede hacer y explica el resto', () {
      final android = DeviceActions(Notifications(), platform: Host.android);
      final ios = DeviceActions(Notifications(), platform: Host.ios);
      final web = DeviceActions(Notifications(), platform: Host.web);
      expect(android.unsupported, isEmpty);
      expect(ios.capabilities, isNot(contains('set_alarm')));
      for (final d in [ios, web]) {
        expect(d.capabilities.intersection(d.unsupported.keys.toSet()), isEmpty);
      }
    });

    test('un fallo del sistema nunca se presenta como hecho', () async {
      final d = DeviceActions(Notifications(), platform: Host.android);
      final m = binding.defaultBinaryMessenger;
      m.setMockMethodCallHandler(native, (_) async => {'status': 'done', 'detail': ''});
      expect((await d.run('open_app', {'name': 'Spotify'}))['status'], 'done');
      m.setMockMethodCallHandler(native, (_) async => throw PlatformException(code: 'x', message: 'bloqueado'));
      expect(await d.run('open_app', {'name': 'Spotify'}), {'status': 'failed', 'detail': 'bloqueado'});
      m.setMockMethodCallHandler(native, (_) async => null);
      expect((await d.run('set_timer', {'seconds': 5}))['status'], 'failed');
      m.setMockMethodCallHandler(native, null);
      expect((await d.run('set_timer', {'seconds': 5}))['status'], 'unsupported');
    });

    test('rechaza enlaces que no son web', () async {
      final d = DeviceActions(Notifications(), platform: Host.android);
      expect((await d.run('open_url', {'url': 'javascript:alert(1)'}))['status'], 'failed');
      expect((await d.run('open_url', {'url': 'intent://x'}))['status'], 'failed');
    });

    test('iOS no abre apps desconocidas ni crea alarmas', () async {
      final d = DeviceActions(Notifications(), platform: Host.ios);
      expect((await d.run('open_app', {'name': 'Mi banco'}))['status'], 'unsupported');
      expect((await d.run('set_alarm', {'hour': 7, 'minute': 0}))['status'], 'unsupported');
    });
  });

  group('sesión', () {
    http.Response json(Object o, [int s = 200]) =>
        http.Response(jsonEncode(o), s, headers: {'content-type': 'application/json; charset=utf-8'});

    test('peticiones simultáneas comparten una única renovación', () async {
      FlutterSecureStorage.setMockInitialValues({'refresh': 'r1'});
      var renewals = 0;
      final api = Api(client: MockClient((r) async {
        if (r.url.path.endsWith('/refresh')) {
          renewals++;
          expect(jsonDecode(r.body)['refresh_token'], 'r1');
          return json({'access_token': 'a', 'refresh_token': 'r2', 'expires_in': 900});
        }
        expect(r.headers['Authorization'], 'Bearer a');
        return json({'ok': true});
      }));
      await api.restore();
      await Future.wait([for (var i = 0; i < 5; i++) api.call('GET', '/v1/me')]);
      expect(renewals, 1);
      expect(await const FlutterSecureStorage().read(key: 'refresh'), 'r2');
    });

    test('sesión revocada cierra; sin conexión la conserva', () async {
      FlutterSecureStorage.setMockInitialValues({'refresh': 'r1'});
      var out = 0;
      final offline = Api(client: MockClient((_) async => throw http.ClientException('sin red')))..onSignedOut = () => out++;
      await offline.restore();
      await expectLater(offline.call('GET', '/v1/me'), throwsA(isA<ApiException>().having((e) => e.status, 'status', 0)));
      expect((out, offline.signedIn), (0, true));

      final revoked = Api(client: MockClient((_) async => json({'detail': 'Sesión caducada'}, 401)))..onSignedOut = () => out++;
      await revoked.restore();
      await expectLater(revoked.call('GET', '/v1/me'), throwsA(isA<ApiException>()));
      expect((out, revoked.signedIn), (1, false));
      expect(await const FlutterSecureStorage().read(key: 'refresh'), isNull);
    });
  });
}
