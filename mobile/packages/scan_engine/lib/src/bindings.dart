// Hand-written to match src/scan_engine.h. The file name is the asset name in hook/build.dart.
// ignore_for_file: non_constant_identifier_names
import 'dart:ffi';

import 'package:ffi/ffi.dart';

final class SeTracker extends Opaque {}

@Native<Pointer<SeTracker> Function()>()
external Pointer<SeTracker> se_tracker_create();

@Native<Void Function(Pointer<SeTracker>)>()
external void se_tracker_destroy(Pointer<SeTracker> tracker);

@Native<Void Function(Pointer<SeTracker>)>()
external void se_tracker_reset(Pointer<SeTracker> tracker);

@Native<Void Function(Pointer<SeTracker>)>()
external void se_tracker_mark_captured(Pointer<SeTracker> tracker);

@Native<Int32 Function(Pointer<SeTracker>, Pointer<Uint8>, Int32, Int32, Int32, Int32, Int32, Double, Pointer<Float>)>()
external int se_tracker_process(
  Pointer<SeTracker> tracker,
  Pointer<Uint8> pixels,
  int width,
  int height,
  int rowStride,
  int pixelStride,
  int rotation,
  double timeSeconds,
  Pointer<Float> out,
);

@Native<Int32 Function(Pointer<Uint8>, Int32, Int32, Int32, Pointer<Float>, Pointer<Float>, Pointer<Float>)>()
external int se_detect_rgba(
  Pointer<Uint8> rgba,
  int width,
  int height,
  int rowStride,
  Pointer<Float> hint,
  Pointer<Float> quad,
  Pointer<Float> confidence,
);

@Native<Void Function(Pointer<Float>, Int32, Int32, Int32, Pointer<Int32>, Pointer<Int32>)>()
external void se_rectified_size(
  Pointer<Float> quad,
  int width,
  int height,
  int maxSide,
  Pointer<Int32> outWidth,
  Pointer<Int32> outHeight,
);

@Native<Int32 Function(Pointer<Uint8>, Int32, Int32, Int32, Pointer<Float>, Pointer<Uint8>, Int32, Int32)>()
external int se_warp_rgba(
  Pointer<Uint8> src,
  int width,
  int height,
  int rowStride,
  Pointer<Float> quad,
  Pointer<Uint8> dst,
  int outWidth,
  int outHeight,
);

@Native<Int32 Function(Pointer<Uint8>, Int32, Int32, Int32)>()
external int se_enhance_rgba(Pointer<Uint8> rgba, int width, int height, int filter);

@Native<Void Function(Pointer<Uint8>, Int32, Int32, Pointer<Uint8>, Int32)>()
external void se_rotate_rgba(Pointer<Uint8> src, int width, int height, Pointer<Uint8> dst, int quarterTurns);

@Native<Int32 Function(Pointer<Utf8>, Pointer<Uint8>, Int32, Int32, Int32)>()
external int se_write_jpeg(Pointer<Utf8> path, Pointer<Uint8> rgba, int width, int height, int quality);

const outQuad = 0;
const outFound = 8;
const outConfidence = 9;
const outMode = 10;
const outMotion = 11;
const outStableSeconds = 12;
const outSceneChanged = 13;
const outCount = 14;
