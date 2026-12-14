import 'dart:io';

import 'package:flutter/material.dart';
import 'package:scan_engine/scan_engine.dart';

import '../model/document_store.dart';
import '../model/scan_page.dart';
import '../widgets/quad_painter.dart';

/// Drag the four corners onto the page in the picture as it was taken.
class CropScreen extends StatefulWidget {
  const CropScreen({super.key, required this.store, required this.page});

  final DocumentStore store;
  final ScanPage page;

  @override
  State<CropScreen> createState() => _CropScreenState();
}

class _CropScreenState extends State<CropScreen> {
  late Quad _quad = widget.page.quad ?? Quad.full;
  late final Future<({int width, int height})> _size = () async {
    return widget.store.renderer.sizeOf(await widget.store.sourceOf(widget.page).readAsBytes());
  }();
  int? _corner;
  bool _saving = false;

  Future<void> _save() async {
    setState(() => _saving = true);
    final navigator = Navigator.of(context), messenger = ScaffoldMessenger.of(context);
    try {
      // The whole picture of a scanner page means "not cropped", which keeps the scan untouched.
      final whole = _quad == Quad.full && widget.page.fromScanner;
      await widget.store.edit(widget.page, quad: () => whole ? null : _quad);
      navigator.pop();
    } catch (e) {
      messenger.showSnackBar(const SnackBar(content: Text('The page could not be changed.')));
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final color = Theme.of(context).colorScheme.primary;
    return Scaffold(
      backgroundColor: Colors.black,
      appBar: AppBar(
        title: const Text('Corners'),
        actions: [
          TextButton(onPressed: _saving ? null : () => setState(() => _quad = Quad.full), child: const Text('Whole picture')),
          TextButton(onPressed: _saving || !_quad.isConvex ? null : _save, child: const Text('Done')),
        ],
        bottom: _saving ? const PreferredSize(preferredSize: Size.fromHeight(4), child: LinearProgressIndicator()) : null,
      ),
      body: FutureBuilder(
        future: _size,
        builder: (context, snapshot) {
          final size = snapshot.data;
          if (size == null) return const Center(child: CircularProgressIndicator());
          return Padding(
            // Room for a finger on a corner at the very edge of the picture.
            padding: const EdgeInsets.all(24),
            child: Center(
              child: AspectRatio(
                aspectRatio: size.width / size.height,
                child: LayoutBuilder(builder: (context, box) {
                  final view = box.biggest;
                  return GestureDetector(
                    key: const Key('picture'),
                    onPanStart: (details) {
                      // The nearest corner, if the finger came down reasonably close to it.
                      var best = 56.0;
                      _corner = null;
                      for (var i = 0; i < 4; i++) {
                        final d = (Offset(_quad.x(i) * view.width, _quad.y(i) * view.height) - details.localPosition).distance;
                        if (d < best) {
                          best = d;
                          _corner = i;
                        }
                      }
                    },
                    onPanUpdate: (details) {
                      final corner = _corner;
                      if (corner == null || _saving) return;
                      setState(() => _quad = _quad.withCorner(
                          corner,
                          _quad.x(corner) + details.delta.dx / view.width,
                          _quad.y(corner) + details.delta.dy / view.height));
                    },
                    child: Stack(fit: StackFit.expand, clipBehavior: Clip.none, children: [
                      Image.file(File(widget.store.sourceOf(widget.page).path), fit: BoxFit.fill),
                      CustomPaint(
                          painter: QuadPainter(_quad, color: _quad.isConvex ? color : Colors.red, handles: true, fill: false)),
                    ]),
                  );
                }),
              ),
            ),
          );
        },
      ),
    );
  }
}
