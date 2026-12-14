import 'dart:async';
import 'dart:io';

import 'package:camera/camera.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:scan_engine/scan_engine.dart';

import '../model/document_store.dart';
import '../model/settings.dart';
import '../services/capture_gate.dart';
import '../widgets/quad_painter.dart';

/// Scan pages with the camera: the page is outlined live, and photographed by itself once it is held still.
class CameraScreen extends StatefulWidget {
  const CameraScreen({super.key, required this.store, required this.settings});

  final DocumentStore store;
  final Settings settings;

  @override
  State<CameraScreen> createState() => _CameraScreenState();
}

class _CameraScreenState extends State<CameraScreen> with WidgetsBindingObserver {
  CameraController? _camera;
  LiveTracker? _tracker;
  final _gate = CaptureGate();
  final _clock = Stopwatch()..start();
  TrackResult? _result;
  String? _problem;
  bool _starting = false, _taking = false, _torch = false, _flash = false;
  int _processing = 0;

  double get _now => _clock.elapsedMicroseconds / 1e6;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _start();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _camera?.dispose();
    _tracker?.dispose();
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    // The camera belongs to whichever app is in front.
    if (state == AppLifecycleState.inactive || state == AppLifecycleState.paused) {
      final camera = _camera;
      _camera = null;
      camera?.dispose();
      if (mounted) setState(() => _result = null);
    } else if (state == AppLifecycleState.resumed && _camera == null) {
      _start();
    }
  }

  Future<void> _start() async {
    if (_starting) return;
    _starting = true;
    try {
      _tracker ??= await LiveTracker.start();
      final cameras = await availableCameras();
      if (cameras.isEmpty) throw CameraException('none', 'This device has no camera.');
      final back = cameras.firstWhere((c) => c.lensDirection == CameraLensDirection.back, orElse: () => cameras.first);
      CameraController? camera;
      // The largest pictures the camera makes; a size every phone has if that fails.
      for (final preset in const [ResolutionPreset.max, ResolutionPreset.veryHigh]) {
        camera = CameraController(back, preset, enableAudio: false, imageFormatGroup: ImageFormatGroup.yuv420);
        try {
          await camera.initialize();
          break;
        } on CameraException {
          await camera.dispose();
          camera = null;
          if (preset == ResolutionPreset.veryHigh) rethrow;
        }
      }
      if (!mounted) {
        await camera?.dispose();
        return;
      }
      await camera!.setFlashMode(FlashMode.off);
      await camera.startImageStream(_onFrame);
      _tracker!.reset();
      setState(() {
        _camera = camera;
        _problem = null;
        _torch = false;
      });
    } on CameraException catch (e) {
      if (!mounted) return;
      setState(() => _problem = e.code.contains('AccessDenied') || e.code.contains('Permission')
          ? 'Deckle needs the camera to scan. Allow it in the system settings for this app.'
          : e.description ?? 'The camera could not be started.');
    } finally {
      _starting = false;
    }
  }

  void _onFrame(CameraImage image) {
    final tracker = _tracker, camera = _camera;
    if (tracker == null || camera == null || tracker.isBusy || _taking || image.planes.isEmpty) return;
    final plane = image.planes.first;
    // Brightness: the first plane of a YUV frame, or the green byte of a BGRA one.
    final bgra = image.format.group == ImageFormatGroup.bgra8888;
    // Sensors are mounted sideways. This screen is always upright, so a wide frame needs turning.
    final rotation = image.width > image.height ? camera.description.sensorOrientation : 0;
    tracker
        .process(plane.bytes,
            width: image.width,
            height: image.height,
            rowStride: plane.bytesPerRow,
            pixelStride: bgra ? 4 : (plane.bytesPerPixel ?? 1),
            offset: bgra ? 1 : 0,
            rotation: rotation,
            timeSeconds: _now)
        .then((result) {
      if (result == null || !mounted || _camera != camera) return;
      setState(() => _result = result);
      if (widget.settings.autoCapture && _gate.shouldCapture(result, _now)) _take();
    }, onError: (Object _) {
      // A frame in a layout the tracker cannot read: the outline is simply not shown; the shutter still works.
    });
  }

  Future<void> _take() async {
    final camera = _camera;
    if (camera == null || _taking) return;
    final hint = _result?.quad;
    setState(() => _taking = true);
    try {
      final shot = await camera.takePicture();
      _gate.captured(_now);
      _tracker?.markCaptured();
      HapticFeedback.mediumImpact();
      if (mounted) {
        setState(() => _flash = true);
        Timer(const Duration(milliseconds: 120), () => mounted ? setState(() => _flash = false) : null);
      }
      // The page is worked out in the background, so the next one can be photographed right away.
      unawaited(_add(shot, hint));
    } on CameraException catch (e) {
      _say(e.description ?? 'The picture could not be taken.');
    } finally {
      if (mounted) setState(() => _taking = false);
    }
  }

  Future<void> _add(XFile shot, Quad? hint) async {
    if (mounted) setState(() => _processing++);
    try {
      await widget.store.addCapture(await shot.readAsBytes(), hint: hint, filter: widget.settings.filter);
    } catch (e) {
      _say('That picture could not be turned into a page. Try again.');
    } finally {
      try {
        await File(shot.path).delete();
      } on FileSystemException {
        // The camera's temporary file is already gone.
      }
      if (mounted) setState(() => _processing--);
    }
  }

  Future<void> _toggleTorch() async {
    final camera = _camera;
    if (camera == null) return;
    try {
      await camera.setFlashMode(_torch ? FlashMode.off : FlashMode.torch);
      setState(() => _torch = !_torch);
    } on CameraException {
      _say('This camera has no light.');
    }
  }

  void _say(String message) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(message)));
  }

  String get _hint {
    final result = _result;
    if (result?.quad == null) return 'Point the camera at a page';
    if (!widget.settings.autoCapture) return 'Press the button to scan';
    if (!result!.sceneChanged) return 'Scanned. Show the next page';
    if (result.confidence < CaptureGate.minConfidence) return 'Move so the whole page shows';
    return 'Hold still';
  }

  @override
  Widget build(BuildContext context) {
    final camera = _camera, scheme = Theme.of(context).colorScheme;
    final progress = _result == null || !widget.settings.autoCapture ? 0.0 : _gate.progress(_result!);
    return Scaffold(
      backgroundColor: Colors.black,
      body: SafeArea(
        child: Column(children: [
          Row(children: [
            IconButton(
                tooltip: 'Done',
                color: Colors.white,
                icon: const Icon(Icons.close),
                onPressed: () => Navigator.of(context).pop()),
            const Spacer(),
            ListenableBuilder(
              listenable: widget.settings,
              builder: (context, _) => TextButton.icon(
                style: TextButton.styleFrom(foregroundColor: widget.settings.autoCapture ? scheme.primaryContainer : Colors.white70),
                icon: Icon(widget.settings.autoCapture ? Icons.motion_photos_auto : Icons.motion_photos_off),
                label: Text(widget.settings.autoCapture ? 'Auto' : 'Manual'),
                onPressed: () => widget.settings.update((s) => s.autoCapture = !s.autoCapture),
              ),
            ),
            IconButton(
                tooltip: _torch ? 'Light off' : 'Light on',
                color: Colors.white,
                icon: Icon(_torch ? Icons.flashlight_on : Icons.flashlight_off),
                onPressed: camera == null ? null : _toggleTorch),
          ]),
          Expanded(
            child: Center(
              child: _problem != null
                  ? Padding(
                      padding: const EdgeInsets.all(32),
                      child: Text(_problem!, textAlign: TextAlign.center, style: const TextStyle(color: Colors.white)))
                  : camera == null
                      ? const CircularProgressIndicator()
                      // The preview is sideways-wide like the sensor; upright it is that shape turned.
                      : AspectRatio(
                          aspectRatio: 1 / camera.value.aspectRatio,
                          child: Stack(fit: StackFit.expand, children: [
                            CameraPreview(camera),
                            CustomPaint(
                                painter: QuadPainter(_result?.quad,
                                    color: progress > 0 ? scheme.primaryContainer : Colors.white)),
                            IgnorePointer(
                                child: AnimatedOpacity(
                                    opacity: _flash ? 0.7 : 0,
                                    duration: const Duration(milliseconds: 100),
                                    child: const ColoredBox(color: Colors.white))),
                          ]),
                        ),
            ),
          ),
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 8),
            child: Text(_problem == null ? _hint : '', style: const TextStyle(color: Colors.white, fontSize: 16)),
          ),
          ListenableBuilder(
            listenable: widget.settings,
            builder: (context, _) => SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              padding: const EdgeInsets.symmetric(horizontal: 12),
              child: Row(children: [
                for (final filter in PageFilter.values)
                  Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 4),
                    child: ChoiceChip(
                      label: Text(filterLabel(filter)),
                      selected: widget.settings.filter == filter,
                      onSelected: (_) => widget.settings.update((s) => s.filter = filter),
                    ),
                  ),
              ]),
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(24, 12, 24, 16),
            child: Row(mainAxisAlignment: MainAxisAlignment.spaceBetween, children: [
              const SizedBox(width: 64),
              _Shutter(progress: progress, busy: _taking, onPressed: camera == null ? null : _take),
              SizedBox(
                width: 64,
                child: ListenableBuilder(
                  listenable: widget.store,
                  builder: (context, _) => _LastPage(store: widget.store, processing: _processing),
                ),
              ),
            ]),
          ),
        ]),
      ),
    );
  }
}

