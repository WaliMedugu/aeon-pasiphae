import 'dart:math' as math;
import 'dart:ui';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'theme.dart';

/// The canvas: near-black, a faint violet bloom behind the top of the screen
/// (the moon's light), and a sparse still starfield. Motion is saved for the moon.
class OrbitBackground extends StatelessWidget {
  const OrbitBackground({super.key, required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) {
    return DecoratedBox(
      decoration: const BoxDecoration(
        color: Orbit.space,
        gradient: RadialGradient(
          center: Alignment(0, -1.05),
          radius: 0.95,
          colors: [Color(0x332D2160), Color(0x00000000)],
        ),
      ),
      child: CustomPaint(painter: _Stars(), child: child),
    );
  }
}

class _Stars extends CustomPainter {
  static final _stars = () {
    final rnd = math.Random(7); // same sky every time
    return List.generate(70, (_) => (rnd.nextDouble(), rnd.nextDouble(), rnd.nextDouble()));
  }();

  @override
  void paint(Canvas canvas, Size size) {
    final p = Paint();
    for (final (x, y, s) in _stars) {
      final big = s > 0.95;
      p.color = Colors.white.withValues(alpha: big ? 0.45 : 0.05 + s * 0.14);
      canvas.drawCircle(Offset(x * size.width, y * size.height * 0.7), big ? 1.2 : 0.4 + s * 0.6, p);
    }
  }

  @override
  bool shouldRepaint(_Stars oldDelegate) => false;
}

/// Frosted glass: heavy blur, a whisper of white, a hairline edge lit from the top.
class GlassCard extends StatelessWidget {
  const GlassCard({super.key, required this.child, this.padding = const EdgeInsets.all(20), this.tint, this.onTap, this.radius = Orbit.radius});

  final Widget child;
  final EdgeInsetsGeometry padding;
  final Color? tint;
  final VoidCallback? onTap;
  final double radius;

  @override
  Widget build(BuildContext context) {
    final border = BorderRadius.circular(radius);
    final c = tint ?? Colors.white;
    return ClipRRect(
      borderRadius: border,
      child: BackdropFilter(
        filter: ImageFilter.blur(sigmaX: 24, sigmaY: 24),
        child: Material(
          color: Colors.transparent,
          child: Ink(
            decoration: BoxDecoration(
              borderRadius: border,
              border: Border.all(color: tint?.withValues(alpha: 0.30) ?? Orbit.hairline),
              gradient: LinearGradient(
                begin: Alignment.topCenter,
                end: Alignment.bottomCenter,
                colors: [c.withValues(alpha: tint == null ? 0.075 : 0.13), c.withValues(alpha: tint == null ? 0.035 : 0.05)],
              ),
            ),
            child: InkWell(
              borderRadius: border,
              onTap: onTap,
              child: Padding(padding: padding, child: child),
            ),
          ),
        ),
      ),
    );
  }
}

/// A dark card lit from inside by a soft blob of color: for the things you can start.
class GlowCard extends StatelessWidget {
  const GlowCard({super.key, required this.child, this.color = Orbit.violet, this.onTap, this.height, this.width, this.blobAlignment = const Alignment(0.2, 0.7)});

  final Widget child;
  final Color color;
  final VoidCallback? onTap;
  final double? height;
  final double? width;
  final Alignment blobAlignment;

