import 'dart:async';

import 'package:app_links/app_links.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'core/api.dart';
import 'core/assistant.dart';
import 'core/theme.dart';
import 'ui/auth.dart';
import 'ui/home.dart';
import 'ui/setup.dart';
import 'ui/splash.dart';
import 'ui/widgets.dart';
import 'voice/natural_speaker.dart';

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  prepareAudio();
  SystemChrome.setSystemUIOverlayStyle(const SystemUiOverlayStyle(
      statusBarColor: Colors.transparent, statusBarIconBrightness: Brightness.light, systemNavigationBarColor: C.bg));
  runApp(const ProviderScope(child: OrvianApp()));
}

final _nav = GlobalKey<NavigatorState>();

class OrvianApp extends StatelessWidget {
  const OrvianApp({super.key});

  @override
  Widget build(BuildContext context) => MaterialApp(
        title: 'Orvian', debugShowCheckedModeBanner: false, theme: orvianTheme(), navigatorKey: _nav,
        locale: const Locale('es'), supportedLocales: const [Locale('es')],
        localizationsDelegates: GlobalMaterialLocalizations.delegates,
        home: const Root(),
      );
}

enum Stage { splash, auth, setup, home }

class Root extends ConsumerStatefulWidget {
  const Root({super.key});
  @override
  ConsumerState<Root> createState() => _RootState();
}

class _RootState extends ConsumerState<Root> with WidgetsBindingObserver {
  Stage _stage = Stage.splash;
  StreamSubscription<Uri>? _links;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    ref.read(apiProvider).onSignedOut = _signedOut;
    if (!kIsWeb) _links = AppLinks().uriLinkStream.listen(_onLink);
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _links?.cancel();
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState s) {
    final a = ref.read(assistantProvider.notifier);
    if (s == AppLifecycleState.resumed && _stage == Stage.home) a.resume();
    // No se escucha en segundo plano: el micrófono se suelta al salir
    if (s == AppLifecycleState.paused) a.stopVoice();
  }

  /// Vuelta de Google: orvian://google?ticket=...
  Future<void> _onLink(Uri u) async {
    final ticket = u.queryParameters['ticket'];
    if (!u.isScheme('orvian') || u.host != 'google' || ticket == null) return;
    final api = ref.read(apiProvider);
    if (!api.signedIn) return;
    String text = 'Google conectado.';
    try {
      await api.call('POST', '/v1/google/complete', {'ticket': ticket});
      ref.invalidate(meProvider);
    } on ApiException catch (e) {
      text = e.message;
    }
    final c = _nav.currentContext;
    if (c != null && c.mounted) toast(c, text);
  }

  Future<void> _signedOut() async {
    await ref.read(assistantProvider.notifier).disconnect();
    ref.invalidate(meProvider);
    _nav.currentState?.popUntil((r) => r.isFirst);
    if (mounted) setState(() => _stage = Stage.auth);
  }

  void _enter({bool setup = false}) {
    ref.invalidate(meProvider);
    ref.read(assistantProvider.notifier).connect();
    setState(() => _stage = setup ? Stage.setup : Stage.home);
  }

  @override
  Widget build(BuildContext context) => AnimatedSwitcher(
        duration: const Duration(milliseconds: 900),
        child: switch (_stage) {
          Stage.splash => Splash(
              key: const ValueKey(0),
              onDone: () => ref.read(apiProvider).signedIn ? _enter() : setState(() => _stage = Stage.auth)),
          Stage.auth => AuthScreen(key: const ValueKey(1), onDone: (isNew) => _enter(setup: isNew)),
          Stage.setup => SetupScreen(key: const ValueKey(2), onDone: () => setState(() => _stage = Stage.home)),
          Stage.home => Home(key: const ValueKey(3), onSignOut: _signedOut),
        },
      );
}
