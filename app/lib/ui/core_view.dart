import 'dart:math';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';

import '../core/assistant.dart';

/// El núcleo vivo: galaxia de partículas (CPU) y esfera de plasma (shader en GPU).
/// Los valores visuales nunca saltan: persiguen su objetivo, así que cada cambio de estado es gradual.
class CoreView extends StatefulWidget {
  const CoreView({super.key, required this.phase, required this.level, this.birth, this.center = const Alignment(0, -.18)});
  final Phase phase;
  final ValueNotifier<double> level;

  /// Aparición 0..1 para la pantalla de inicio; null = ya nacido.
  final Animation<double>? birth;
  final Alignment center;

  static ui.FragmentProgram? _program;
  static Future<void> load() async => _program ??= await ui.FragmentProgram.fromAsset('shaders/core.frag');

  @override
  State<CoreView> createState() => _CoreViewState();
}

class _Motion extends ChangeNotifier {
  double time = 0, spin = 0, energy = 0, level = 0, warm = 0, listen = 0, dim = 0;

  void step(double dt, Phase phase, double input) {
    final (e, w, l) = switch (phase) {
      Phase.offline => (0.0, 0.0, 0.0),
      Phase.idle => (.12, 0.0, 0.0),
      Phase.listening => (.38, 0.0, 1.0),
      Phase.thinking => (1.0, .12, 0.0),
      Phase.speaking => (.5, 1.0, 0.0),
    };
    double toward(double v, double target, double speed) => v + (target - v) * (1 - exp(-dt * speed));
    energy = toward(energy, e, 2.2);
    warm = toward(warm, w, 2);
    listen = toward(listen, l, 4);
    dim = toward(dim, phase == Phase.offline ? 1 : 0, 2);
    level = toward(level, input, input > level ? 22 : 7);
    time += dt * (.55 + 2.1 * energy + .7 * level);
    spin += dt * (.035 + .16 * energy * energy + .05 * level);
    notifyListeners();
  }
}

class _CoreViewState extends State<CoreView> with SingleTickerProviderStateMixin {
  final _motion = _Motion();
  late final Ticker _ticker;
  Duration _last = Duration.zero;
  ui.FragmentShader? _shader;

  @override
  void initState() {
    super.initState();
    _shader = CoreView._program?.fragmentShader();
    if (_shader == null) {
      CoreView.load().then((_) {
        if (mounted) setState(() => _shader = CoreView._program!.fragmentShader());
      });
    }
    _ticker = createTicker((now) {
      final dt = min((now - _last).inMicroseconds / 1e6, .05);
      _last = now;
      final calm = MediaQuery.maybeDisableAnimationsOf(context) ?? false;
      _motion.step(calm ? dt * .25 : dt, widget.phase, widget.level.value);
    })..start();
  }

  @override
  void dispose() {
    _ticker.dispose();
    _shader?.dispose();
    _motion.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => RepaintBoundary(
        child: CustomPaint(
          size: Size.infinite,
          painter: _CorePainter(_motion, _shader, widget.birth, widget.center),
        ),
      );
}

class _Star {
  _Star(this.radius, this.angle, this.height, this.phase);
  final double radius, angle, height, phase;
}

class _CorePainter extends CustomPainter {
  _CorePainter(this.m, this.shader, this.birth, this.center) : super(repaint: Listenable.merge([m, birth]));
  final _Motion m;
  final ui.FragmentShader? shader;
  final Animation<double>? birth;
  final Alignment center;

  static const _colors = [
    Color(0xFF6D8BFF), Color(0xFF9A7BFF), Color(0xFF8FE3FF), Color(0xFFE7ECFF), Color(0xFFD69BFF),
  ];

  /// Dos brazos espirales sobre un disco tenue, repartidos por color para dibujar cada grupo de una vez.
  static final List<List<_Star>> _groups = () {
    final r = Random(7);
    double gauss() => sqrt(-2 * log(1 - r.nextDouble())) * cos(2 * pi * r.nextDouble());
    return List.generate(
      _colors.length,
      (g) => List.generate(g == 3 ? 110 : 340, (_) {
        final rad = .20 + .92 * pow(r.nextDouble(), 1.15);
        final arm = r.nextBool() ? 0.0 : pi;
        final loose = r.nextDouble() < .38; // estrellas sueltas entre los brazos
        return _Star(rad, loose ? r.nextDouble() * 2 * pi : arm + log(rad / .2) * 2.6 + gauss() * .30, gauss() * .035, r.nextDouble() * 2 * pi);
      }),
    );
  }();

  static final List<(double, double, double)> _far = () {
    final r = Random(11);
    return List.generate(90, (_) => (r.nextDouble(), r.nextDouble(), r.nextDouble()));
  }();

