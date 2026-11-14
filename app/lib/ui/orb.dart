import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';

import 'theme.dart';

/// What the moon is saying.
enum OrbState {
  /// Accessibility off: a cold, dim moon, dashed orbit, nothing moves.
  off,

  /// On, but Claude can't reach it (not paired / relay down): grey, slow drift.
  offline,

  /// Claude can reach the phone: full moon, slow orbit, breathing glow.
  ready,

  /// Claude is acting right now: bright, fast orbit with a comet tail, pulses.
  acting,

  /// You paused it: eclipsed to a crescent, orbit frozen, amber.
  paused,
}

/// Pasiphae's presence: a moon with a satellite (Claude) in orbit around it.
/// The motion *is* the status, so you can read it from across the room.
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

  Color get _glow => switch (state) {
        OrbState.ready => Orbit.violet,
        OrbState.acting => Orbit.violet,
        OrbState.paused => Orbit.amber,
        OrbState.offline => Orbit.inkFaint,
        OrbState.off => const Color(0xFF3A3650),
      };

  @override
  void paint(Canvas canvas, Size size) {
    final f = frame.value;
    final c = size.center(Offset.zero);
    final r = size.shortestSide * 0.2;
    final a = size.shortestSide * 0.44; // orbit half-width
    final b = size.shortestSide * 0.15; // orbit half-height
    final breathe = state == OrbState.ready ? (math.sin(f.time * 1.6) + 1) / 2 : (state == OrbState.acting ? 1.0 : 0.3);

    // 1. Halo
    final haloR = r * (2.2 + 0.35 * breathe);
    canvas.drawCircle(
      c,
      haloR,
      Paint()
        ..shader = RadialGradient(colors: [
          _glow.withValues(alpha: state == OrbState.off ? 0.10 : 0.34 + 0.12 * breathe),
          _glow.withValues(alpha: 0),
        ]).createShader(Rect.fromCircle(center: c, radius: haloR)),
    );

    // 2. Pulse rings while acting
    if (state == OrbState.acting) {
      for (var i = 0; i < 2; i++) {
        final p = ((f.time / 1.2) + i / 2) % 1.0;
        canvas.drawCircle(
          c,
          r * (1.05 + p * 1.6),
          Paint()
            ..style = PaintingStyle.stroke
            ..strokeWidth = 1.5
            ..color = Orbit.violet.withValues(alpha: (1 - p) * 0.5),
        );
      }
    }

    // 3. Back half of the orbit (behind the moon)
    _orbitArc(canvas, c, a, b, math.pi, math.pi, front: false);
    final sat = _satellite(c, a, b, f.phase);
    final satInFront = math.sin(f.phase) > 0;
    if (!satInFront) _drawSatellite(canvas, c, a, b, f, sat, front: false);

    // 4. The moon
    final moonRect = Rect.fromCircle(center: c, radius: r);
    final dim = state == OrbState.off ? 0.45 : (state == OrbState.offline ? 0.7 : 1.0);
    canvas.drawCircle(
      c,
      r,
      Paint()
        ..shader = RadialGradient(
          center: const Alignment(-0.35, -0.4),
          radius: 1.1,
          colors: [
            Color.lerp(Colors.black, Orbit.moon, dim)!,
            Color.lerp(Colors.black, const Color(0xFFC9BFFF), dim)!,
            Color.lerp(Colors.black, const Color(0xFF6B5BD6), dim * 0.9)!,
          ],
          stops: const [0.0, 0.55, 1.0],
        ).createShader(moonRect),
    );
    // Craters: quiet texture so it reads as a moon, not a dot.
    final crater = Paint()..color = Colors.black.withValues(alpha: 0.07 * dim);
    canvas.drawCircle(c + Offset(r * 0.32, -r * 0.18), r * 0.16, crater);
    canvas.drawCircle(c + Offset(-r * 0.25, r * 0.35), r * 0.11, crater);
    canvas.drawCircle(c + Offset(r * 0.05, r * 0.05), r * 0.07, crater);

    // 5. Eclipse → crescent when paused
    if (f.eclipse > 0.01) {
      canvas.save();
      canvas.clipPath(Path()..addOval(moonRect));
      canvas.drawCircle(
        c + Offset(r * (1.1 - 0.75 * f.eclipse), -r * 0.08 * f.eclipse),
        r * 1.02,
        Paint()..color = Orbit.space.withValues(alpha: 0.92 * f.eclipse),
      );
      canvas.restore();
      canvas.drawCircle(
        c,
        r,
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = 1.2
          ..color = Orbit.amber.withValues(alpha: 0.35 * f.eclipse),
      );
    }

    // 6. Front half of the orbit and satellite
    _orbitArc(canvas, c, a, b, 0, math.pi, front: true);
    if (satInFront) _drawSatellite(canvas, c, a, b, f, sat, front: true);
  }

  Offset _satellite(Offset c, double a, double b, double phase) {
    final x = a * math.cos(phase);
    final y = b * math.sin(phase);
    return c + Offset(x * math.cos(_tilt) - y * math.sin(_tilt), x * math.sin(_tilt) + y * math.cos(_tilt));
  }

  void _orbitArc(Canvas canvas, Offset c, double a, double b, double start, double sweep, {required bool front}) {
    final paint = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = front ? 1.4 : 1.0
      ..color = (state == OrbState.off || state == OrbState.offline ? Orbit.inkFaint : Orbit.violet).withValues(alpha: front ? 0.55 : 0.22);
    canvas.save();
    canvas.translate(c.dx, c.dy);
    canvas.rotate(_tilt);
    final rect = Rect.fromCenter(center: Offset.zero, width: a * 2, height: b * 2);
    if (state == OrbState.off) {
      // Dashed: "not connected to anything".
      const dashes = 18;
      for (var i = 0; i < dashes; i++) {
        canvas.drawArc(rect, start + sweep * i / dashes, sweep / dashes * 0.5, false, paint);
      }
    } else {
      canvas.drawArc(rect, start, sweep, false, paint);
    }
    canvas.restore();
  }

  void _drawSatellite(Canvas canvas, Offset c, double a, double b, _Frame f, Offset at, {required bool front}) {
    if (state == OrbState.off) return;
    final color = switch (state) {
      OrbState.paused => Orbit.amber,
      OrbState.offline => Orbit.inkFaint,
      _ => Orbit.mint,
    };
    // Comet tail while acting
    if (state == OrbState.acting) {
      for (var i = 1; i <= 10; i++) {
        final p = _satellite(c, a, b, f.phase - i * 0.07);
        canvas.drawCircle(p, 4.2 * (1 - i / 11), Paint()..color = color.withValues(alpha: 0.5 * (1 - i / 11)));
      }
    }
    final rad = front ? 5.5 : 4.0;
    canvas.drawCircle(at, rad * 2.6, Paint()..color = color.withValues(alpha: front ? 0.25 : 0.12));
    canvas.drawCircle(at, rad, Paint()..color = color.withValues(alpha: front ? 1 : 0.6));
  }

  @override
  bool shouldRepaint(_OrbPainter old) => old.state != state || old.frame != frame;
}
