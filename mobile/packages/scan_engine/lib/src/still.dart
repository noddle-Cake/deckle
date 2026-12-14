import 'dart:ffi';
import 'dart:typed_data';

import 'package:ffi/ffi.dart';

import 'bindings.dart' as c;
import 'quad.dart';

/// Picture filters. The order matches `SE_FILTER_*` in scan_engine.h.
enum PageFilter { none, document, gray, blackWhite }

/// Finds the page in an upright RGBA picture. [hint] is where the live tracker last saw it.
/// Returns null when no page stands out.
Quad? detectPage(Uint8List rgba, int width, int height, {Quad? hint}) {
  _check(rgba, width, height);
  final pixels = malloc<Uint8>(rgba.length);
  final floats = malloc<Float>(17);
  try {
    pixels.asTypedList(rgba.length).setAll(0, rgba);
    if (hint != null) floats.asTypedList(8).setAll(0, hint.values);
    final found = c.se_detect_rgba(pixels, width, height, width * 4, hint == null ? nullptr : floats, floats + 8,
        floats + 16);
    return found == 1 ? Quad([for (var i = 0; i < 8; i++) (floats + 8)[i]]) : null;
  } finally {
    malloc.free(pixels);
    malloc.free(floats);
  }
}

/// Size in pixels of a rendered page.
typedef PageSize = ({int width, int height});

/// Turns an upright RGBA picture into a finished page and writes it as a JPEG at [outPath]:
/// cuts out and flattens [quad] (null keeps the whole picture), applies [filter], turns it clockwise by
/// [quarterTurns] and saves. No side of the result is longer than [maxSide].
///
/// Takes tens to hundreds of milliseconds for a full camera picture: call it through `Isolate.run`.
PageSize renderPage(
  Uint8List rgba,
  int width,
  int height, {
  Quad? quad,
  PageFilter filter = PageFilter.none,
  int quarterTurns = 0,
  required String outPath,
  int maxSide = 4096,
  int quality = 88,
}) {
  _check(rgba, width, height);
  final region = quad ?? Quad.full;
  if (!region.isConvex) throw ArgumentError('The corners cross over: $region');
  final source = malloc<Uint8>(rgba.length);
  final floats = malloc<Float>(8);
  final size = malloc<Int32>(2);
  final path = outPath.toNativeUtf8();
  var page = nullptr.cast<Uint8>();
  var turned = nullptr.cast<Uint8>();
  try {
    source.asTypedList(rgba.length).setAll(0, rgba);
    floats.asTypedList(8).setAll(0, region.values);
    c.se_rectified_size(floats, width, height, maxSide, size, size + 1);
    var w = size[0], h = size[1];
    page = malloc<Uint8>(w * h * 4);
    if (c.se_warp_rgba(source, width, height, width * 4, floats, page, w, h) != 0) {
      throw ArgumentError('The corners cannot be flattened: $region');
    }
    if (c.se_enhance_rgba(page, w, h, filter.index) != 0) throw StateError('Out of memory');
    final turns = quarterTurns % 4;
    if (turns != 0) {
      turned = malloc<Uint8>(w * h * 4);
      c.se_rotate_rgba(page, w, h, turned, turns);
      if (turns.isOdd) (w, h) = (h, w);
    }
    if (c.se_write_jpeg(path, turns != 0 ? turned : page, w, h, quality) != 0) {
      throw StateError('Could not write $outPath');
    }
    return (width: w, height: h);
  } finally {
    malloc.free(source);
    malloc.free(floats);
    malloc.free(size);
    malloc.free(path);
    if (page != nullptr) malloc.free(page);
    if (turned != nullptr) malloc.free(turned);
  }
}

void _check(Uint8List rgba, int width, int height) {
  if (width < 1 || height < 1 || rgba.length < width * height * 4) {
    throw ArgumentError('RGBA picture of $width x $height needs ${width * height * 4} bytes, got ${rgba.length}');
  }
}
