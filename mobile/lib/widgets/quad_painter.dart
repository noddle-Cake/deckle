import 'package:flutter/material.dart';
import 'package:scan_engine/scan_engine.dart';

/// Draws a page outline over a picture that fills the canvas.
class QuadPainter extends CustomPainter {
  const QuadPainter(this.quad, {required this.color, this.handles = false, this.fill = true});

  final Quad? quad;
  final Color color;

  /// Draw a round grip on each corner (crop screen).
  final bool handles;
  final bool fill;

  @override
  void paint(Canvas canvas, Size size) {
    final quad = this.quad;
    if (quad == null) return;
    final points = [for (var i = 0; i < 4; i++) Offset(quad.x(i) * size.width, quad.y(i) * size.height)];
    final path = Path()..addPolygon(points, true);
    if (fill) canvas.drawPath(path, Paint()..color = color.withValues(alpha: 0.18));
    canvas.drawPath(
        path,
        Paint()
          ..color = color
          ..style = PaintingStyle.stroke
          ..strokeWidth = 3
          ..strokeJoin = StrokeJoin.round);
    if (handles) {
      for (final point in points) {
        canvas.drawCircle(point, 11, Paint()..color = Colors.white);
        canvas.drawCircle(point, 8, Paint()..color = color);
      }
    }
  }

  @override
  bool shouldRepaint(QuadPainter old) => old.quad != quad || old.color != color;
}
