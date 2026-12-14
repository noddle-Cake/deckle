import 'dart:io';

import 'package:deckle_mobile/main.dart';
import 'package:deckle_mobile/model/document_store.dart';
import 'package:deckle_mobile/model/settings.dart';
import 'package:deckle_mobile/screens/crop_screen.dart';
import 'package:deckle_mobile/screens/scanner_screen.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:scan_engine/scan_engine.dart';

import 'support.dart';

void main() {
  late Directory scratch;
  late DocumentStore store;
  late Settings settings;

  // Files and the engine need real time, which widget tests only allow inside runAsync.
  Future<void> open(WidgetTester tester, {int pages = 0}) async {
    await tester.runAsync(() async {
      scratch = Directory.systemTemp.createTempSync('deckle_mobile_ui');
      store = DocumentStore(Directory('${scratch.path}/session'));
      settings = Settings(File('${scratch.path}/settings.json'));
      await store.load();
      final jpeg = photoOfSheet(scratch);
      for (var i = 0; i < pages; i++) {
        i == 0 ? await store.addScan(jpeg, dpi: 300) : await store.addCapture(jpeg, filter: PageFilter.document);
      }
    });
    addTearDown(() => scratch.deleteSync(recursive: true));
    await tester.pumpWidget(DeckleApp(store: store, settings: settings));
  }

  /// Lets real work (files, the engine, the network) finish, until [done] holds.
  Future<void> until(WidgetTester tester, bool Function() done, {bool settle = true}) async {
    for (var i = 0; i < 100 && !done(); i++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
      await tester.pump(const Duration(milliseconds: 50));
    }
    if (settle) await tester.pumpAndSettle();
    expect(done(), isTrue);
  }

  testWidgets('an empty document explains itself and offers both ways to scan', (tester) async {
    await open(tester);
    expect(find.text('No pages yet'), findsOneWidget);
    expect(find.text('Camera'), findsOneWidget);
    expect(find.text('Scanner'), findsOneWidget);
    expect(find.byTooltip('Share'), findsNothing);
  });

  testWidgets('pages are listed with where they came from; deleting all asks first', (tester) async {
    await open(tester, pages: 2);
    expect(find.text('2 pages'), findsOneWidget);
    expect(find.text('Scanner, 300 dpi'), findsOneWidget);
    expect(find.text('Camera, document'), findsOneWidget);

    await tester.tap(find.byTooltip('Delete all pages'));
    await tester.pumpAndSettle();
    expect(find.text('Delete all 2 pages?'), findsOneWidget);
    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();
    expect(store.pages.length, 2);

    await tester.tap(find.byTooltip('Delete all pages'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Delete'));
    await until(tester, () => find.text('No pages yet').evaluate().isNotEmpty);
    expect(store.isEmpty, isTrue);
  });

  testWidgets('a page opens with its tools, and deleting it returns to the list', (tester) async {
    await open(tester, pages: 2);
    await tester.tap(find.text('Page 2'));
    await tester.pumpAndSettle();
    expect(find.text('Page 2 of 2'), findsOneWidget);
    for (final tool in ['Set the corners', 'Turn right', 'Filter', 'Delete page']) {
      expect(find.byTooltip(tool), findsOneWidget);
    }
    await tester.tap(find.byTooltip('Delete page'));
    await until(tester, () => find.text('1 page').evaluate().isNotEmpty);
  });

  testWidgets('corners: crossed corners cannot be saved; dragging one and saving renders the page again', (tester) async {
    await open(tester, pages: 2);
    final page = store.pages[1];
    await tester.pumpWidget(MaterialApp(home: CropScreen(store: store, page: page)));
    await until(tester, () => find.byKey(const Key('picture')).evaluate().isNotEmpty);
    TextButton done() => tester.widget(find.widgetWithText(TextButton, 'Done'));
    expect(done().onPressed, isNotNull);

    final picture = tester.getRect(find.byKey(const Key('picture')));
    Offset corner(int i) => Offset(picture.left + page.quad!.x(i) * picture.width, picture.top + page.quad!.y(i) * picture.height);
    // Top-left dragged past bottom-right: the outline folds over.
    final drag = await tester.startGesture(corner(0));
    await drag.moveTo(corner(0) + const Offset(20, 20));
    await drag.moveTo(corner(2) + const Offset(30, 30));
    await tester.pump();
    expect(done().onPressed, isNull);
    await drag.moveTo(corner(0) + const Offset(30, 30));
    await drag.up();
    await tester.pump();
    expect(done().onPressed, isNotNull);

    await tester.tap(find.text('Done'));
    await until(tester, () => store.pages[1].outputFile != page.outputFile, settle: false);
    final edited = store.pages[1];
    expect(edited.outputFile, isNot(page.outputFile));
    expect(edited.quad!.x(0), greaterThan(page.quad!.x(0) + 0.02));
    expect(edited.quad!.y(0), greaterThan(page.quad!.y(0) + 0.02));
  });

  testWidgets('scanner screen: says when the network cannot be searched; a typed address is checked and remembered',
      (tester) async {
    // Widget tests answer every HTTP request with a made-up 400; this one needs the real refusal.
    HttpOverrides.global = null;
    await open(tester);
    await tester.pumpWidget(MaterialApp(home: ScannerScreen(store: store, settings: settings)));
    // No service discovery in the test environment.
    await until(tester, () => find.textContaining('Searching the network is not possible').evaluate().isNotEmpty, settle: false);

    await tester.tap(find.text('Add by address'));
    await tester.pump(const Duration(seconds: 1));
    await tester.enterText(find.byType(TextField), 'not an address');
    await tester.tap(find.text('Add'));
    await tester.pump();
    expect(find.text('Enter an address such as 192.168.1.20'), findsOneWidget);

    await tester.enterText(find.byType(TextField), '127.0.0.1:9');
    await tester.tap(find.text('Add')); // nothing listens on port 9
    await until(tester, () => find.textContaining('Could not reach the scanner at 127.0.0.1').evaluate().isNotEmpty, settle: false);
    expect(settings.scanners.single.base, Uri.parse('http://127.0.0.1:9/eSCL'));
    expect(find.text('Scan'), findsNothing);

    await tester.tap(find.byTooltip('Forget this scanner'));
    await tester.pump();
    expect(settings.scanners, isEmpty);
  });
}
