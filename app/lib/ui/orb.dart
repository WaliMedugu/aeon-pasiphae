import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';

import 'mark.dart';
import 'theme.dart';

/// What the moon is saying.
enum OrbState {
  /// Accessibility off: an outlined moon, dashed orbit, nothing moves.
  off,

  /// On, but Claude can't reach it (not paired / relay down): grey, slow drift.
  offline,

  /// Your agent can reach the phone: woad crescent, satellite on a slow orbit.
  ready,

  /// Acting right now: the crescent's edge boils, the satellite runs.
  acting,

  /// You paused it: ochre, orbit frozen, the full moon's outline held around it.
  paused,
}

/// Pasiphae's presence: the brushed crescent with a satellite (your agent) in orbit.
/// The motion *is* the status: still while it waits, its edge boiling while it works.
/// Honors "remove animations": then it's a still image of the same state.
class PresenceOrb extends StatefulWidget {
  const PresenceOrb({super.key, required this.state, this.size = 240});

  final OrbState state;
  final double size;

  @override
  State<PresenceOrb> createState() => _PresenceOrbState();
}

class _PresenceOrbState extends State<PresenceOrb> with SingleTickerProviderStateMixin {
  late final Ticker _ticker = createTicker(_tick);
  final _frame = ValueNotifier<_Frame>(const _Frame(phase: 0.35 * math.pi, time: 0, eclipse: 0));
  Duration _last = Duration.zero;
  double _phase = 0.35 * math.pi;
  double _time = 0;
  double _eclipse = 0; // eased toward 1 when paused

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final still = MediaQuery.maybeDisableAnimationsOf(context) ?? false;
    if (still && _ticker.isActive) _ticker.stop();
    if (!still && !_ticker.isActive) _ticker.start();
    if (still) {
      _eclipse = widget.state == OrbState.paused ? 1 : 0;
      _frame.value = _Frame(phase: _phase, time: _time, eclipse: _eclipse);
    }
  }

  void _tick(Duration elapsed) {
    final dt = (elapsed - _last).inMicroseconds / 1e6;
    _last = elapsed;
    if (dt <= 0 || dt > 0.25) return;
    final speed = switch (widget.state) {
      OrbState.acting => 2 * math.pi / 1.4,
      OrbState.ready => 2 * math.pi / 9,
      OrbState.offline => 2 * math.pi / 30,
      OrbState.paused || OrbState.off => 0.0,
    };
    _phase = (_phase + speed * dt) % (2 * math.pi);
    _time += dt;
    final target = widget.state == OrbState.paused ? 1.0 : 0.0;
    _eclipse += (target - _eclipse) * math.min(1, dt * 4); // ease the eclipse in/out
    _frame.value = _Frame(phase: _phase, time: _time, eclipse: _eclipse);
  }

  @override
  void dispose() {
    _ticker.dispose();
    _frame.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Semantics(
      label: switch (widget.state) {
        OrbState.off => 'Pasiphae is switched off',
        OrbState.offline => 'Pasiphae is waiting for a connection',
        OrbState.ready => 'Pasiphae is ready',
        OrbState.acting => 'Claude is using your phone now',
        OrbState.paused => 'Pasiphae is paused',
      },
      child: RepaintBoundary(
        child: CustomPaint(
          size: Size.square(widget.size),
          painter: _OrbPainter(_frame, widget.state),
        ),
      ),
    );
  }
}

class _Frame {
  const _Frame({required this.phase, required this.time, required this.eclipse});
  final double phase;
  final double time;
  final double eclipse;
}

class _OrbPainter extends CustomPainter {
  _OrbPainter(this.frame, this.state) : super(repaint: frame);

  final ValueNotifier<_Frame> frame;
  final OrbState state;

  static const _tilt = -0.32; // radians: a slightly inclined orbit

  Color get _moon => switch (state) {
        OrbState.ready || OrbState.acting => Orbit.violet,
        OrbState.paused => Orbit.amber,
        OrbState.offline => Orbit.inkFaint,
        OrbState.off => Orbit.hairline,
      };

