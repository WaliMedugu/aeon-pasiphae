import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'icons.dart';
import 'mark.dart';
import 'theme.dart';

// Vellum components. See docs/BRAND.md.
//
// The rules every piece follows: paper surfaces separated by tone and a 1px
// hairline (never a shadow or blur); icons bare, not in bubbles; titles in the
// serif when Pasiphae is speaking or naming a place, sans for everything you
// work with; sentence case; colour only where it means something.

/// The page: plain vellum (night paper in dark mode).
class OrbitBackground extends StatelessWidget {
  const OrbitBackground({super.key, required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) => ColoredBox(color: Orbit.space, child: child);
}

/// A group of rows on a sheet of paper: lighter than the page, hairline edge.
/// [tint] washes it with a signal colour, for a card that is about that signal.
class GlassCard extends StatelessWidget {
  const GlassCard({super.key, required this.child, this.padding = const EdgeInsets.all(18), this.tint, this.onTap, this.radius = Orbit.radius});

  final Widget child;
  final EdgeInsetsGeometry padding;
  final Color? tint;
  final VoidCallback? onTap;
  final double radius;

  @override
  Widget build(BuildContext context) {
    final t = tint;
    final fill = t == null ? Orbit.spaceHigh : Color.alphaBlend(t.withValues(alpha: Orbit.dark ? 0.12 : 0.07), Orbit.spaceHigh);
    return Material(
      color: fill,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(radius), side: BorderSide(color: t?.withValues(alpha: 0.35) ?? Orbit.hairline)),
      clipBehavior: Clip.antiAlias,
      child: InkWell(onTap: onTap, child: Padding(padding: padding, child: child)),
    );
  }
}

/// A linen card washed flat with a colour: for the things you can start.
class GlowCard extends StatelessWidget {
  const GlowCard({super.key, required this.child, this.color, this.onTap, this.height, this.width, this.blobAlignment = const Alignment(0.2, 0.7)});

  final Widget child;
  final Color? color;
  final VoidCallback? onTap;
  final double? height;
  final double? width;

  /// Kept for callers; the wash is flat.
  final Alignment blobAlignment;

  @override
  Widget build(BuildContext context) {
    final c = color ?? Orbit.violet;
    return SizedBox(
      height: height,
      width: width,
      child: Material(
        color: Color.alphaBlend(c.withValues(alpha: Orbit.dark ? 0.14 : 0.08), Orbit.nebula),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(Orbit.radius), side: BorderSide(color: c.withValues(alpha: 0.22))),
        clipBehavior: Clip.antiAlias,
        child: InkWell(onTap: onTap, child: Padding(padding: const EdgeInsets.all(16), child: child)),
      ),
    );
  }
}

/// The inverse panel: carbon on vellum (vellum on night), for the one thing on a
/// screen that matters most.
class PaperCard extends StatelessWidget {
  const PaperCard({super.key, required this.child, this.padding = const EdgeInsets.all(20), this.onTap});

  final Widget child;
  final EdgeInsetsGeometry padding;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final border = BorderRadius.circular(Orbit.radius + 4);
    return Material(
      color: Orbit.paper,
      borderRadius: border,
      child: InkWell(
        borderRadius: border,
        onTap: onTap,
        child: Padding(
          padding: padding,
          child: DefaultTextStyle.merge(style: TextStyle(color: Orbit.paperInk), child: child),
        ),
      ),
    );
  }
}

/// The small header above a group of rows: quiet, sentence case.
class SectionLabel extends StatelessWidget {
  const SectionLabel(this.text, {super.key, this.trailing});

  final String text;
  final Widget? trailing;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(4, 26, 4, 10),
      child: Row(
        children: [
          Expanded(
            child: Semantics(
              header: true,
              child: Text(text, style: TextStyle(fontSize: 14, color: Orbit.inkSoft, fontWeight: FontWeight.w500)),
            ),
          ),
          ?trailing,
        ],
      ),
    );
  }
}