  @override
  Widget build(BuildContext context) {
    final border = BorderRadius.circular(Orbit.radius);
    return SizedBox(
      height: height,
      width: width,
      child: ClipRRect(
        borderRadius: border,
        child: Material(
          color: Orbit.spaceHigh,
          child: InkWell(
            onTap: onTap,
            child: Stack(
              children: [
                Positioned.fill(
                  child: DecoratedBox(
                    decoration: BoxDecoration(
                      gradient: RadialGradient(
                        center: blobAlignment,
                        radius: 0.85,
                        colors: [color.withValues(alpha: 0.55), color.withValues(alpha: 0.12), Colors.transparent],
                        stops: const [0.0, 0.45, 1.0],
                      ),
                    ),
                  ),
                ),
                Positioned.fill(
                  child: DecoratedBox(
                    decoration: BoxDecoration(borderRadius: border, border: Border.all(color: Orbit.hairline)),
                  ),
                ),
                Padding(padding: const EdgeInsets.all(18), child: child),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// The light "dashboard" panel: white paper on the black canvas.
class PaperCard extends StatelessWidget {
  const PaperCard({super.key, required this.child, this.padding = const EdgeInsets.all(22), this.onTap});

  final Widget child;
  final EdgeInsetsGeometry padding;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final border = BorderRadius.circular(32);
    return Material(
      color: Orbit.paper,
      borderRadius: border,
      child: InkWell(
        borderRadius: border,
        onTap: onTap,
        child: Padding(
          padding: padding,
          child: DefaultTextStyle.merge(style: const TextStyle(color: Orbit.paperInk), child: child),
        ),
      ),
    );
  }
}

/// Label above a group: "Now", "Setup". Quiet, sentence case.
class SectionLabel extends StatelessWidget {
  const SectionLabel(this.text, {super.key, this.trailing});

  final String text;
  final Widget? trailing;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(4, 28, 4, 12),
      child: Row(
        children: [
          Expanded(child: Text(text, style: const TextStyle(fontSize: 17, color: Orbit.ink, fontWeight: FontWeight.w500, letterSpacing: -0.3))),
          ?trailing,
        ],
      ),
    );
  }
}

/// Screen title in the same voice everywhere.
class ScreenTitle extends StatelessWidget {
  const ScreenTitle(this.title, {super.key, this.subtitle, this.trailing, this.leading});

  final String title;
  final String? subtitle;
  final Widget? trailing;
  final Widget? leading;

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    return Padding(
      padding: const EdgeInsets.fromLTRB(4, 12, 4, 4),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.end,
        children: [
          if (leading != null) ...[leading!, const SizedBox(width: 12)],
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(title, style: t.headlineMedium),
                if (subtitle != null) ...[
                  const SizedBox(height: 6),
                  Text(subtitle!, style: t.bodyMedium),
                ],
              ],
            ),
          ),
          ?trailing,
        ],
      ),
    );
  }
}

/// A round glass button: back, close, settings.
class IconCircle extends StatelessWidget {
  const IconCircle({super.key, required this.icon, this.onTap, this.size = 44, this.tooltip, this.filled = false});

  final IconData icon;
  final VoidCallback? onTap;
  final double size;
  final String? tooltip;
  final bool filled;

  @override
  Widget build(BuildContext context) {
    final button = Material(
      color: filled ? Orbit.ink : Orbit.glass,
      shape: const CircleBorder(side: BorderSide(color: Orbit.hairline)),
      child: InkWell(
        customBorder: const CircleBorder(),
        onTap: onTap == null
            ? null
            : () {
                HapticFeedback.selectionClick();
                onTap!();
              },
        child: SizedBox(width: size, height: size, child: Icon(icon, size: size * 0.46, color: filled ? Orbit.space : Orbit.ink)),
      ),
    );
    return tooltip == null ? button : Tooltip(message: tooltip!, child: button);
  }
}

/// Small rounded tag: "@designer", "Free beta", "Online".
class Pill extends StatelessWidget {
  const Pill(this.text, {super.key, this.color, this.icon, this.solid = false});

  final String text;
  final Color? color;
  final IconData? icon;
  final bool solid;

  @override
  Widget build(BuildContext context) {
    final c = color ?? Orbit.inkSoft;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
      decoration: BoxDecoration(
        color: solid ? c : c.withValues(alpha: 0.10),
        borderRadius: BorderRadius.circular(20),
        border: solid ? null : Border.all(color: c.withValues(alpha: 0.22)),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (icon != null) ...[Icon(icon, size: 14, color: solid ? Orbit.space : c), const SizedBox(width: 6)],
          Text(text, style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w500, color: solid ? Orbit.space : c)),
        ],
      ),
    );
  }
}

