/// Where a network scanner takes the paper from.
enum EsclSource {
  platen('Platen', 'Flatbed'),
  feeder('Feeder', 'Feeder'),
  duplex('Feeder', 'Feeder, both sides');

  const EsclSource(this.wire, this.label);
  final String wire, label;
}

enum EsclColor {
  color('RGB24', 'Color'),
  gray('Grayscale8', 'Grayscale');

  const EsclColor(this.wire, this.label);
  final String wire, label;
}

/// Paper sizes offered for a scan, in 1/300 inch (the unit eSCL uses).
enum EsclPaper {
  max('Whole scan area', 0, 0),
  a4('A4', 2480, 3508),
  letter('Letter', 2550, 3300),
  legal('Legal', 2550, 4200),
  a5('A5', 1748, 2480);

  const EsclPaper(this.label, this.width, this.height);
  final String label;
  final int width, height;
}

/// What one paper source of a scanner can do.
class EsclInput {
  const EsclInput({required this.maxWidth, required this.maxHeight, required this.colors, required this.resolutions,
      required this.formats});

  /// Scan area in 1/300 inch.
  final int maxWidth, maxHeight;
  final List<EsclColor> colors;
  final List<int> resolutions;

  /// MIME types the scanner can deliver.
  final Set<String> formats;
}

class EsclCapabilities {
  const EsclCapabilities({required this.model, required this.inputs});

  final String model;
  final Map<EsclSource, EsclInput> inputs;

  /// The resolution to preselect: 300 dpi if offered, else the nearest to it.
  static int preferredResolution(List<int> offered) =>
      offered.reduce((a, b) => (a - 300).abs() <= (b - 300).abs() ? a : b);
}

class EsclSettings {
  const EsclSettings({required this.source, required this.color, required this.resolution, this.paper = EsclPaper.max});

  final EsclSource source;
  final EsclColor color;
  final int resolution;
  final EsclPaper paper;
}

/// A scanner on the network.
class EsclDevice {
  const EsclDevice({required this.name, required this.base, this.manual = false});

  final String name;

  /// The scanner's eSCL address, e.g. http://192.168.1.20:8080/eSCL (no slash at the end).
  final Uri base;

  /// Entered by hand rather than found on the network.
  final bool manual;

  /// Makes a device from what someone typed: "192.168.1.20", "printer.local:8080", or a full address.
  /// Returns null when it is not an address.
  static EsclDevice? fromInput(String input) {
    var text = input.trim();
    if (text.isEmpty || text.contains(RegExp(r'\s'))) return null;
    if (!text.contains('://')) text = 'http://$text';
    final uri = Uri.tryParse(text);
    if (uri == null || uri.host.isEmpty || !(uri.isScheme('http') || uri.isScheme('https'))) return null;
    final path = uri.path.replaceAll(RegExp(r'/+$'), '');
    final base = uri.replace(path: path.isEmpty ? '/eSCL' : path, query: null, fragment: null);
    return EsclDevice(name: uri.host, base: Uri.parse(base.toString().replaceAll(RegExp(r'[?#]$'), '')), manual: true);
  }

  Map<String, Object?> toJson() => {'name': name, 'base': base.toString()};

  static EsclDevice fromJson(Map<String, Object?> json) =>
      EsclDevice(name: json['name'] as String, base: Uri.parse(json['base'] as String), manual: true);

  @override
  bool operator ==(Object other) => other is EsclDevice && other.base == base;

  @override
  int get hashCode => base.hashCode;
}

/// Something went wrong at the scanner. [message] is written for the person holding the phone.
class EsclException implements Exception {
  const EsclException(this.message);
  final String message;

  @override
  String toString() => message;
}
