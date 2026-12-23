import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../core/api.dart';
import '../core/assistant.dart';
import '../core/theme.dart';
import 'core_view.dart';

/// Un punto de luz se abre en destello, nace el núcleo, la galaxia se despliega y el nombre emerge letra a letra.
class Splash extends ConsumerStatefulWidget {
  const Splash({super.key, required this.onDone});
  final VoidCallback onDone;
  @override
  ConsumerState<Splash> createState() => _SplashState();
}

class _SplashState extends ConsumerState<Splash> with SingleTickerProviderStateMixin {
  late final _c = AnimationController(vsync: this, duration: const Duration(milliseconds: 3600));
  late final _birth = CurvedAnimation(parent: _c, curve: const Interval(.04, .62, curve: Curves.easeInOutCubic));
  final _level = ValueNotifier(0.0);

  @override
  void initState() {
    super.initState();
    _run();
  }

  Future<void> _run() async {
    final restore = ref.read(apiProvider).restore();
    try {
      await Future.wait([CoreView.load(), loadFonts()]);
    } catch (e) {
      debugPrint('Inicio sin shader o sin tipografía: $e');
    }
    if (!mounted) return;
    if (MediaQuery.disableAnimationsOf(context)) _c.duration = const Duration(milliseconds: 900);
    await _c.forward().orCancel.catchError((_) {});
    await Future.wait([restore.catchError((_) {}), Future<void>.delayed(const Duration(milliseconds: 700))]);
    if (mounted) widget.onDone();
  }

  @override
  void dispose() {
    _birth.dispose();
    _c.dispose();
    _level.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Scaffold(
        body: Stack(children: [
          Positioned.fill(child: CoreView(phase: Phase.idle, level: _level, birth: _birth)),
          Align(alignment: const Alignment(0, .62), child: Wordmark(progress: _c)),
        ]),
      );
}

class Wordmark extends StatelessWidget {
  const Wordmark({super.key, required this.progress});
  final Animation<double> progress;

  @override
  Widget build(BuildContext context) => Semantics(
        label: 'Orvian',
        child: ExcludeSemantics(
          child: AnimatedBuilder(
            animation: progress,
            builder: (_, _) => Row(mainAxisSize: MainAxisSize.min, children: [
              for (final (i, ch) in 'orvian'.split('').indexed)
                Builder(builder: (_) {
                  final t = Interval(.46 + i * .05, (.72 + i * .05).clamp(0, 1), curve: Curves.easeOutCubic)
                      .transform(progress.value);
                  return Opacity(
                    opacity: t,
                    child: Transform.translate(
                      offset: Offset(0, 14 * (1 - t)),
                      child: Padding(
                        padding: EdgeInsets.symmetric(horizontal: 7 + 5 * (1 - t)),
                        child: Text(ch, style: outfit(
                          size: 40, weight: FontWeight.w200, color: C.text,
                          shadows: [Shadow(color: C.accent.withValues(alpha: .9 - .45 * t), blurRadius: 34 - 16 * t)],
                        )),
                      ),
                    ),
                  );
                }),
            ]),
          ),
        ),
      );
}