/// "521 / Followers": a big thin number over a quiet label.
class Stat extends StatelessWidget {
  const Stat(this.value, this.label, {super.key, this.dark = true});

  final String value;
  final String label;
  final bool dark;

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(value, style: TextStyle(fontSize: 26, fontWeight: FontWeight.w400, letterSpacing: -0.8, color: dark ? Orbit.ink : Orbit.paperInk)),
        const SizedBox(height: 2),
        Text(label, style: TextStyle(fontSize: 13, color: dark ? Orbit.inkFaint : Orbit.paperSoft)),
      ],
    );
  }
}

/// A row inside a card: icon, title, subtitle, trailing.
class OrbitRow extends StatelessWidget {
  const OrbitRow({super.key, this.icon, this.iconColor, required this.title, this.subtitle, this.trailing, this.onTap, this.dense = false});

  final IconData? icon;
  final Color? iconColor;
  final String title;
  final String? subtitle;
  final Widget? trailing;
  final VoidCallback? onTap;
  final bool dense;

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(Orbit.radiusSmall),
      child: Padding(
        padding: EdgeInsets.symmetric(vertical: dense ? 9 : 13, horizontal: 2),
        child: Row(
          children: [
            if (icon != null) ...[
              Container(
                width: 40,
                height: 40,
                decoration: BoxDecoration(
                  color: (iconColor ?? Orbit.ink).withValues(alpha: 0.08),
                  shape: BoxShape.circle,
                  border: Border.all(color: Orbit.hairline),
                ),
                child: Icon(icon, size: 19, color: iconColor ?? Orbit.ink),
              ),
              const SizedBox(width: 14),
            ],
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(title, style: t.titleMedium?.copyWith(fontSize: dense ? 14.5 : 15.5)),
                  if (subtitle != null && subtitle!.isNotEmpty) ...[
                    const SizedBox(height: 2),
                    Text(subtitle!, style: t.bodySmall?.copyWith(color: Orbit.inkSoft, fontSize: 13), maxLines: 3, overflow: TextOverflow.ellipsis),
                  ],
                ],
              ),
            ),
            if (trailing != null) ...[const SizedBox(width: 10), trailing!],
          ],
        ),
      ),
    );
  }
}

/// Floating frosted pill with icons only. The middle item (Ask) glows.
class OrbitNav extends StatelessWidget {
  const OrbitNav({super.key, required this.index, required this.onSelect, required this.items, this.glow});

  final int index;
  final ValueChanged<int> onSelect;

  /// icon, selected icon, label (for accessibility), badge count
  final List<(IconData, IconData, String, int)> items;

