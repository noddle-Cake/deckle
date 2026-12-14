import 'package:scan_engine/scan_engine.dart';

/// Decides when the camera takes a picture by itself.
///
/// A picture is taken when a page is clearly outlined and has been held still for a moment. After that, nothing
/// is taken until the view has changed (the next page is in front of the camera), so one sheet lying under the
/// phone is never scanned twice.
class CaptureGate {
  /// How long the page must be still.
  static const holdSeconds = 0.6;

  /// Share of the outline that must lie on an edge. Below this the outline is a guess.
  static const minConfidence = 0.6;

  /// Shortest time between two pictures: time to lift the sheet away.
  static const minGapSeconds = 1.2;

  double? _lastCapture;

  /// 0..1: how close the page is to being captured. Drives the ring around the shutter button.
  double progress(TrackResult result) {
    if (result.quad == null || result.confidence < minConfidence || !result.sceneChanged) return 0;
    return (result.stableSeconds / holdSeconds).clamp(0.0, 1.0);
  }

  bool shouldCapture(TrackResult result, double nowSeconds) {
    final last = _lastCapture;
    if (last != null && nowSeconds - last < minGapSeconds) return false;
    return progress(result) >= 1;
  }

  void captured(double nowSeconds) => _lastCapture = nowSeconds;
}

/// Words for each filter.
String filterLabel(PageFilter filter) => switch (filter) {
      PageFilter.none => 'Original',
      PageFilter.document => 'Document',
      PageFilter.gray => 'Grayscale',
      PageFilter.blackWhite => 'Black & white',
    };
