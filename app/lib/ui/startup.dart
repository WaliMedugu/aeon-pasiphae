import 'package:flutter/material.dart';

import 'orb.dart';
import 'theme.dart';

/// The moment Pasiphae wakes: darkness, the moon arrives, its name settles
/// under it, and the app is revealed beneath. About two seconds, once per launch.
class StartupSequence extends StatefulWidget {
  const StartupSequence({super.key, required this.child});
  final Widget child;

  @override
  State<StartupSequence> createState() => _StartupSequenceState();
}

class _StartupSequenceState extends State<StartupSequence> with SingleTickerProviderStateMixin {
  late final AnimationController _c = AnimationController(vsync: this, duration: const Duration(milliseconds: 2100));
  bool _done = false;

  @override
  void initState() {
    super.initState();
    _c.forward().whenComplete(() {
      if (mounted) setState(() => _done = true);
    });
  }

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (_done) return widget.child;
    // Each part has its own stretch of the two seconds.
    Animation<double> part(double from, double to, [Curve curve = Curves.easeOutCubic]) =>
        CurvedAnimation(parent: _c, curve: Interval(from, to, curve: curve));
    final orbIn = part(0.0, 0.42);
    final nameIn = part(0.26, 0.6);
    final lift = part(0.72, 1.0, Curves.easeInOutCubic);

    return Stack(
      fit: StackFit.expand,
      children: [
        widget.child,
        AnimatedBuilder(
          animation: _c,
          builder: (context, _) => IgnorePointer(
            ignoring: lift.value > 0.6,
            child: Opacity(
              opacity: 1 - lift.value,
              child: ColoredBox(
                color: Orbit.space,
                child: Center(
                  child: Transform.scale(
                    // It drifts toward you slightly as the curtain lifts.
                    scale: 1 + 0.06 * lift.value,
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Opacity(
                          opacity: orbIn.value,
                          child: Transform.scale(
                            scale: 0.72 + 0.28 * orbIn.value,
                            child: const PresenceOrb(state: OrbState.ready, size: 210),
                          ),
                        ),
                        const SizedBox(height: 6),
                        Opacity(
                          opacity: nameIn.value,
                          child: Text(
                            'Pasiphae',
                            style: TextStyle(
                              fontFamily: Orbit.font,
                              fontSize: 34,
                              fontWeight: FontWeight.w400,
                              color: Orbit.ink,
                              // Letters settle in from wide to natural.
                              letterSpacing: 14 * (1 - nameIn.value) - 0.6,
                              decoration: TextDecoration.none,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ],
    );
  }
}
