import 'dart:ffi';
import 'dart:io';
import 'dart:typed_data';

import 'package:ffi/ffi.dart';
import 'package:scan_engine/scan_engine.dart';
import 'package:scan_engine/src/bindings.dart' as c;
import 'package:test/test.dart';

import 'scene.dart';

void main() {
  late PageTracker tracker;
  var clock = 0.0;

  TrackResult feed(Scene scene, {int rotation = 0}) {
    final frame = scene.sensorFrame(rotation);
    final pixels = malloc<Uint8>(frame.bytes.length);
    try {
      pixels.asTypedList(frame.bytes.length).setAll(0, frame.bytes);
      clock += 1 / 30;
      return tracker.process(pixels,
          width: frame.width, height: frame.height, rowStride: frame.width, rotation: rotation, timeSeconds: clock);
    } finally {
      malloc.free(pixels);
    }
  }

  setUp(() {
    tracker = PageTracker();
    clock = 0;
  });
  tearDown(() => tracker.dispose());

  group('live tracker', () {
    test('finds the sheet in the first frame', () {
      final result = feed(Scene(640, 480, tiltedPage()));
      expect(result.mode, TrackMode.detected);
      expect(result.quad!.distanceTo(tiltedPage()), lessThan(0.012));
      expect(result.confidence, greaterThan(0.7));
    });

    test('finds it in portrait and in faint contrast', () {
      final portrait = Quad([0.12, 0.10, 0.90, 0.13, 0.86, 0.90, 0.09, 0.85]);
      expect(feed(Scene(480, 640, portrait)).quad!.distanceTo(portrait), lessThan(0.012));
      tracker.reset();
      // Cream paper on a light table: a brightness step of about 30 levels.
      final faint = feed(Scene(640, 480, tiltedPage(), paper: 205, table: 170, shadow: 0.1));
      expect(faint.quad!.distanceTo(tiltedPage()), lessThan(0.015));
    });

    for (final rotation in [90, 180, 270]) {
      test('reports upright corners for a sensor turned by $rotation', () {
        final result = feed(Scene(480, 640, tiltedPage()), rotation: rotation);
        expect(result.quad!.distanceTo(tiltedPage()), lessThan(0.012));
      });
    }

    test('sees no sheet on an empty table', () {
      expect(feed(Scene(640, 480, null)).quad, isNull);
      expect(feed(Scene(640, 480, null, seed: 2)).mode, TrackMode.none);
    });

    test('follows the sheet as the camera moves, without searching the whole frame again', () {
      feed(Scene(640, 480, tiltedPage()));
      TrackResult? last;
      for (var i = 1; i <= 12; i++) {
        last = feed(Scene(640, 480, tiltedPage(i * 0.008, i * 0.004), seed: i));
        expect(last.mode, TrackMode.tracked, reason: 'frame $i');
      }
      // The smoothing may trail a moving sheet a little, but not by much.
      expect(last!.quad!.distanceTo(tiltedPage(12 * 0.008, 12 * 0.004)), lessThan(0.03));
      expect(last.stableSeconds, lessThan(0.2));
    });

    test('does no work on frames that did not change, and measures again after 20 of them', () {
      final scene = Scene(640, 480, tiltedPage());
      feed(scene);
      final modes = [for (var i = 0; i < 22; i++) feed(scene).mode];
      expect(modes.take(20), everyElement(TrackMode.held));
      expect(modes[20], TrackMode.tracked);
      expect(modes[21], TrackMode.held);
    });

    test('counts how long the sheet has been still, and starts over when it moves', () {
      for (var i = 0; i < 30; i++) {
        feed(Scene(640, 480, tiltedPage(), seed: i));
      }
      final still = feed(Scene(640, 480, tiltedPage(), seed: 40));
      expect(still.stableSeconds, closeTo(1.0, 0.1));
      expect(still.quad!.distanceTo(tiltedPage()), lessThan(0.01));
      final moved = feed(Scene(640, 480, tiltedPage(0.05, 0.03)));
      expect(moved.stableSeconds, lessThan(0.05));
    });

    test('keeps the sheet through a few unreadable frames, then lets go', () {
      feed(Scene(640, 480, tiltedPage()));
      final blank = Scene(640, 480, null);
      for (var i = 0; i < 4; i++) {
        expect(feed(blank).quad, isNotNull, reason: 'frame $i');
      }
      expect(feed(blank).quad, isNull);
      expect(feed(Scene(640, 480, tiltedPage())).mode, TrackMode.detected);
    });

    test('reports a new view only after the picture changed since the capture', () {
      final first = Scene(640, 480, tiltedPage());
      expect(feed(first).sceneChanged, isTrue);
      tracker.markCaptured();
      expect(feed(first).sceneChanged, isFalse);
      expect(feed(Scene(640, 480, tiltedPage(), seed: 5)).sceneChanged, isFalse);
      expect(feed(Scene(640, 480, null)).sceneChanged, isTrue);
      // It stays reported once seen, even if the same sheet comes back.
      expect(feed(first).sceneChanged, isTrue);
    });

    test('takes a few milliseconds per camera frame', () {
      final scenes = [for (var i = 0; i < 10; i++) Scene(1280, 720, tiltedPage(i * 0.004, 0), seed: i)];
      for (final s in scenes) {
        s.gray;
      }
      final pixels = malloc<Uint8>(1280 * 720);
      final watch = Stopwatch()..start();
      for (var i = 0; i < 100; i++) {
        pixels.asTypedList(1280 * 720).setAll(0, scenes[i % 10].gray);
        tracker.process(pixels, width: 1280, height: 720, rowStride: 1280, timeSeconds: i / 30);
      }
      final perFrame = watch.elapsedMicroseconds / 100 / 1000;
      malloc.free(pixels);
      printOnFailure('per frame: $perFrame ms');
      expect(perFrame, lessThan(15));
    });
  });

  test('LiveTracker runs frames on its own isolate and drops the ones it has no time for', () async {
    final live = await LiveTracker.start();
    final scene = Scene(640, 480, tiltedPage());
    final first = live.process(scene.gray, width: 640, height: 480, rowStride: 640, timeSeconds: 0);
    expect(live.isBusy, isTrue);
    expect(await live.process(scene.gray, width: 640, height: 480, rowStride: 640, timeSeconds: 0.01), isNull);
    expect((await first)!.quad!.distanceTo(tiltedPage()), lessThan(0.012));
    live.markCaptured();
    final second = await live.process(scene.gray, width: 640, height: 480, rowStride: 640, timeSeconds: 0.03);
    expect(second!.mode, TrackMode.held);
    expect(second.sceneChanged, isFalse);
    expect(() => live.process(Uint8List(10), width: 640, height: 480, rowStride: 640, timeSeconds: 1),
        throwsArgumentError);
    live.dispose();
    expect(await live.process(scene.gray, width: 640, height: 480, rowStride: 640, timeSeconds: 1), isNull);
  });

  group('still pictures', () {
    test('detectPage places the corners to within a few thousandths', () {
      final scene = Scene(1600, 1200, tiltedPage());
      expect(detectPage(scene.rgba, 1600, 1200)!.distanceTo(tiltedPage()), lessThan(0.004));
      expect(detectPage(Scene(800, 600, null).rgba, 800, 600), isNull);
    });

    test('detectPage starts from the live outline when given one', () {
      final scene = Scene(1600, 1200, tiltedPage());
      final found = detectPage(scene.rgba, 1600, 1200, hint: tiltedPage(0.012, -0.01));
      expect(found!.distanceTo(tiltedPage()), lessThan(0.004));
    });

    test('flattening puts each corner of the sheet in its corner of the page', () {
      // Four colored quarters inside a skewed quad on black.
      const w = 400, h = 300;
      final quad = Quad([0.2, 0.1, 0.9, 0.2, 0.8, 0.9, 0.1, 0.8]);
      final src = malloc<Uint8>(w * h * 4), q = malloc<Float>(8), size = malloc<Int32>(2);
      q.asTypedList(8).setAll(0, quad.values);
      c.se_rectified_size(q, w, h, 0, size, size + 1);
      final ow = size[0], oh = size[1];
      expect(ow, closeTo(283, 2));
      expect(oh, closeTo(213, 2));
      // Paint by warping backwards: fill the source through the same map the engine uses, sampled densely.
      final colors = [[255, 0, 0], [0, 255, 0], [0, 0, 255], [255, 255, 0]];
      final pixels = src.asTypedList(w * h * 4)..fillRange(0, w * h * 4, 0);
      for (var v = 0.0; v < 1; v += 0.001) {
        for (var u = 0.0; u < 1; u += 0.001) {
          final tx = quad.x(0) + (quad.x(1) - quad.x(0)) * u, ty = quad.y(0) + (quad.y(1) - quad.y(0)) * u;
          final bx = quad.x(3) + (quad.x(2) - quad.x(3)) * u, by = quad.y(3) + (quad.y(2) - quad.y(3)) * u;
          final x = ((tx + (bx - tx) * v) * w).floor(), y = ((ty + (by - ty) * v) * h).floor();
          final color = colors[(v < 0.5 ? 0 : 2) + (u < 0.5 ? 0 : 1)];
          pixels.setAll((y * w + x) * 4, [...color, 255]);
        }
      }
      final dst = malloc<Uint8>(ow * oh * 4);
      expect(c.se_warp_rgba(src, w, h, w * 4, q, dst, ow, oh), 0);
      List<int> at(double u, double v) {
        final i = ((v * oh).floor() * ow + (u * ow).floor()) * 4;
        return [dst[i], dst[i + 1], dst[i + 2]];
      }

      expect(at(0.2, 0.2), colors[0]);
      expect(at(0.8, 0.2), colors[1]);
      expect(at(0.2, 0.8), colors[2]);
      expect(at(0.8, 0.8), colors[3]);
      // Nothing of the black surround is left at the rim.
      expect(at(0.02, 0.02), colors[0]);
      expect(at(0.98, 0.98), colors[3]);
      for (final p in [src, q, size, dst]) {
        malloc.free(p);
      }
    });

    test('the document filter turns shaded warm paper white and keeps print dark', () {
      const w = 600, h = 800;
      final scene = Scene(w, h, Quad.full, shadow: 0.5);
      final pixels = malloc<Uint8>(w * h * 4);
      pixels.asTypedList(w * h * 4).setAll(0, scene.rgba);
      expect(c.se_enhance_rgba(pixels, w, h, PageFilter.document.index), 0);
      var paper = 0, white = 0, print = 0, dark = 0;
      for (var y = 0; y < h; y += 3) {
        for (var x = 0; x < w; x += 3) {
          final i = (y * w + x) * 4, before = scene.gray[y * w + x] / (1 - 0.5 * x / w);
          if (before > 200) {
            paper++;
            if (pixels[i] > 235 && pixels[i + 2] > 235) white++;
          } else if (before < 60) {
            print++;
            if (pixels[i] < 110) dark++;
          }
        }
      }
      expect(white / paper, greaterThan(0.97));
      expect(dark / print, greaterThan(0.9));

      pixels.asTypedList(w * h * 4).setAll(0, scene.rgba);
      expect(c.se_enhance_rgba(pixels, w, h, PageFilter.blackWhite.index), 0);
      final values = <int>{for (var i = 0; i < w * h * 4; i += 4) pixels[i]};
      expect(values, {0, 255});
      // Print is a minority of the page, in shade as much as in light.
      var black = 0;
      for (var y = 0; y < h; y++) {
        if (pixels[(y * w + w * 7 ~/ 10) * 4] == 0) black++;
      }
      expect(black / h, inInclusiveRange(0.1, 0.5));
      malloc.free(pixels);
    });

    test('renderPage writes a JPEG of the flattened, turned page', () {
      final dir = Directory.systemTemp.createTempSync('scan_engine_test');
      addTearDown(() => dir.deleteSync(recursive: true));
      final scene = Scene(800, 600, tiltedPage());
      final upright = renderPage(scene.rgba, 800, 600,
          quad: tiltedPage(), filter: PageFilter.document, outPath: '${dir.path}/a.jpg');
      expect(upright.width, closeTo(552, 4));
      expect(upright.height, closeTo(442, 4));
      final turned = renderPage(scene.rgba, 800, 600,
          quad: tiltedPage(), quarterTurns: 1, maxSide: 200, outPath: '${dir.path}/b.jpg');
      expect(turned, (width: 160, height: 200));
      for (final name in ['a.jpg', 'b.jpg']) {
        final bytes = File('${dir.path}/$name').readAsBytesSync();
        expect(bytes.sublist(0, 3), [0xFF, 0xD8, 0xFF]);
        expect(bytes.sublist(bytes.length - 2), [0xFF, 0xD9]);
      }
      expect(_jpegSize(File('${dir.path}/b.jpg').readAsBytesSync()), (160, 200));
      expect(() => renderPage(scene.rgba, 800, 600, quad: Quad([0, 0, 1, 1, 1, 0, 0, 1]), outPath: '${dir.path}/c.jpg'),
          throwsArgumentError);
      expect(() => renderPage(scene.rgba, 800, 600, outPath: '${dir.path}/missing/c.jpg'), throwsStateError);
    });
  });
}

/// Width and height from a JPEG's frame header.
(int, int) _jpegSize(Uint8List bytes) {
  var i = 2;
  while (i < bytes.length) {
    final marker = bytes[i + 1], length = (bytes[i + 2] << 8) | bytes[i + 3];
    if (marker >= 0xC0 && marker <= 0xC2) return ((bytes[i + 7] << 8) | bytes[i + 8], (bytes[i + 5] << 8) | bytes[i + 6]);
    i += 2 + length;
  }
  throw const FormatException('No frame header');
}
