import 'dart:math' as math;
import 'dart:typed_data';

import 'package:scan_engine/scan_engine.dart';

/// A drawn photo of a sheet of paper on a table, for tests: textured table, uneven light, lines of "print".
class Scene {
  Scene(this.width, this.height, this.page, {this.seed = 1, this.paper = 215, this.table = 70, this.shadow = 0.35});

  final int width, height;

  /// Where the sheet lies, or null for an empty table.
  final Quad? page;
  final int seed, paper, table;

  /// How much darker the right-hand side of the picture is (0 = even light).
  final double shadow;

  Uint8List? _gray;

  /// Brightness, one byte per pixel.
  Uint8List get gray => _gray ??= _draw();

  Uint8List get rgba {
    final g = gray, out = Uint8List(width * height * 4);
    for (var i = 0; i < g.length; i++) {
      // Slightly warm, as indoor light is.
      out[i * 4] = g[i];
      out[i * 4 + 1] = (g[i] * 0.96).round();
      out[i * 4 + 2] = (g[i] * 0.88).round();
      out[i * 4 + 3] = 255;
    }
    return out;
  }

  /// The same picture as a phone sensor delivers it when the frame has to be turned clockwise by [rotation].
  ({Uint8List bytes, int width, int height}) sensorFrame(int rotation) {
    final g = gray;
    if (rotation == 0) return (bytes: g, width: width, height: height);
    final turned = rotation != 180, w = turned ? height : width, h = turned ? width : height;
    final out = Uint8List(w * h);
    for (var y = 0; y < height; y++) {
      for (var x = 0; x < width; x++) {
        // Inverse of the engine's turn: upright (x, y) back to sensor (sx, sy).
        final (sx, sy) = switch (rotation) {
          90 => (y, width - 1 - x),
          180 => (width - 1 - x, height - 1 - y),
          _ => (height - 1 - y, x),
        };
        out[sy * w + sx] = g[y * width + x];
      }
    }
    return (bytes: out, width: w, height: h);
  }

  Uint8List _draw() {
    final random = math.Random(seed);
    final raw = Float32List(width * height);
    final q = page;
    for (var y = 0; y < height; y++) {
      for (var x = 0; x < width; x++) {
        final light = 1 - shadow * x / width;
        var v = table + 10 * math.sin(x * 0.09) * math.sin(y * 0.07) + random.nextInt(9) - 4.0;
        if (q != null) {
          final px = (x + 0.5) / width, py = (y + 0.5) / height;
          final top = _side(q, 0, px, py), right = _side(q, 1, px, py), bottom = _side(q, 2, px, py),
              left = _side(q, 3, px, py);
          if (top >= 0 && right >= 0 && bottom >= 0 && left >= 0) {
            final u = left / (left + right), w = top / (top + bottom);
            final line = (w * 34).floor();
            final print = u > 0.12 && u < 0.88 && w > 0.1 && w < 0.9 && (w * 34 - line) < 0.4 &&
                math.sin(u * 60 + line * 2.3) > -0.6;
            v = print ? 45 : paper + random.nextInt(5) - 2.0;
          }
        }
        raw[y * width + x] = v * light;
      }
    }
    // A camera never delivers a perfectly sharp edge.
    final out = Uint8List(width * height);
    for (var y = 0; y < height; y++) {
      for (var x = 0; x < width; x++) {
        var sum = 0.0;
        for (var dy = -1; dy <= 1; dy++) {
          for (var dx = -1; dx <= 1; dx++) {
            sum += raw[(y + dy).clamp(0, height - 1) * width + (x + dx).clamp(0, width - 1)];
          }
        }
        out[y * width + x] = (sum / 9).round().clamp(0, 255);
      }
    }
    return out;
  }

  /// Signed distance of a point from side [i] of the quad, positive inside.
  static double _side(Quad q, int i, double px, double py) {
    final j = (i + 1) % 4, dx = q.x(j) - q.x(i), dy = q.y(j) - q.y(i);
    return ((px - q.x(i)) * dy - (py - q.y(i)) * dx) / -math.sqrt(dx * dx + dy * dy);
  }
}

/// A sheet seen at a slight angle, moved by ([dx], [dy]) as fractions of the picture.
Quad tiltedPage([double dx = 0, double dy = 0]) =>
    Quad([0.22 + dx, 0.14 + dy, 0.80 + dx, 0.19 + dy, 0.84 + dx, 0.83 + dy, 0.15 + dx, 0.87 + dy]);