  /// Index of the item that always glows (the assistant).
  final int? glow;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(28, 0, 28, 14),
      child: ClipRRect(
        borderRadius: BorderRadius.circular(34),
        child: BackdropFilter(
          filter: ImageFilter.blur(sigmaX: 28, sigmaY: 28),
          child: Container(
            height: 68,
            decoration: BoxDecoration(
              color: const Color(0xB31A1A1F),
              borderRadius: BorderRadius.circular(34),
              border: Border.all(color: Orbit.hairline),
            ),
            child: Row(
              children: [
                for (final (i, (icon, iconOn, label, badge)) in items.indexed)
                  Expanded(
                    child: Semantics(
                      selected: i == index,
                      button: true,
                      label: label,
                      child: InkResponse(
                        radius: 30,
                        onTap: () {
                          HapticFeedback.selectionClick();
                          onSelect(i);
                        },
                        child: Center(
                          child: Badge(
                            isLabelVisible: badge > 0,
                            backgroundColor: Orbit.amber,
                            textColor: Orbit.space,
                            label: Text('$badge'),
                            child: i == glow ? _GlowIcon(icon: i == index ? iconOn : icon, on: i == index) : AnimatedSwitcher(
                              duration: const Duration(milliseconds: 200),
                              child: Icon(i == index ? iconOn : icon, key: ValueKey(i == index), size: 25, color: i == index ? Orbit.ink : Orbit.inkFaint),
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _GlowIcon extends StatelessWidget {
  const _GlowIcon({required this.icon, required this.on});

  final IconData icon;
  final bool on;

  @override
  Widget build(BuildContext context) {
    return Container(
      width: 46,
      height: 46,
      decoration: BoxDecoration(
        shape: BoxShape.circle,
        gradient: on ? Orbit.glow : null,
        color: on ? null : Orbit.glass,
        boxShadow: [BoxShadow(color: Orbit.violet.withValues(alpha: on ? 0.55 : 0.25), blurRadius: on ? 22 : 14, spreadRadius: -4)],
      ),
      child: Icon(icon, size: 23, color: on ? Orbit.space : Orbit.violet),
    );
  }
}

/// Short relative time: "now", "12s", "4m", "2h", "3d".
String ago(DateTime t, [DateTime? now]) {
  final d = (now ?? DateTime.now()).difference(t);
  if (d.inSeconds < 5) return 'now';
  if (d.inSeconds < 60) return '${d.inSeconds}s';
  if (d.inMinutes < 60) return '${d.inMinutes}m';
  if (d.inHours < 24) return '${d.inHours}h';
  return '${d.inDays}d';
}

/// Google's four-color "G", drawn (icon sets don't ship brand marks).
class GoogleMark extends StatelessWidget {
  const GoogleMark({super.key, this.size = 20});

  final double size;

  @override
  Widget build(BuildContext context) => SizedBox(width: size, height: size, child: CustomPaint(painter: _GooglePainter()));
}

class _GooglePainter extends CustomPainter {
  @override
  void paint(Canvas canvas, Size size) {
    final w = size.width * 0.2;
    final r = (size.width - w) / 2;
    final c = Offset(size.width / 2, size.height / 2);
    final rect = Rect.fromCircle(center: c, radius: r);
    final p = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = w;
    double rad(double d) => d * math.pi / 180;
    void arc(Color color, double from, double to) => canvas.drawArc(rect, rad(from), rad(to - from), false, p..color = color);
    arc(const Color(0xFFEA4335), -150, -42); // red, top
    arc(const Color(0xFFFBBC05), 150, 210); // yellow, left
    arc(const Color(0xFF34A853), 45, 150); // green, bottom
    arc(const Color(0xFF4285F4), 0, 45); // blue, right
    canvas.drawRect(Rect.fromLTWH(c.dx, c.dy - w / 2, r + w / 2, w), Paint()..color = const Color(0xFF4285F4));
  }

  @override
  bool shouldRepaint(_GooglePainter oldDelegate) => false;
}

/// Pasiphae's mark until the logo asset lands: a crescent moon in the glow.
class LogoMark extends StatelessWidget {
  const LogoMark({super.key, this.size = 32});

  final double size;

  @override
  Widget build(BuildContext context) {
    return Container(
      width: size,
      height: size,
      decoration: BoxDecoration(
        shape: BoxShape.circle,
        gradient: Orbit.glow,
        boxShadow: [BoxShadow(color: Orbit.violet.withValues(alpha: 0.45), blurRadius: size * 0.6, spreadRadius: -size * 0.15)],
      ),
      child: CustomPaint(painter: _CrescentPainter()),
    );
  }
}

class _CrescentPainter extends CustomPainter {
  @override
  void paint(Canvas canvas, Size size) {
    final c = Offset(size.width / 2, size.height / 2);
    final r = size.width * 0.27;
    final moon = Path()..addOval(Rect.fromCircle(center: c, radius: r));
    final bite = Path()..addOval(Rect.fromCircle(center: c + Offset(r * 0.55, -r * 0.35), radius: r * 0.92));
    canvas.drawPath(Path.combine(PathOperation.difference, moon, bite), Paint()..color = Orbit.space);
  }

  @override
  bool shouldRepaint(_CrescentPainter oldDelegate) => false;
}
