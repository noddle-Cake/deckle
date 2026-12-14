import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;
import 'package:scan_engine/scan_engine.dart';

import '../services/page_renderer.dart';
import 'scan_page.dart';

/// The pages scanned so far. Lives in a folder, so pages survive closing the app (as on the desktop).
class DocumentStore extends ChangeNotifier {
  DocumentStore(this.folder, {this.renderer = const EnginePageRenderer()});

  /// Holds pages.json, each page's source picture and its finished page.
  final Directory folder;
  final PageRenderer renderer;

  final List<ScanPage> _pages = [];
  int _counter = 0;

  List<ScanPage> get pages => List.unmodifiable(_pages);
  bool get isEmpty => _pages.isEmpty;

  File fileOf(String name) => File(p.join(folder.path, name));
  File outputOf(ScanPage page) => fileOf(page.outputFile);
  File sourceOf(ScanPage page) => fileOf(page.sourceFile);
  File get _index => fileOf('pages.json');

  /// Reads the pages left from last time. Pages whose files are gone are dropped, and files no page uses are
  /// removed (a crash between writing a picture and writing the list leaves one behind).
  Future<void> load() async {
    await folder.create(recursive: true);
    _pages.clear();
    if (await _index.exists()) {
      try {
        final list = jsonDecode(await _index.readAsString()) as List;
        for (final entry in list) {
          final page = ScanPage.fromJson((entry as Map).cast<String, Object?>());
          if (await sourceOf(page).exists() && await outputOf(page).exists()) _pages.add(page);
        }
      } on FormatException {
        // An unreadable list is treated as empty; the pictures it named are cleaned up below.
      } on TypeError {
        // Same: a list written by something else.
      }
    }
    final used = {'pages.json', for (final page in _pages) ...[page.sourceFile, page.outputFile]};
    await for (final entry in folder.list()) {
      if (entry is File && !used.contains(p.basename(entry.path))) await entry.delete();
    }
    notifyListeners();
  }

  /// Adds a camera picture: finds the page in it (starting from [hint]) and flattens it.
  Future<ScanPage> addCapture(Uint8List jpeg, {Quad? hint, required PageFilter filter}) async {
    final id = _newId();
    final source = '$id.src.jpg', output = '$id.0.jpg';
    await fileOf(source).writeAsBytes(jpeg, flush: true);
    try {
      final result = await renderer.capture(jpeg, hint: hint, filter: filter, outPath: fileOf(output).path);
      final page = ScanPage(
        id: id,
        sourceFile: source,
        outputFile: output,
        width: result.width,
        height: result.height,
        // Without a page in the picture the whole of it is kept; the corners can be set by hand.
        quad: result.quad ?? Quad.full,
        filter: filter,
      );
      await _insert(page);
      return page;
    } catch (_) {
      await _discard([source, output]);
      rethrow;
    }
  }

  /// Adds a page that came from a scanner at [dpi], as it is.
  Future<ScanPage> addScan(Uint8List jpeg, {required int dpi}) async {
    final id = _newId();
    final source = '$id.src.jpg';
    await fileOf(source).writeAsBytes(jpeg, flush: true);
    try {
      final size = await renderer.sizeOf(jpeg);
      final page = ScanPage(
          id: id, sourceFile: source, outputFile: source, width: size.width, height: size.height, dpi: dpi);
      await _insert(page);
      return page;
    } catch (_) {
      await _discard([source]);
      rethrow;
    }
  }

  /// Changes a page's corners, filter or direction and renders it again from its source picture.
  Future<ScanPage> edit(ScanPage page, {Quad? Function()? quad, PageFilter? filter, int? quarterTurns}) async {
    final index = _pages.indexWhere((e) => e.id == page.id);
    if (index < 0) throw StateError('Page ${page.id} is no longer in the document');
    var next = page.copyWith(quad: quad, filter: filter, quarterTurns: quarterTurns == null ? null : quarterTurns % 4);
    if (next.isUnedited) {
      final size = await renderer.sizeOf(await sourceOf(page).readAsBytes());
      next = next.copyWith(outputFile: page.sourceFile, width: size.width, height: size.height);
    } else {
      // A new file name each time: pictures are cached by name, and the old page stays whole until this one is.
      final output = '${page.id}.${++_counter}.jpg';
      try {
        final result = await renderer.render(await sourceOf(page).readAsBytes(),
            quad: next.quad, filter: next.filter, quarterTurns: next.quarterTurns, outPath: fileOf(output).path);
        next = next.copyWith(outputFile: output, width: result.width, height: result.height);
      } catch (_) {
        await _discard([output]);
        rethrow;
      }
    }
    // The page may have moved or gone while it was rendering.
    final now = _pages.indexWhere((e) => e.id == page.id);
    if (now < 0) {
      if (next.outputFile != page.sourceFile) await _discard([next.outputFile]);
      throw StateError('Page ${page.id} was removed while it was being changed');
    }
    final old = _pages[now];
    _pages[now] = next;
    await _save();
    if (old.outputFile != old.sourceFile && old.outputFile != next.outputFile) await _discard([old.outputFile]);
    notifyListeners();
    return next;
  }

  Future<void> remove(ScanPage page) async {
    final index = _pages.indexWhere((e) => e.id == page.id);
    if (index < 0) return;
    final removed = _pages.removeAt(index);
    await _save();
    await _discard([removed.sourceFile, removed.outputFile]);
    notifyListeners();
  }

  /// Moves the page at [from] so that it ends up at [to].
  Future<void> move(int from, int to) async {
    _pages.insert(to, _pages.removeAt(from));
    notifyListeners();
    await _save();
  }

  Future<void> clear() async {
    final files = [for (final page in _pages) ...[page.sourceFile, page.outputFile]];
    _pages.clear();
    await _save();
    await _discard(files);
    notifyListeners();
  }

  String _newId() => '${DateTime.now().microsecondsSinceEpoch.toRadixString(36)}${(++_counter).toRadixString(36)}';

  Future<void> _insert(ScanPage page) async {
    _pages.add(page);
    await _save();
    notifyListeners();
  }

  /// Written to a second file and renamed, so a crash half-way never leaves a broken list.
  Future<void> _save() async {
    final temp = fileOf('pages.json.tmp');
    await temp.writeAsString(jsonEncode([for (final page in _pages) page.toJson()]), flush: true);
    await temp.rename(_index.path);
  }

  Future<void> _discard(Iterable<String> names) async {
    for (final name in names.toSet()) {
      final file = fileOf(name);
      if (await file.exists()) await file.delete();
    }
  }
}
