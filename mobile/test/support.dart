import 'dart:io';
import 'dart:typed_data';

import 'package:scan_engine/scan_engine.dart';

/// Where the sheet lies in [photoOfSheet].
final sheet = Quad(const [0.2, 0.15, 0.8, 0.2, 0.85, 0.85, 0.15, 0.8]);

/// A JPEG "photo": a light sheet with dark lines on a dark table, or just the table.
Uint8List photoOfSheet(Directory scratch, {int width = 800, int height = 600, bool withSheet = true}) {
  final rgba = Uint8List(width * height * 4);
  double side(int i, double x, double y) {
    final j = (i + 1) % 4, dx = sheet.x(j) - sheet.x(i), dy = sheet.y(j) - sheet.y(i);
    return (y - sheet.y(i)) * dx - (x - sheet.x(i)) * dy;
  }

  for (var y = 0; y < height; y++) {
    for (var x = 0; x < width; x++) {
      final px = (x + 0.5) / width, py = (y + 0.5) / height;
      final inside = withSheet && [0, 1, 2, 3].every((i) => side(i, px, py) >= 0);
      final line = inside && (y ~/ 8) % 3 == 0 && px > 0.3 && px < 0.7 && py > 0.3 && py < 0.7;
      final v = line ? 40 : inside ? 220 : 60 + (x * 7 + y * 13) % 9;
      rgba.setAll((y * width + x) * 4, [v, v, v, 255]);
    }
  }
  final file = File('${scratch.path}/photo-$width-$height-${scratch.listSync().length}.jpg');
  renderPage(rgba, width, height, outPath: file.path, quality: 92);
  final bytes = file.readAsBytesSync();
  file.deleteSync();
  return bytes;
}
