import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import 'model/document_store.dart';
import 'model/settings.dart';
import 'screens/home_screen.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  // Upright only: the camera screen works out which way frames are turned from this.
  await SystemChrome.setPreferredOrientations([DeviceOrientation.portraitUp]);
  final support = await getApplicationSupportDirectory();
  final store = DocumentStore(Directory(p.join(support.path, 'session')));
  final settings = Settings(File(p.join(support.path, 'settings.json')));
  await Future.wait([store.load(), settings.load()]);
  runApp(DeckleApp(store: store, settings: settings));
}

class DeckleApp extends StatelessWidget {
  const DeckleApp({super.key, required this.store, required this.settings});

  final DocumentStore store;
  final Settings settings;

  /// The green of the Deckle website and icon.
  static const reed = Color(0xFF0F6B5F);

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'Deckle',
      theme: ThemeData(colorScheme: ColorScheme.fromSeed(seedColor: reed)),
      darkTheme: ThemeData(colorScheme: ColorScheme.fromSeed(seedColor: reed, brightness: Brightness.dark)),
      home: HomeScreen(store: store, settings: settings),
    );
  }
}