  @override
  void paint(Canvas canvas, Size size) {
    final b = birth?.value ?? 1.0;
    final side = min(size.width, size.height * .62);
    final o = center.alongSize(size);

    // Cielo lejano
    final sky = Paint();
    for (final (x, y, p) in _far) {
      final tw = .5 + .5 * sin(m.time * (.3 + p) + p * 40);
      sky.color = const Color(0xFFBFC8FF).withValues(alpha: (.05 + .22 * tw * p) * b);
      canvas.drawCircle(Offset(x * size.width, y * size.height), .5 + p * .7, sky);
    }

    // Galaxia inclinada; la mitad trasera se dibuja antes que la esfera
    final spread = Curves.easeOutCubic.transform(b) * (1 + .05 * m.listen + .06 * m.level);
    _dust(canvas, o, side * spread, b);
    _galaxy(canvas, o, side, spread, b, front: false);
    _sphere(canvas, o, side, b);
    _galaxy(canvas, o, side, spread, b, front: true);
    if (m.listen > .01) _waves(canvas, o, side);
  }

  /// Bruma del disco: da cuerpo a la galaxia entre las estrellas.
  void _dust(Canvas canvas, Offset o, double side, double b) {
    canvas.save();
    canvas.translate(o.dx, o.dy);
    canvas.rotate(-.32);
    canvas.scale(1, .36);
    final a = (.34 + .16 * m.energy + .12 * m.level) * b * (1 - .6 * m.dim);
    canvas.drawCircle(Offset.zero, side * .56, Paint()
      ..blendMode = BlendMode.plus
      ..shader = ui.Gradient.radial(Offset.zero, side * .56, [
        const Color(0xFF8FB4FF).withValues(alpha: a), const Color(0xFF6A45E8).withValues(alpha: a * .7),
        const Color(0xFF2A3FA8).withValues(alpha: a * .3), const Color(0x00000000),
      ], const [0, .4, .72, 1]));
    canvas.restore();
  }

  void _galaxy(Canvas canvas, Offset o, double side, double spread, double b, {required bool front}) {
    const tilt = .36, roll = -.32;
    final cr = cos(roll), sr = sin(roll);
    for (var g = 0; g < _groups.length; g++) {
      final stars = _groups[g];
      final pts = Float32List(stars.length * 2);
      var n = 0;
      for (final s in stars) {
        // Giro rígido con un leve vaivén: los brazos no se deshacen con el tiempo
        final a = s.angle + m.spin * 1.6 + .05 * sin(m.time * .25 + s.phase);
        final y3 = sin(a);
        if ((y3 > 0) != front) continue;
        final r = s.radius * side * .5 * spread * (1 + .012 * sin(m.time * .8 + s.phase));
        final x = cos(a) * r, y = y3 * r * tilt + s.height * side;
        pts[n++] = o.dx + x * cr - y * sr;
        pts[n++] = o.dy + x * sr + y * cr;
      }
      final alpha = (.26 + .30 * m.energy + .22 * m.level) * b * (1 - .55 * m.dim) * (front ? 1 : .7);
      final width = (g == 3 ? 2.3 : 1.5) * (side / 380).clamp(.8, 1.6);
      final view = Float32List.sublistView(pts, 0, n);
      canvas.drawRawPoints(ui.PointMode.points, view, Paint()
        ..color = _colors[g].withValues(alpha: (alpha * .28).clamp(0, 1))
        ..strokeWidth = width * 3.2
        ..strokeCap = StrokeCap.round
        ..blendMode = BlendMode.plus);
      canvas.drawRawPoints(ui.PointMode.points, view, Paint()
        ..color = _colors[g].withValues(alpha: (alpha * 1.35).clamp(0, 1))
        ..strokeWidth = width
        ..strokeCap = StrokeCap.round
        ..blendMode = BlendMode.plus);
    }
  }

  void _sphere(Canvas canvas, Offset o, double side, double b) {
    final box = side * 1.05;
    final s = shader;
    if (s == null) {
      canvas.drawCircle(o, side * .2 * b, Paint()
        ..shader = ui.Gradient.radial(o, side * .2, const [Color(0xAA9FB4FF), Color(0x334B3BFF), Color(0x00000000)],
            const [0, .5, 1]));
      return;
    }
    final v = [box, box, m.time, m.energy, m.level, m.warm, b];
    for (var i = 0; i < v.length; i++) {
      s.setFloat(i, v[i]);
    }
    canvas.save();
    canvas.translate(o.dx - box / 2, o.dy - box / 2);
    canvas.drawRect(Offset.zero & Size.square(box), Paint()
      ..shader = s
      ..blendMode = BlendMode.srcOver
      ..colorFilter = m.dim > .02
          ? ColorFilter.mode(Color.fromRGBO(120, 130, 170, 1 - .5 * m.dim), BlendMode.modulate)
          : null);
    canvas.restore();
  }

  void _waves(Canvas canvas, Offset o, double side) {
    for (var i = 0; i < 3; i++) {
      final p = (m.time * .28 + i / 3) % 1;
      canvas.drawCircle(o, side * (.18 + .32 * p + .03 * m.level), Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.1 + 1.6 * m.level
        ..color = const Color(0xFF9FC4FF)
            .withValues(alpha: (m.listen * (1 - p) * min(1, p * 6) * (.16 + .5 * m.level)).clamp(0, 1)));
    }
  }

  @override
  bool shouldRepaint(_CorePainter old) => old.shader != shader || old.birth != birth || old.center != center;
}