/// A page's own heading, in the serif: Pasiphae naming the place you're in.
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
      padding: const EdgeInsets.fromLTRB(4, 8, 4, 6),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.end,
        children: [
          if (leading != null) ...[leading!, const SizedBox(width: 12)],
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Semantics(header: true, child: Text(title, style: t.headlineMedium)),
                if (subtitle != null) ...[
                  const SizedBox(height: 8),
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

/// A bare icon button (top bars, rows). [filled]: a solid ink circle, for the one
/// action that matters.
class IconCircle extends StatelessWidget {
  const IconCircle({super.key, required this.icon, this.onTap, this.size = 44, this.tooltip, this.filled = false, this.color});

  final IconData icon;
  final VoidCallback? onTap;
  final double size;
  final String? tooltip;
  final bool filled;
  final Color? color;

  @override
  Widget build(BuildContext context) {
    final button = Material(
      color: filled ? Orbit.ink : Colors.transparent,
      shape: const CircleBorder(),
      child: InkWell(
        customBorder: const CircleBorder(),
        onTap: onTap == null
            ? null
            : () {
                HapticFeedback.selectionClick();
                onTap!();
              },
        child: SizedBox(width: size, height: size, child: Icon(icon, size: math.min(24, size * 0.52), color: filled ? Orbit.space : (color ?? Orbit.ink))),
      ),
    );
    return tooltip == null ? button : Tooltip(message: tooltip!, child: button);
  }
}

/// A small tag: "Free beta", "Linked". A dot of colour, then the word.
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
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
      decoration: BoxDecoration(
        color: solid ? c : Orbit.glass,
        borderRadius: BorderRadius.circular(8),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (icon != null)
            Icon(icon, size: 14, color: solid ? Orbit.space : c)
          else if (!solid)
            Container(width: 6, height: 6, decoration: BoxDecoration(color: c, shape: BoxShape.circle)),
          const SizedBox(width: 6),
          Text(text, style: TextStyle(fontSize: 13, fontWeight: FontWeight.w500, color: solid ? Orbit.space : Orbit.ink)),
        ],
      ),
    );
  }
}

/// A figure over its label: the figure in the serif.
class Stat extends StatelessWidget {
  const Stat(this.value, this.label, {super.key, this.dark = true});

  final String value;
  final String label;

  /// On the page (true) or on an inverse [PaperCard] (false).
  final bool dark;

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(value, style: TextStyle(fontFamily: Orbit.serif, fontSize: 28, letterSpacing: -0.6, color: dark ? Orbit.ink : Orbit.paperInk)),
        const SizedBox(height: 2),
        Text(label, maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: 13, color: dark ? Orbit.inkFaint : Orbit.paperSoft)),
      ],
    );
  }
}

/// A row in a group: bare icon, title, subtitle, trailing. Rows in one card are
/// separated by the card's padding, not lines.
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
    final row = Padding(
      padding: EdgeInsets.symmetric(vertical: dense ? 9 : 12, horizontal: 2),
      child: Row(
        crossAxisAlignment: subtitle != null && subtitle!.isNotEmpty ? CrossAxisAlignment.start : CrossAxisAlignment.center,
        children: [
          if (icon != null) ...[
            Padding(
              padding: EdgeInsets.only(top: subtitle != null && subtitle!.isNotEmpty ? 1 : 0),
              child: Icon(icon, size: 22, color: iconColor ?? Orbit.inkSoft),
            ),
            const SizedBox(width: 14),
          ],
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(title, style: t.titleMedium?.copyWith(fontSize: dense ? 15 : 16, fontWeight: FontWeight.w400)),
                if (subtitle != null && subtitle!.isNotEmpty) ...[
                  const SizedBox(height: 3),
                  Text(subtitle!, style: t.bodySmall?.copyWith(color: Orbit.inkSoft, fontSize: 13.5), maxLines: 3, overflow: TextOverflow.ellipsis),
                ],
              ],
            ),
          ),
          if (trailing != null) ...[const SizedBox(width: 10), trailing!] else if (onTap != null) ...[const SizedBox(width: 10), Icon(Ic.chevron, size: 18, color: Orbit.inkFaint)],
        ],
      ),
    );
    if (onTap == null) return row;
    return InkWell(onTap: onTap, borderRadius: BorderRadius.circular(Orbit.radiusSmall), child: row);
  }
}

/// The bar at the top of every page: a leading button, a centred title (or any
/// widget), trailing actions. No fill: it sits on the page.
class TopBar extends StatelessWidget {
  const TopBar({super.key, this.leading, this.title, this.center, this.trailing = const []});

  final Widget? leading;
  final String? title;
  final Widget? center;
  final List<Widget> trailing;

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      height: 56,
      child: Row(
        children: [
          SizedBox(width: 52, child: Align(alignment: Alignment.centerLeft, child: leading)),
          Expanded(
            child: Center(
              child: center ??
                  (title == null
                      ? null
                      : Semantics(
                          header: true,
                          child: Text(title!, maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: 17, fontWeight: FontWeight.w500, color: Orbit.ink, letterSpacing: -0.2)),
                        )),
            ),
          ),
          SizedBox(
            width: math.max(52, 44.0 * trailing.length + 8),
            child: Row(mainAxisAlignment: MainAxisAlignment.end, children: trailing),
          ),
        ],
      ),
    );
  }
}

