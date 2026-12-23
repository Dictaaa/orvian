import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:orvian/core/assistant.dart';
import 'package:orvian/core/theme.dart';
import 'package:orvian/ui/home.dart';

void main() {
  brandFont = false;

  Future<Assistant> open(WidgetTester t, {Size size = const Size(390, 844)}) async {
    t.view.physicalSize = size;
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    await t.pumpWidget(ProviderScope(child: MaterialApp(theme: orvianTheme(), home: Home(onSignOut: () {}))));
    await t.pump();
    return ProviderScope.containerOf(t.element(find.byType(Home))).read(assistantProvider.notifier);
  }

  Future<void> settle(WidgetTester t) => t.pump(const Duration(milliseconds: 400)).then((_) => t.pump(const Duration(milliseconds: 400)));

  testWidgets('una respuesta se escribe, muestra fuentes y el resultado real de la acción', (t) async {
    final a = await open(t);
    a.handle({'type': 'status', 'state': 'thinking'});
    await settle(t);
    expect(find.text('Pensando'), findsOneWidget);
    a.handle({'type': 'tool', 'name': 'web_search', 'label': 'Buscando en Internet', 'state': 'start'});
    await settle(t);
    expect(find.text('Buscando en Internet'), findsOneWidget);
    a.handle({'type': 'delta', 'text': 'Encontré '});
    a.handle({'type': 'delta', 'text': 'esto.'});
    a.handle({
      'type': 'done', 'text': 'Encontré esto.',
      'sources': [{'title': 'Guía', 'url': 'https://www.ejemplo.com/a', 'kind': 'web'}],
      'actions': [{'action': 'open_app', 'label': 'Abrir Spotify', 'status': 'failed'}],
    });
    await settle(t);
    expect(find.textContaining('Encontré esto.', findRichText: true), findsOneWidget);
    expect(find.text('ejemplo.com'), findsOneWidget);
    expect(find.text('Abrir Spotify · no se pudo'), findsOneWidget);
  });

  testWidgets('pide confirmación y la retira al responder o caducar', (t) async {
    final a = await open(t);
    final c = {'type': 'confirm', 'id': '1', 'title': 'Crear evento', 'details': ['Mañana, 10:00']};
    a.handle(c);
    await settle(t);
    expect(find.text('Mañana, 10:00'), findsOneWidget);
    await t.tap(find.text('Confirmar'));
    await settle(t);
    expect(find.text('Crear evento'), findsNothing);
    a.handle(c);
    await settle(t);
    a.handle({'type': 'request_expired', 'id': '1'});
    await settle(t);
    expect(find.text('Crear evento'), findsNothing);
  });

  testWidgets('sin proveedor explica qué hacer', (t) async {
    final a = await open(t);
    a.handle({'type': 'error', 'code': 'no_provider', 'message': 'Configura un proveedor.'});
    await settle(t);
    expect(find.text('Elegir proveedor'), findsOneWidget);
  });

  testWidgets('cabe en pantallas pequeñas con texto grande y permite escribir', (t) async {
    t.platformDispatcher.textScaleFactorTestValue = 1.6;
    addTearDown(t.platformDispatcher.clearTextScaleFactorTestValue);
    final a = await open(t, size: const Size(320, 568));
    a.handle({'type': 'transcript', 'role': 'assistant', 'text': 'Respuesta larga. ' * 40});
    await settle(t);
    await t.tap(find.byTooltip('Escribir'));
    await settle(t);
    expect(find.byType(TextField), findsOneWidget);
    expect(t.takeException(), isNull);
  });
}
