import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;

import '../model/document_store.dart';
import '../model/scan_page.dart';

/// Writes the document as files to share. Names follow the desktop app: "Scan 2026-11-16 14.30.05".
class Exporter {
  const Exporter();

  static String baseName(DateTime time) {
    String two(int v) => v.toString().padLeft(2, '0');
    return 'Scan ${time.year}-${two(time.month)}-${two(time.day)} ${two(time.hour)}.${two(time.minute)}.${two(time.second)}';
  }

  /// One PDF with every page. The pages' JPEG data goes in as it is, without being compressed again.
  Future<File> writePdf(DocumentStore store, Directory folder, {DateTime? time}) async {
    final document = pw.Document(producer: 'Deckle');
    for (final page in store.pages) {
      final image = pw.MemoryImage(await store.outputOf(page).readAsBytes());
      final size = pageSize(page);
      document.addPage(pw.Page(
        pageFormat: PdfPageFormat(size.width, size.height),
        margin: pw.EdgeInsets.zero,
        build: (_) => pw.Image(image, fit: pw.BoxFit.fill),
      ));
    }
    await folder.create(recursive: true);
    final file = File(p.join(folder.path, '${baseName(time ?? DateTime.now())}.pdf'));
    await file.writeAsBytes(await document.save(), flush: true);
    return file;
  }

  /// One JPEG per page: "Scan … (page 01).jpg", or without the suffix when there is a single page.
  Future<List<File>> writeJpegs(DocumentStore store, Directory folder, {DateTime? time}) async {
    await folder.create(recursive: true);
    final base = baseName(time ?? DateTime.now()), pages = store.pages;
    final digits = pages.length.toString().length < 2 ? 2 : pages.length.toString().length;
    return [
      for (final (i, page) in pages.indexed)
        await store.outputOf(page).copy(p.join(folder.path,
            pages.length == 1 ? '$base.jpg' : '$base (page ${(i + 1).toString().padLeft(digits, '0')}).jpg')),
    ];
  }

  /// Paper size of a page in PDF points (1/72 inch).
  ///
  /// A scanner page has a known resolution, so its size is exact. A camera picture has no scale: it becomes A4 or
  /// Letter when its shape matches one of them, otherwise a sheet as long as A4 with the picture's own shape.
  static ({double width, double height}) pageSize(ScanPage page) {
    final w = page.width.toDouble(), h = page.height.toDouble();
    if (page.dpi case final dpi?) return (width: w / dpi * 72, height: h / dpi * 72);
    final long = w > h ? w : h, short = w > h ? h : w, shape = long / short;
    final (double paperShort, double paperLong) = switch (shape) {
      > 1.37 && < 1.46 => (PdfPageFormat.a4.width, PdfPageFormat.a4.height),
      > 1.26 && < 1.33 => (PdfPageFormat.letter.width, PdfPageFormat.letter.height),
      _ => (PdfPageFormat.a4.height / shape, PdfPageFormat.a4.height),
    };
    return w > h ? (width: paperLong, height: paperShort) : (width: paperShort, height: paperLong);
  }
}
