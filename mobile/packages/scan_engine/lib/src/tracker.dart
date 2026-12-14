import 'dart:async';
import 'dart:ffi';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:ffi/ffi.dart';

import 'bindings.dart' as c;
import 'quad.dart';

/// How a frame's quad was obtained. See `SE_MODE_*` in scan_engine.h.
enum TrackMode { none, detected, tracked, held }

/// What the tracker saw in one camera frame.
class TrackResult {
  const TrackResult({
    required this.quad,
    required this.confidence,
    required this.mode,
    required this.motion,
    required this.stableSeconds,
    required this.sceneChanged,
  });

  /// The page, or null when none is in view.
  final Quad? quad;

  /// 0..1: how much of the outline lies on an edge in the picture.
  final double confidence;
  final TrackMode mode;

  /// 0..1: how much of the picture changed since the last frame.
  final double motion;

  /// How long the page has been held still.
  final double stableSeconds;

  /// True once the view has changed since [PageTracker.markCaptured] (always true before the first capture).
  final bool sceneChanged;
}

/// Follows a page through camera frames. Blocks while it works (a few milliseconds): on a phone use
/// [LiveTracker], which runs one of these on its own isolate.
class PageTracker {
  PageTracker() : _tracker = c.se_tracker_create(), _out = calloc<Float>(c.outCount) {
    if (_tracker == nullptr) throw StateError('Out of memory');
  }

  final Pointer<c.SeTracker> _tracker;
  final Pointer<Float> _out;

  /// [pixels] is a brightness plane, or interleaved pixels starting at a byte that will do as brightness.
  /// [rotation] is how far the frame must be turned clockwise to be upright (0, 90, 180, 270).
  TrackResult process(
    Pointer<Uint8> pixels, {
    required int width,
    required int height,
    required int rowStride,
    int pixelStride = 1,
    int rotation = 0,
    required double timeSeconds,
  }) {
    final status = c.se_tracker_process(
      _tracker, pixels, width, height, rowStride, pixelStride, rotation, timeSeconds, _out);
    if (status != 0) throw ArgumentError('Frame of $width x $height (row $rowStride) cannot be read');
    final out = _out.asTypedList(c.outCount);
    return TrackResult(
      quad: out[c.outFound] > 0 ? Quad([for (var i = 0; i < 8; i++) out[c.outQuad + i]]) : null,
      confidence: out[c.outConfidence],
      mode: TrackMode.values[out[c.outMode].toInt()],
      motion: out[c.outMotion],
      stableSeconds: out[c.outStableSeconds],
      sceneChanged: out[c.outSceneChanged] > 0,
    );
  }

  /// Call after taking a picture, so [TrackResult.sceneChanged] reports when the next page is in view.
  void markCaptured() => c.se_tracker_mark_captured(_tracker);

  void reset() => c.se_tracker_reset(_tracker);

  void dispose() {
    c.se_tracker_destroy(_tracker);
    calloc.free(_out);
  }
}

/// A [PageTracker] on its own isolate, so the camera preview never waits for it.
///
/// One frame is worked on at a time. A frame offered while the last one is in progress is dropped: with a moving
/// camera the newest frame is the one worth looking at.
class LiveTracker {
  LiveTracker._(this._isolate, this._commands, this._replies);

  final Isolate _isolate;
  final SendPort _commands;
  final StreamIterator<dynamic> _replies;
  Pointer<Uint8> _buffer = nullptr;
  int _capacity = 0;
  bool _busy = false;
  bool _disposed = false;

  static Future<LiveTracker> start() async {
    final port = ReceivePort();
    final isolate = await Isolate.spawn(_worker, port.sendPort, debugName: 'scan-engine');
    final replies = StreamIterator<dynamic>(port);
    await replies.moveNext();
    return LiveTracker._(isolate, replies.current as SendPort, replies);
  }

  bool get isBusy => _busy;

  /// Looks at one frame. Returns null if the tracker was still busy with the last one (the frame is dropped).
  ///
  /// [bytes] holds the plane; brightness is read at [offset] + x * [pixelStride] + y * [rowStride].
  Future<TrackResult?> process(
    Uint8List bytes, {
    required int width,
    required int height,
    required int rowStride,
    int pixelStride = 1,
    int offset = 0,
    int rotation = 0,
    required double timeSeconds,
  }) async {
    if (_busy || _disposed) return null;
    final needed = offset + (height - 1) * rowStride + (width - 1) * pixelStride + 1;
    if (bytes.length < needed) throw ArgumentError('Frame has ${bytes.length} bytes, needs $needed');
    _busy = true;
    try {
      // The frame is copied once into memory both isolates can reach; only its address crosses over.
      if (bytes.length > _capacity) {
        if (_buffer != nullptr) malloc.free(_buffer);
        _buffer = malloc<Uint8>(bytes.length);
        _capacity = bytes.length;
      }
      _buffer.asTypedList(bytes.length).setRange(0, bytes.length, bytes);
      _commands.send([_buffer.address + offset, width, height, rowStride, pixelStride, rotation, timeSeconds]);
      await _replies.moveNext();
      final reply = _replies.current;
      if (reply is String) throw ArgumentError(reply);
      final out = reply as Float32List;
      return TrackResult(
        quad: out[c.outFound] > 0 ? Quad([for (var i = 0; i < 8; i++) out[c.outQuad + i]]) : null,
        confidence: out[c.outConfidence],
        mode: TrackMode.values[out[c.outMode].toInt()],
        motion: out[c.outMotion],
        stableSeconds: out[c.outStableSeconds],
        sceneChanged: out[c.outSceneChanged] > 0,
      );
    } finally {
      _busy = false;
      if (_disposed) _release();
    }
  }

  void markCaptured() {
    if (!_disposed) _commands.send('captured');
  }

  void reset() {
    if (!_disposed) _commands.send('reset');
  }

  void dispose() {
    if (_disposed) return;
    _disposed = true;
    if (!_busy) _release();
  }

  void _release() {
    _commands.send('stop');
    _replies.cancel();
    if (_buffer != nullptr) malloc.free(_buffer);
    _buffer = nullptr;
    // The worker frees the native tracker and exits on 'stop'; this is only a backstop.
    Timer(const Duration(seconds: 2), () => _isolate.kill());
  }

  static void _worker(SendPort replies) {
    final tracker = c.se_tracker_create();
    final out = calloc<Float>(c.outCount);
    final commands = ReceivePort();
    commands.listen((message) {
      switch (message) {
        case 'captured':
          c.se_tracker_mark_captured(tracker);
        case 'reset':
          c.se_tracker_reset(tracker);
        case 'stop':
          c.se_tracker_destroy(tracker);
          calloc.free(out);
          commands.close();
        case [int address, int width, int height, int rowStride, int pixelStride, int rotation, double time]:
          final status = c.se_tracker_process(tracker, Pointer<Uint8>.fromAddress(address), width, height,
              rowStride, pixelStride, rotation, time, out);
          replies.send(status == 0
              ? Float32List.fromList(out.asTypedList(c.outCount))
              : 'Frame of $width x $height (row $rowStride) cannot be read');
      }
    });
    replies.send(commands.sendPort);
  }
}