  /// Flat, printed look: one ink colour per part, no glow, no gradient.
  /// The crescent is the hand-brushed mark; while Pasiphae acts its edge "boils"
  /// like a hand-drawn animation, and the satellite (your agent) runs its orbit.
  @override
  void paint(Canvas canvas, Size size) {
    final f = frame.value;
    final c = size.center(Offset.zero);
    final a = size.shortestSide * 0.44; // orbit half-width
    final b = size.shortestSide * 0.15; // orbit half-height
    final moonBox = Rect.fromCircle(center: c, radius: size.shortestSide * 0.24);

    _orbitArc(canvas, c, a, b, math.pi, math.pi, front: false);
    final sat = _satellite(c, a, b, f.phase);
    final satInFront = math.sin(f.phase) > 0;
    if (!satInFront) _drawSatellite(canvas, sat, front: false);

    // The boil steps (about 8 drawings a second), like animation on twos, not a smooth morph.
    final boil = state == OrbState.acting ? (f.time * 8).floorToDouble() * 0.9 : 0.0;
    final moon = crescentPath(moonBox, boil: boil, dry: moonBox.width >= 40);
    if (state == OrbState.off) {
      canvas.drawPath(moon, Paint()..color = Orbit.space); // the back of the orbit passes behind it
      _dashed(canvas, moon, Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.4
        ..color = Orbit.inkFaint);
    } else {
      canvas.drawPath(moon, Paint()..color = _moon);
    }
    // Paused: the full moon's outline returns around the crescent, like an eclipse held still.
    if (f.eclipse > 0.01) {
      canvas.drawOval(
        moonBox.deflate(moonBox.width * 0.04),
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = 1.4
          ..color = Orbit.amber.withValues(alpha: 0.7 * f.eclipse),
      );
    }

    _orbitArc(canvas, c, a, b, 0, math.pi, front: true);
    if (satInFront) _drawSatellite(canvas, sat, front: true);
  }

  void _dashed(Canvas canvas, Path path, Paint paint) {
    for (final m in path.computeMetrics()) {
      for (var d = 0.0; d < m.length; d += 9) {
        canvas.drawPath(m.extractPath(d, math.min(d + 4.5, m.length)), paint);
      }
    }
  }

  Offset _satellite(Offset c, double a, double b, double phase) {
    final x = a * math.cos(phase);
    final y = b * math.sin(phase);
    return c + Offset(x * math.cos(_tilt) - y * math.sin(_tilt), x * math.sin(_tilt) + y * math.cos(_tilt));
  }

  void _orbitArc(Canvas canvas, Offset c, double a, double b, double start, double sweep, {required bool front}) {
    final paint = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = front ? 1.3 : 1.0
      ..strokeCap = StrokeCap.round
      ..color = Orbit.ink.withValues(alpha: state == OrbState.off || state == OrbState.offline ? 0.18 : (front ? 0.42 : 0.2));
    canvas.save();
    canvas.translate(c.dx, c.dy);
    canvas.rotate(_tilt);
    final rect = Rect.fromCenter(center: Offset.zero, width: a * 2, height: b * 2);
    if (state == OrbState.off) {
      const dashes = 18; // "not connected to anything"
      for (var i = 0; i < dashes; i++) {
        canvas.drawArc(rect, start + sweep * i / dashes, sweep / dashes * 0.5, false, paint);
      }
    } else {
      canvas.drawArc(rect, start, sweep, false, paint);
    }
    canvas.restore();
  }

  void _drawSatellite(Canvas canvas, Offset at, {required bool front}) {
    if (state == OrbState.off) return;
    final color = switch (state) {
      OrbState.paused => Orbit.amber,
      OrbState.offline => Orbit.inkFaint,
      _ => Orbit.mint,
    };
    final rad = front ? 5.0 : 3.8;
    canvas.drawCircle(at, rad + 2.5, Paint()..color = Orbit.space); // a paper gap where it crosses the line
    canvas.drawCircle(at, rad, Paint()..color = color.withValues(alpha: front ? 1 : 0.55));
  }

  @override
  bool shouldRepaint(_OrbPainter old) => old.state != state || old.frame != frame;
}