/// A full page pushed over the app (settings, details): back arrow, centred
/// title, a scrolling column of content with the standard margins.
class SubPage extends StatelessWidget {
  const SubPage({super.key, required this.title, required this.children, this.trailing = const []});

  final String title;
  final List<Widget> children;
  final List<Widget> trailing;

  static Future<T?> push<T>(BuildContext context, Widget page) =>
      Navigator.of(context).push<T>(MaterialPageRoute(builder: (_) => page));

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: Orbit.space,
      body: SafeArea(
        child: Column(
          children: [
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 6),
              child: TopBar(
                leading: IconCircle(icon: Ic.back, tooltip: 'Back', onTap: () => Navigator.of(context).maybePop()),
                title: title,
                trailing: trailing,
              ),
            ),
            Expanded(
              child: ListView(padding: const EdgeInsets.fromLTRB(20, 4, 20, 40), children: children),
            ),
          ],
        ),
      ),
    );
  }
}

/// Two-to-four choices side by side (Appearance, voice speed): one is selected.
class Segmented<T> extends StatelessWidget {
  const Segmented({super.key, required this.value, required this.options, required this.onChanged});

  final T value;
  final List<(T, String, IconData?)> options;
  final ValueChanged<T> onChanged;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.all(3),
      decoration: BoxDecoration(color: Orbit.glass, borderRadius: BorderRadius.circular(12)),
      child: Row(
        children: [
          for (final (v, label, icon) in options)
            Expanded(
              child: Semantics(
                selected: v == value,
                button: true,
                child: GestureDetector(
                  onTap: () {
                    HapticFeedback.selectionClick();
                    onChanged(v);
                  },
                  child: AnimatedContainer(
                    duration: const Duration(milliseconds: 180),
                    height: 44,
                    decoration: BoxDecoration(
                      color: v == value ? Orbit.spaceHigh : Colors.transparent,
                      borderRadius: BorderRadius.circular(9),
                      border: v == value ? Border.all(color: Orbit.hairline) : null,
                    ),
                    child: Row(
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        if (icon != null) ...[Icon(icon, size: 16, color: v == value ? Orbit.ink : Orbit.inkSoft), const SizedBox(width: 6)],
                        Text(label, style: TextStyle(fontSize: 14, fontWeight: FontWeight.w500, color: v == value ? Orbit.ink : Orbit.inkSoft)),
                      ],
                    ),
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }
}

/// A short, plain empty state: a still crescent, a serif line, a sentence.
class EmptyNote extends StatelessWidget {
  const EmptyNote({super.key, required this.title, required this.body, this.action, this.onAction});

  final String title;
  final String body;
  final String? action;
  final VoidCallback? onAction;

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 40, horizontal: 12),
      child: Column(
        children: [
          Crescent(size: 40, color: Orbit.inkFaint),
          const SizedBox(height: 16),
          Text(title, style: t.headlineSmall, textAlign: TextAlign.center),
          const SizedBox(height: 8),
          Text(body, style: t.bodyMedium, textAlign: TextAlign.center),
          if (action != null) ...[
            const SizedBox(height: 20),
            OutlinedButton(onPressed: onAction, style: OutlinedButton.styleFrom(minimumSize: const Size(0, 44)), child: Text(action!)),
          ],
        ],
      ),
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

/// Google's four-colour "G", drawn (icon sets don't ship brand marks).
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
    arc(const Color(0xFFEA4335), -150, -42);
    arc(const Color(0xFFFBBC05), 150, 210);
    arc(const Color(0xFF34A853), 45, 150);
    arc(const Color(0xFF4285F4), 0, 45);
    canvas.drawRect(Rect.fromLTWH(c.dx, c.dy - w / 2, r + w / 2, w), Paint()..color = const Color(0xFF4285F4));
  }

  @override
  bool shouldRepaint(_GooglePainter oldDelegate) => false;
}

/// Pasiphae's mark as a tile: the brushed crescent on woad (brand colours, both themes).
class LogoMark extends StatelessWidget {
  const LogoMark({super.key, this.size = 32});

  final double size;

  @override
  Widget build(BuildContext context) => LogoTile(size: size);
}
