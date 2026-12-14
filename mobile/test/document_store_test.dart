import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:deckle_mobile/model/document_store.dart';
import 'package:deckle_mobile/services/exporter.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:scan_engine/scan_engine.dart';

import 'support.dart';

void main() {
  late Directory scratch, folder;
  late DocumentStore store;

  setUp(() async {
    scratch = Directory.systemTemp.createTempSync('deckle_mobile_test');
    folder = Directory('${scratch.path}/session');
    store = DocumentStore(folder);
    await store.load();
  });
  tearDown(() => scratch.deleteSync(recursive: true));

  List<String> files() => [for (final f in folder.listSync()) f.uri.pathSegments.last]..sort();

  test('a camera picture becomes a flattened page, found without a hint', () async {
    final page = await store.addCapture(photoOfSheet(scratch), filter: PageFilter.document);
    expect(page.quad!.distanceTo(sheet), lessThan(0.01));
    // The sheet is about 0.65 x 0.65 of an 800 x 600 picture.
    expect(page.width, closeTo(560, 12));
    expect(page.height, closeTo(390, 12));
    expect(store.outputOf(page).lengthSync(), greaterThan(1000));
    expect(files(), [page.outputFile, page.sourceFile, 'pages.json']..sort());
  });

  test('a picture with no page in it is kept whole', () async {
    final blank = photoOfSheet(scratch, width: 64, height: 64, withSheet: false);
    final page = await store.addCapture(blank, filter: PageFilter.none);
    expect(page.quad, Quad.full);
    expect((page.width, page.height), (64, 64));
  });

  test('editing renders again from the source and removes the old page file', () async {
    final page = await store.addCapture(photoOfSheet(scratch), filter: PageFilter.none);
    final turned = await store.edit(page, quarterTurns: 1, filter: PageFilter.blackWhite);
    expect((turned.width, turned.height), (page.height, page.width));
    expect(turned.outputFile, isNot(page.outputFile));
    expect(store.outputOf(page).existsSync(), isFalse);
    expect(store.pages.single.filter, PageFilter.blackWhite);
    final whole = await store.edit(turned, quad: () => Quad.full, quarterTurns: 0, filter: PageFilter.none);
    expect((whole.width, whole.height), (800, 600));
    expect(files().length, 3);
  });

  test('a scanner page is kept as it came, until it is edited, and goes back to that when edits are undone', () async {
    final jpeg = photoOfSheet(scratch);
    final page = await store.addScan(jpeg, dpi: 300);
    expect(page.outputFile, page.sourceFile);
    expect(store.outputOf(page).readAsBytesSync(), jpeg);
    expect((page.width, page.height, page.dpi), (800, 600, 300));
    final turned = await store.edit(page, quarterTurns: 3);
    expect(turned.outputFile, isNot(page.sourceFile));
    expect((turned.width, turned.height), (600, 800));
    final back = await store.edit(turned, quarterTurns: 4);
    expect(back.outputFile, page.sourceFile);
    expect(store.sourceOf(back).readAsBytesSync(), jpeg);
    expect(files().length, 2);
  });

  test('pages come back after a restart, in order; leftovers and missing pages are cleaned up', () async {
    final jpeg = photoOfSheet(scratch);
    final a = await store.addScan(jpeg, dpi: 300), b = await store.addScan(jpeg, dpi: 150);
    final c = await store.addCapture(jpeg, filter: PageFilter.gray);
    await store.move(2, 0);
    expect([for (final p in store.pages) p.id], [c.id, a.id, b.id]);
    File('${folder.path}/stray.jpg').writeAsBytesSync([1, 2, 3]);
    store.sourceOf(b).deleteSync();

    final again = DocumentStore(folder);
    await again.load();
    expect([for (final p in again.pages) p.id], [c.id, a.id]);
    expect(again.pages.first.filter, PageFilter.gray);
    expect(again.pages.first.quad, c.quad);
    expect(files().length, 4); // pages.json, c's two files, a's one

    await again.remove(again.pages.first);
    await again.clear();
    expect(files(), ['pages.json']);
    expect(jsonDecode(File('${folder.path}/pages.json').readAsStringSync()), isEmpty);
  });

  test('a broken page list starts an empty document', () async {
    File('${folder.path}/pages.json').writeAsStringSync('{"not": "a list"');
    await store.load();
    expect(store.isEmpty, isTrue);
  });

  test('a picture that cannot be read adds nothing and leaves no files', () async {
    await expectLater(store.addCapture(Uint8List.fromList([1, 2, 3]), filter: PageFilter.none), throwsA(anything));
    await expectLater(store.addScan(Uint8List.fromList([1, 2, 3]), dpi: 300), throwsA(anything));
    expect(store.isEmpty, isTrue);
    expect(files(), isEmpty);
  });

  group('export', () {
    final time = DateTime(2026, 11, 6, 9, 5, 3);

    test('PDF: one page each, the JPEG data as it is, paper sizes from resolution or shape', () async {
      final jpeg = photoOfSheet(scratch, width: 850, height: 1100);
      final scanned = await store.addScan(jpeg, dpi: 100);
      final photo = await store.addCapture(photoOfSheet(scratch), filter: PageFilter.none);
      final file = await const Exporter().writePdf(store, Directory('${scratch.path}/out'), time: time);
      expect(file.uri.pathSegments.last, 'Scan 2026-11-06 09.05.03.pdf');
      final text = latin1.decode(file.readAsBytesSync());
      expect(text, startsWith('%PDF-'));
      expect('/DCTDecode'.allMatches(text).length, 2);
      expect(RegExp(r'/Type\s*/Page\b').allMatches(text).length, 2);
      // 850 x 1100 at 100 dpi is Letter: 612 x 792 points.
      expect(Exporter.pageSize(scanned), (width: 612.0, height: 792.0));
      expect(text, contains(RegExp(r'/MediaBox\s*\[\s*0 0 612 792\s*\]')));
      // The photo's page (about 560 x 390, shape 1.44) is A4 on its side.
      final size = Exporter.pageSize(photo);
      expect(size.width, closeTo(841.9, 0.1));
      expect(size.height, closeTo(595.3, 0.1));
    });

    test('a square picture gives a square sheet as long as A4', () async {
      final page = await store.addCapture(photoOfSheet(scratch, width: 64, height: 64, withSheet: false), filter: PageFilter.none);
      final size = Exporter.pageSize(page);
      expect(size.width, closeTo(841.89, 0.01));
      expect(size.height, closeTo(841.89, 0.01));
    });

    test('JPEG: numbered files, or a plain name for a single page', () async {
      final jpeg = photoOfSheet(scratch);
      await store.addScan(jpeg, dpi: 300);
      final out = Directory('${scratch.path}/out');
      final one = await const Exporter().writeJpegs(store, out, time: time);
      expect([for (final f in one) f.uri.pathSegments.last], ['Scan 2026-11-06 09.05.03.jpg']);
      await store.addScan(jpeg, dpi: 300);
      final two = await const Exporter().writeJpegs(store, out, time: time);
      expect([for (final f in two) Uri.decodeComponent(f.uri.pathSegments.last)],
          ['Scan 2026-11-06 09.05.03 (page 01).jpg', 'Scan 2026-11-06 09.05.03 (page 02).jpg']);
      expect(two.last.readAsBytesSync(), jpeg);
    });
  });
}
