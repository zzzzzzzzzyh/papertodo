import 'dart:math' as math;
import 'package:flutter/material.dart';

// The row moves to the completed group immediately. Paint at its old checkbox
// center in the overlay so the animation outlives the row and never blocks input.
void showTodoBurst(BuildContext context) {
  if (MediaQuery.disableAnimationsOf(context)) return;
  final overlay = Overlay.of(context);
  final anchor = context.findRenderObject() as RenderBox;
  final center = anchor.localToGlobal(
    anchor.size.center(Offset.zero),
    ancestor: overlay.context.findRenderObject(),
  );
  late final OverlayEntry entry;
  entry = OverlayEntry(
    builder: (_) => Positioned(
      left: center.dx - 64,
      top: center.dy - 64,
      child: IgnorePointer(
        child: RepaintBoundary(
          child: TweenAnimationBuilder<double>(
            tween: Tween(begin: 0, end: 1),
            duration: const Duration(milliseconds: 510),
            onEnd: () {
              entry.remove();
              entry.dispose();
            },
            builder: (_, t, _) => CustomPaint(
              key: const ValueKey('todo-burst'),
              size: const Size.square(128),
              painter: _Burst(t),
            ),
          ),
        ),
      ),
    ),
  );
  overlay.insert(entry);
}

class _Burst extends CustomPainter {
  const _Burst(this.t);
  final double t;
  static const colors = [
    Color(0xff3585ff),
    Color(0xff19cba2),
    Color(0xffffb63b),
    Color(0xffff7993),
    Color(0xff9178ff),
  ];

  @override
  void paint(Canvas canvas, Size size) {
    final center = size.center(Offset.zero);
    final paint = Paint()
      ..strokeCap = StrokeCap.round
      ..style = PaintingStyle.stroke;
    final ring = Curves.easeOutCubic.transform((t * 2).clamp(0, 1));
    paint
      ..color = colors.first.withValues(alpha: .65 * (1 - ring))
      ..strokeWidth = 2.5 - ring * 2;
    canvas.drawCircle(center, 8 + 18 * ring, paint);
    for (var i = 0; i < 16; i++) {
      final p = ((t - (i % 3) * .035) / .92).clamp(0.0, 1.0);
      final spread = Curves.easeOutCubic.transform(p);
      final angle = math.pi * (i / 8 - .46) + .09 * math.sin(i * 7);
      final unit = Offset(math.cos(angle), math.sin(angle));
      final point =
          center +
          unit * (9 + (24 + i * 13 % 20) * spread) +
          Offset(0, 11 * p * p);
      paint
        ..color = colors[i % colors.length].withValues(
          alpha: (1 - p * p) * spread,
        )
        ..strokeWidth = (i.isEven ? 3.6 : 2.6) * (1 - .6 * p);
      canvas.drawLine(
        point,
        point + unit * (i.isEven ? .1 : 7 * (1 - p)),
        paint,
      );
    }
  }

  @override
  bool shouldRepaint(_Burst oldDelegate) => t != oldDelegate.t;
}
