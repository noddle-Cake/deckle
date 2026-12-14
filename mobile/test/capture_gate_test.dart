import 'package:deckle_mobile/services/capture_gate.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:scan_engine/scan_engine.dart';

TrackResult seen({bool page = true, double confidence = 0.9, double still = 1, bool newView = true}) => TrackResult(
    quad: page ? Quad.full : null,
    confidence: confidence,
    mode: TrackMode.tracked,
    motion: 0,
    stableSeconds: still,
    sceneChanged: newView);

void main() {
  test('takes the picture once a clear page has been still long enough', () {
    final gate = CaptureGate();
    expect(gate.shouldCapture(seen(still: 0.3), 10), isFalse);
    expect(gate.progress(seen(still: 0.3)), closeTo(0.5, 1e-9));
    expect(gate.shouldCapture(seen(still: 0.6), 10), isTrue);
  });

  test('not without a page, with a vague outline, or before the view has changed since the last picture', () {
    final gate = CaptureGate();
    expect(gate.shouldCapture(seen(page: false), 10), isFalse);
    expect(gate.shouldCapture(seen(confidence: 0.5), 10), isFalse);
    expect(gate.shouldCapture(seen(newView: false), 10), isFalse);
    expect(gate.progress(seen(newView: false)), 0);
  });

  test('leaves time to change the page after a picture', () {
    final gate = CaptureGate()..captured(10);
    expect(gate.shouldCapture(seen(), 10.5), isFalse);
    expect(gate.shouldCapture(seen(), 11.3), isTrue);
  });
}
