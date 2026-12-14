import 'dart:isolate';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:scan_engine/scan_engine.dart';

/// Longest side, in pixels, a picture is worked on at. A sheet of A4 filling the frame is about 270 dpi at this
/// size. Larger costs memory (four bytes per pixel, several copies) for detail a phone lens does not deliver.
const maxWorkingSide = 3200;

typedef Rendered = ({Quad? quad, int width, int height});

/// Turns pictures into finished pages. An interface so tests of the app can do without real pictures.
abstract class PageRenderer {
  /// Finds the page in an encoded picture (starting from [hint], the live outline), flattens it, applies
  /// [filter] and writes a JPEG to [outPath]. The returned quad is null if no page was found; the whole picture
  /// is used then.
  Future<Rendered> capture(Uint8List encoded, {Quad? hint, required PageFilter filter, required String outPath});

  /// Renders an encoded picture with known settings to [outPath].
  Future<Rendered> render(Uint8List encoded,
      {Quad? quad, required PageFilter filter, required int quarterTurns, required String outPath});

  /// Size of an encoded picture, upright.
  Future<({int width, int height})> sizeOf(Uint8List encoded);
}

class EnginePageRenderer implements PageRenderer {
  const EnginePageRenderer();

  @override
  Future<Rendered> capture(Uint8List encoded,
      {Quad? hint, required PageFilter filter, required String outPath}) async {
    final picture = await _decode(encoded);
    return Isolate.run(() => _captureJob(picture.rgba, picture.width, picture.height, hint, filter, outPath));
  }

  @override
  Future<Rendered> render(Uint8List encoded,
      {Quad? quad, required PageFilter filter, required int quarterTurns, required String outPath}) async {
    final picture = await _decode(encoded);
    return Isolate.run(
        () => _renderJob(picture.rgba, picture.width, picture.height, quad, filter, quarterTurns, outPath));
  }

  @override
  Future<({int width, int height})> sizeOf(Uint8List encoded) async {
    final buffer = await ui.ImmutableBuffer.fromUint8List(encoded);
    final descriptor = await ui.ImageDescriptor.encoded(buffer);
    final size = (width: descriptor.width, height: descriptor.height);
    descriptor.dispose();
    buffer.dispose();
    return size;
  }

  /// Decodes with the platform's decoder (fast, and it turns the picture the way the camera was held).
  static Future<({Uint8List rgba, int width, int height})> _decode(Uint8List encoded) async {
    final buffer = await ui.ImmutableBuffer.fromUint8List(encoded);
    final codec = await ui.instantiateImageCodecWithSize(buffer, getTargetSize: (w, h) {
      final longest = w > h ? w : h;
      if (longest <= maxWorkingSide) return ui.TargetImageSize(width: w, height: h);
      return ui.TargetImageSize(
          width: (w * maxWorkingSide / longest).round(), height: (h * maxWorkingSide / longest).round());
    });
    final image = (await codec.getNextFrame()).image;
    try {
      final data = await image.toByteData(format: ui.ImageByteFormat.rawRgba);
      if (data == null) throw StateError('The picture could not be read');
      return (rgba: data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes), width: image.width, height: image.height);
    } finally {
      image.dispose();
      codec.dispose();
    }
  }
}

Rendered _captureJob(Uint8List rgba, int width, int height, Quad? hint, PageFilter filter, String outPath) {
  final quad = detectPage(rgba, width, height, hint: hint);
  final size = renderPage(rgba, width, height, quad: quad, filter: filter, outPath: outPath, maxSide: maxWorkingSide);
  return (quad: quad, width: size.width, height: size.height);
}

Rendered _renderJob(
    Uint8List rgba, int width, int height, Quad? quad, PageFilter filter, int quarterTurns, String outPath) {
  final size = renderPage(rgba, width, height,
      quad: quad, filter: filter, quarterTurns: quarterTurns, outPath: outPath, maxSide: maxWorkingSide);
  return (quad: quad, width: size.width, height: size.height);
}