/// The round button; the ring around it fills while the page is held still.
class _Shutter extends StatelessWidget {
  const _Shutter({required this.progress, required this.busy, required this.onPressed});

  final double progress;
  final bool busy;
  final VoidCallback? onPressed;

  @override
  Widget build(BuildContext context) {
    return Semantics(
      button: true,
      label: 'Scan page',
      child: GestureDetector(
        onTap: busy ? null : onPressed,
        child: SizedBox(
          width: 76,
          height: 76,
          child: Stack(alignment: Alignment.center, children: [
            SizedBox.expand(
                child: CircularProgressIndicator(
                    value: progress,
                    strokeWidth: 5,
                    backgroundColor: Colors.white30,
                    color: Theme.of(context).colorScheme.primaryContainer)),
            AnimatedContainer(
              duration: const Duration(milliseconds: 100),
              width: busy ? 48 : 58,
              height: busy ? 48 : 58,
              decoration: BoxDecoration(color: onPressed == null ? Colors.white38 : Colors.white, shape: BoxShape.circle),
            ),
          ]),
        ),
      ),
    );
  }
}

/// The newest page and how many there are; a spinner while pictures are still being worked on.
class _LastPage extends StatelessWidget {
  const _LastPage({required this.store, required this.processing});

  final DocumentStore store;
  final int processing;

  @override
  Widget build(BuildContext context) {
    final pages = store.pages;
    if (pages.isEmpty && processing == 0) return const SizedBox(height: 64);
    return Semantics(
      label: '${pages.length} pages. Done',
      button: true,
      child: GestureDetector(
        onTap: () => Navigator.of(context).pop(),
        child: SizedBox(
          height: 64,
          child: Stack(clipBehavior: Clip.none, fit: StackFit.expand, children: [
            if (pages.isNotEmpty)
              ClipRRect(
                  borderRadius: BorderRadius.circular(6),
                  child: Image.file(store.outputOf(pages.last), fit: BoxFit.cover, cacheWidth: 160)),
            if (processing > 0) const Center(child: SizedBox(width: 24, height: 24, child: CircularProgressIndicator(strokeWidth: 3))),
            Positioned(
              right: -6,
              top: -6,
              child: Badge(label: Text('${pages.length + processing}')),
            ),
          ]),
        ),
      ),
    );
  }
}
