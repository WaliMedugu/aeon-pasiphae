import 'dart:math' as math;

import 'package:flutter/material.dart';

import 'theme.dart';

/// Pasiphae's mark: a crescent moon painted in one brush stroke.
///
/// The brush enters at the upper tip, swells as it sweeps round the back of the
/// moon, and runs dry towards the lower tip, where bristle streaks break the ink.
/// Every edge wobbles a little, so it reads as painted, not plotted. [boil]
/// moves the wobble the way hand-drawn animation shimmers between drawings (0 for
/// the still mark). [dry] adds the bristle streaks; leave it off below ~40px.
Path crescentPath(Rect box, {double boil = 0, int seed = 3, bool dry = true}) {
  final side = box.shortestSide;
  final c = box.center;
  final rnd = math.Random(seed);
  final r = side * 0.335; // the stroke's centreline
  final w = side * 0.27; // its widest
  const tilt = -0.42; // the opening faces up and to the right, like a waxing moon
  const a0 = tilt + 0.95; // lower tip... (angles run clockwise in screen space)
  const span = math.pi * 2 - 1.9;

  // Slow harmonics per edge, fixed per seed so the mark is always the same mark.
  List<(int, double, double)> harmonics(double amp) => [
        for (var k = 2; k <= 7; k++) (k, amp / (k - 0.5) * (0.6 + rnd.nextDouble() * 0.8), rnd.nextDouble() * math.pi * 2),
      ];
  final outerH = harmonics(0.035);
  final innerH = harmonics(0.05);
  double wob(List<(int, double, double)> h, double t) {
    var v = 0.0;
    for (final (k, amp, phase) in h) {
      v += amp * math.sin(k * t * math.pi + phase + boil * (0.7 + k * 0.13));
    }
    return v;
  }

  // Pressure along the stroke: quick attack at the upper tip, long dry release at the lower.
  double width(double t) => w * math.pow(math.sin(math.pi * math.pow(t, 0.85)), 0.75).toDouble();
  Offset at(double t, double radius) {
    // t = 0 at the upper tip, 1 at the lower tip, sweeping round the left.
    final a = a0 + span - t * span;
    return c + Offset(math.cos(a), math.sin(a)) * radius;
  }

  const steps = 120;
  final stroke = Path();
  for (var i = 0; i <= steps; i++) {
    final t = i / steps;
    final p = at(t, r + width(t) / 2 * (1 + wob(outerH, t)) + side * 0.004 * wob(innerH, t * 3));
    i == 0 ? stroke.moveTo(p.dx, p.dy) : stroke.lineTo(p.dx, p.dy);
  }
  for (var i = steps; i >= 0; i--) {
    final t = i / steps;
    final p = at(t, r - width(t) / 2 * (1 + wob(innerH, t)));
    stroke.lineTo(p.dx, p.dy);
  }
  stroke.close();
  if (!dry) return stroke;

  // Dry brush: thin gaps where the bristles ran out of ink, growing toward the tail.
  var out = stroke;
  for (final (offset, from, thick) in [(-0.16, 0.76, 0.013), (0.20, 0.84, 0.010), (0.36, 0.68, 0.008)]) {
    final gap = Path();
    const n = 40;
    for (var i = 0; i <= n; i++) {
      final t = from + (0.975 - from) * i / n;
      final g = side * thick * math.sin(math.pi * i / n);
      final p = at(t, r + width(t) * offset + g / 2);
      i == 0 ? gap.moveTo(p.dx, p.dy) : gap.lineTo(p.dx, p.dy);
    }
    for (var i = n; i >= 0; i--) {
      final t = from + (0.975 - from) * i / n;
      final g = side * thick * math.sin(math.pi * i / n);
      final p = at(t, r + width(t) * offset - g / 2);
      gap.lineTo(p.dx, p.dy);
    }
    gap.close();
    out = Path.combine(PathOperation.difference, out, gap);
  }
  return out;
}

/// The mark on its own, in woad (or any [color]).
class Crescent extends StatelessWidget {
  const Crescent({super.key, this.size = 32, this.color});

  final double size;
  final Color? color;

  @override
  Widget build(BuildContext context) => SizedBox.square(dimension: size, child: CustomPaint(painter: _CrescentPainter(color ?? Orbit.violet)));
}

class _CrescentPainter extends CustomPainter {
  const _CrescentPainter(this.color);

  final Color color;

  @override
  void paint(Canvas canvas, Size size) => canvas.drawPath(crescentPath(Offset.zero & size, dry: size.shortestSide >= 40), Paint()..color = color);

  @override
  bool shouldRepaint(_CrescentPainter old) => old.color != color;
}

/// The app-icon lockup: a vellum crescent on a woad tile. Used where the mark
/// needs to hold its own at small sizes (sign-in, about, the launcher).
class LogoTile extends StatelessWidget {
  const LogoTile({super.key, this.size = 32});

  final double size;

  @override
  Widget build(BuildContext context) {
    return Container(
      width: size,
      height: size,
      decoration: BoxDecoration(color: Orbit.brandWoad, borderRadius: BorderRadius.circular(size * 0.24)),
      padding: EdgeInsets.all(size * 0.2),
      child: CustomPaint(painter: const _CrescentPainter(Orbit.brandMoon)),
    );
  }
}
