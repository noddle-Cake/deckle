import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:scan_engine/scan_engine.dart';

import '../escl/escl_models.dart';

/// The few choices that are remembered between runs.
class Settings extends ChangeNotifier {
  Settings(this.file);

  final File file;

  /// Take the picture by itself once the page is held still.
  bool autoCapture = true;

  /// Filter for new camera pages.
  PageFilter filter = PageFilter.document;

  /// Scanners added by address.
  List<EsclDevice> scanners = [];

  Future<void> load() async {
    try {
      final json = (jsonDecode(await file.readAsString()) as Map).cast<String, Object?>();
      autoCapture = json['autoCapture'] as bool? ?? true;
      filter = PageFilter.values.asNameMap()[json['filter']] ?? PageFilter.document;
      scanners = [for (final e in json['scanners'] as List? ?? const []) EsclDevice.fromJson((e as Map).cast())];
    } on IOException {
      // First run: nothing saved yet.
    } on FormatException {
      // Unreadable: start from the defaults.
    } on TypeError {
      // Same.
    }
  }

  Future<void> update(void Function(Settings settings) change) async {
    change(this);
    notifyListeners();
    await file.parent.create(recursive: true);
    await file.writeAsString(jsonEncode({
      'autoCapture': autoCapture,
      'filter': filter.name,
      'scanners': [for (final s in scanners) s.toJson()],
    }));
  }
}
