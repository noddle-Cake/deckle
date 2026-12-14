import 'dart:math' as math;

/// Four corners of a page: top-left, top-right, bottom-right, bottom-left, each as fractions (0..1) of the
/// upright picture's width and height.
class Quad {
  Quad(List<double> values) : values = List.unmodifiable(values) {
    if (values.length != 8) throw ArgumentError('A quad has 8 numbers, got ${values.length}');
  }

  /// The whole picture.
  static final full = Quad(const [0, 0, 1, 0, 1, 1, 0, 1]);

  /// x0, y0, x1, y1, x2, y2, x3, y3.
  final List<double> values;

  double x(int corner) => values[corner * 2];
  double y(int corner) => values[corner * 2 + 1];

  Quad withCorner(int corner, double x, double y) {
    final next = [...values];
    next[corner * 2] = x.clamp(0.0, 1.0);
    next[corner * 2 + 1] = y.clamp(0.0, 1.0);
    return Quad(next);
  }

  /// Largest distance between matching corners.
  double distanceTo(Quad other) {
    var worst = 0.0;
    for (var i = 0; i < 4; i++) {
      final dx = x(i) - other.x(i), dy = y(i) - other.y(i);
      worst = math.max(worst, math.sqrt(dx * dx + dy * dy));
    }
    return worst;
  }

  /// False when the corners cross over or fold in, which cannot be flattened.
  bool get isConvex {
    var sign = 0;
    for (var i = 0; i < 4; i++) {
      final j = (i + 1) % 4, k = (i + 2) % 4;
      final cross = (x(j) - x(i)) * (y(k) - y(j)) - (y(j) - y(i)) * (x(k) - x(j));
      if (cross.abs() < 1e-6) return false;
      final s = cross > 0 ? 1 : -1;
      if (sign != 0 && s != sign) return false;
      sign = s;
    }
    return true;
  }

  @override
  bool operator ==(Object other) => other is Quad && _same(values, other.values);

  @override
  int get hashCode => Object.hashAll(values);

  @override
  String toString() => 'Quad(${values.map((v) => v.toStringAsFixed(3)).join(', ')})';

  static bool _same(List<double> a, List<double> b) {
    for (var i = 0; i < 8; i++) {
      if (a[i] != b[i]) return false;
    }
    return true;
  }
}
