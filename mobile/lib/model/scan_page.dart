import 'package:scan_engine/scan_engine.dart';

/// One page of the document being put together.
///
/// The picture as it came in ([sourceFile]) is kept, so the corners, filter and direction can be changed later
/// without loss. [outputFile] is the finished page that is shown and exported.
class ScanPage {
  const ScanPage({
    required this.id,
    required this.sourceFile,
    required this.outputFile,
    required this.width,
    required this.height,
    this.quad,
    this.filter = PageFilter.none,
    this.quarterTurns = 0,
    this.dpi,
  });

  final String id;

  /// File names inside the session folder.
  final String sourceFile, outputFile;

  /// Size of [outputFile] in pixels.
  final int width, height;

  /// Corners of the page in the source picture; null uses the whole picture (scanner pages).
  final Quad? quad;
  final PageFilter filter;

  /// Clockwise quarter turns applied after flattening.
  final int quarterTurns;

  /// Resolution the page was scanned at; null for camera pictures, which have no fixed scale.
  final int? dpi;

  bool get fromScanner => dpi != null;

  /// True when [outputFile] is just the source, untouched.
  bool get isUnedited => quad == null && filter == PageFilter.none && quarterTurns % 4 == 0;

  ScanPage copyWith({
    String? outputFile,
    int? width,
    int? height,
    Quad? Function()? quad,
    PageFilter? filter,
    int? quarterTurns,
  }) =>
      ScanPage(
        id: id,
        sourceFile: sourceFile,
        outputFile: outputFile ?? this.outputFile,
        width: width ?? this.width,
        height: height ?? this.height,
        quad: quad != null ? quad() : this.quad,
        filter: filter ?? this.filter,
        quarterTurns: quarterTurns ?? this.quarterTurns,
        dpi: dpi,
      );

  Map<String, Object?> toJson() => {
        'id': id,
        'source': sourceFile,
        'output': outputFile,
        'width': width,
        'height': height,
        'quad': quad?.values,
        'filter': filter.name,
        'turns': quarterTurns,
        'dpi': dpi,
      };

  static ScanPage fromJson(Map<String, Object?> json) => ScanPage(
        id: json['id'] as String,
        sourceFile: json['source'] as String,
        outputFile: json['output'] as String,
        width: json['width'] as int,
        height: json['height'] as int,
        quad: json['quad'] == null ? null : Quad([for (final v in json['quad'] as List) (v as num).toDouble()]),
        filter: PageFilter.values.asNameMap()[json['filter']] ?? PageFilter.none,
        quarterTurns: json['turns'] as int? ?? 0,
        dpi: json['dpi'] as int?,
      );
}
