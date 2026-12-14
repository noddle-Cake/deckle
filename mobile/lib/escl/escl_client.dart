import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:xml/xml.dart';

import 'escl_models.dart';

/// Talks eSCL (AirScan, Mopria) to a network scanner: the driverless protocol nearly every network scanner and
/// multifunction printer made since about 2015 speaks. The desktop app uses the same protocol through NAPS2.
class EsclClient {
  EsclClient(this.device, {HttpClient? http, this.retryDelay = const Duration(seconds: 2)})
      : _http = http ?? (HttpClient()..connectionTimeout = const Duration(seconds: 8)) {
    // Scanners that only offer HTTPS identify themselves with a certificate they made up, which no phone can
    // check. It is accepted for this one address on the local network, as every eSCL client does.
    _http.badCertificateCallback = (certificate, host, port) => host == device.base.host;
  }

  final EsclDevice device;
  final HttpClient _http;

  /// How long to wait before asking again while the scanner says it is busy.
  final Duration retryDelay;

  bool _cancelled = false;
  Uri? _job;

  Uri _at(String path) => device.base.replace(path: '${device.base.path}/$path');

  Future<EsclCapabilities> capabilities() async {
    final document = _parse(await _getText(_at('ScannerCapabilities')));
    final model = _text(document.rootElement, 'MakeAndModel') ?? device.name;
    final inputs = <EsclSource, EsclInput>{};
    for (final (source, element) in [
      (EsclSource.platen, 'PlatenInputCaps'),
      (EsclSource.feeder, 'AdfSimplexInputCaps'),
      (EsclSource.duplex, 'AdfDuplexInputCaps'),
    ]) {
      final caps = _first(document.rootElement, element);
      if (caps == null) continue;
      final colors = {for (final e in _all(caps, 'ColorMode')) e.innerText.trim()};
      final resolutions = {
        for (final e in _all(caps, 'XResolution')) ?int.tryParse(e.innerText.trim()),
      }.toList()
        ..sort();
      final range = _first(caps, 'XResolutionRange');
      if (resolutions.isEmpty && range != null) {
        final min = int.tryParse(_text(range, 'Min') ?? '') ?? 75, max = int.tryParse(_text(range, 'Max') ?? '') ?? 600;
        resolutions.addAll([for (final dpi in const [75, 100, 150, 200, 300, 600, 1200]) if (dpi >= min && dpi <= max) dpi]);
      }
      final input = EsclInput(
        maxWidth: int.tryParse(_text(caps, 'MaxWidth') ?? '') ?? 2550,
        maxHeight: int.tryParse(_text(caps, 'MaxHeight') ?? '') ?? 3508,
        colors: [for (final c in EsclColor.values) if (colors.contains(c.wire)) c],
        resolutions: resolutions,
        formats: {
          for (final name in const ['DocumentFormat', 'DocumentFormatExt'])
            for (final e in _all(caps, name)) e.innerText.trim().toLowerCase(),
        },
      );
      if (input.colors.isNotEmpty && input.resolutions.isNotEmpty) inputs[source] = input;
    }
    if (inputs.isEmpty) throw const EsclException('The scanner did not say what it can do.');
    return EsclCapabilities(model: model, inputs: inputs);
  }

  /// Scans and delivers each page as JPEG data as soon as the scanner hands it over. The flatbed gives one page,
  /// a feeder gives pages until it is empty. Ends early, without an error, after [cancel].
  Stream<Uint8List> scan(EsclSettings settings, EsclInput input) async* {
    _cancelled = false;
    if (!input.formats.contains('image/jpeg')) {
      throw const EsclException('This scanner cannot deliver pictures (JPEG), only other formats.');
    }
    final HttpClientResponse created;
    try {
      final request = await _http.postUrl(_at('ScanJobs'));
      request.headers.contentType = ContentType('text', 'xml', charset: 'utf-8');
      request.add(utf8.encode(requestXml(settings, input)));
      created = await request.close();
      await created.drain<void>();
    } on IOException catch (e) {
      throw EsclException(_unreachable(e));
    }
    final location = created.headers.value(HttpHeaders.locationHeader);
    if (created.statusCode != HttpStatus.created || location == null) {
      throw EsclException(await _refusal(created.statusCode, settings));
    }
    // Only the path is taken from the answer: some scanners name themselves "localhost" or an old address in it.
    final job = device.base.replace(path: Uri.parse(location).path.replaceAll(RegExp(r'/+$'), ''));
    _job = job;
    var pages = 0;
    try {
      for (var busy = 0; !_cancelled;) {
        final HttpClientResponse response;
        try {
          response = await (await _http.getUrl(job.replace(path: '${job.path}/NextDocument'))).close();
        } on IOException catch (e) {
          throw EsclException(_unreachable(e));
        }
        if (response.statusCode == HttpStatus.ok) {
          final bytes = await _bytes(response);
          if (_cancelled) break;
          pages++;
          busy = 0;
          yield bytes;
          // A flatbed holds one sheet. Asking it again makes some models scan the glass a second time.
          if (settings.source == EsclSource.platen) break;
        } else if (response.statusCode == HttpStatus.serviceUnavailable && busy < 30) {
          // Warming up, or still moving paper.
          await response.drain<void>();
          busy++;
          await Future<void>.delayed(retryDelay);
        } else {
          await response.drain<void>();
          // 404 or 410: no more pages. Anything else with no page at all is a failure worth explaining.
          if (pages == 0) throw EsclException(await _refusal(response.statusCode, settings));
          break;
        }
      }
    } finally {
      // Tells the scanner to let go of the job (and stop feeding, after a cancel). It may already be gone.
      _job = null;
      try {
        await (await (await _http.deleteUrl(job)).close()).drain<void>();
      } on IOException {
        // Nothing to do: the job ends by itself on the scanner.
      }
    }
  }

  /// Stops a scan in progress. The stream from [scan] ends after the page in transfer.
  void cancel() => _cancelled = true;

  bool get isScanning => _job != null;

  void close() => _http.close(force: true);

  static String requestXml(EsclSettings settings, EsclInput input) {
    final paper = settings.paper;
    final width = paper == EsclPaper.max ? input.maxWidth : paper.width.clamp(1, input.maxWidth);
    final height = paper == EsclPaper.max ? input.maxHeight : paper.height.clamp(1, input.maxHeight);
    // Paper lies centered in most feeders and at the corner of a flatbed.
    final x = settings.source == EsclSource.platen ? 0 : (input.maxWidth - width) ~/ 2;
    return '<?xml version="1.0" encoding="UTF-8"?>\n'
        '<scan:ScanSettings xmlns:scan="http://schemas.hp.com/imaging/escl/2011/05/03" '
        'xmlns:pwg="http://www.pwg.org/schemas/2010/12/sm">'
        '<pwg:Version>2.0</pwg:Version>'
        '<pwg:ScanRegions><pwg:ScanRegion>'
        '<pwg:ContentRegionUnits>escl:ThreeHundredthsOfInches</pwg:ContentRegionUnits>'
        '<pwg:XOffset>$x</pwg:XOffset><pwg:YOffset>0</pwg:YOffset>'
        '<pwg:Width>$width</pwg:Width><pwg:Height>$height</pwg:Height>'
        '</pwg:ScanRegion></pwg:ScanRegions>'
        '<pwg:InputSource>${settings.source.wire}</pwg:InputSource>'
        '${settings.source == EsclSource.platen ? '' : '<scan:Duplex>${settings.source == EsclSource.duplex}</scan:Duplex>'}'
        '<scan:ColorMode>${settings.color.wire}</scan:ColorMode>'
        '<scan:XResolution>${settings.resolution}</scan:XResolution>'
        '<scan:YResolution>${settings.resolution}</scan:YResolution>'
        '<pwg:DocumentFormat>image/jpeg</pwg:DocumentFormat>'
        '<scan:DocumentFormatExt>image/jpeg</scan:DocumentFormatExt>'
        '</scan:ScanSettings>';
  }

  /// Why the scanner said no, in plain words: its own status explains most refusals.
  Future<String> _refusal(int statusCode, EsclSettings settings) async {
    try {
      final status = _parse(await _getText(_at('ScannerStatus'))).rootElement;
      final adf = _text(status, 'AdfState') ?? '';
      if (settings.source != EsclSource.platen) {
        if (adf.contains('Empty')) return 'The feeder is empty. Load paper and scan again.';
        if (adf.contains('Jam')) return 'Paper is jammed in the feeder.';
        if (adf.contains('Open')) return 'The feeder cover is open.';
        if (adf.contains('Mispick')) return 'The feeder could not pick up the paper.';
      }
      if (_text(status, 'State') == 'Processing') return 'The scanner is busy with another job.';
    } on EsclException {
      // The status could not be read either; fall through to the general message.
    } on XmlException {
      // Same.
    }
    return statusCode == HttpStatus.conflict || statusCode == HttpStatus.badRequest
        ? 'The scanner did not accept these settings. Try another resolution, color or paper size.'
        : 'The scanner refused to scan (answer $statusCode).';
  }

  Future<String> _getText(Uri uri) async {
    try {
      final response = await (await _http.getUrl(uri)).close();
      if (response.statusCode != HttpStatus.ok) {
        await response.drain<void>();
        throw EsclException('The scanner answered ${response.statusCode} for ${uri.path}. Is this a scanner?');
      }
      return utf8.decode(await _bytes(response), allowMalformed: true);
    } on IOException catch (e) {
      throw EsclException(_unreachable(e));
    }
  }

  String _unreachable(IOException error) => error is HandshakeException
      ? 'A secure connection to ${device.base.host} could not be set up.'
      : 'Could not reach the scanner at ${device.base.host}. Is it on, and on the same Wi-Fi as this phone?';

  static Future<Uint8List> _bytes(HttpClientResponse response) async {
    final builder = BytesBuilder(copy: false);
    await response.forEach(builder.add);
    return builder.takeBytes();
  }

  static XmlDocument _parse(String text) {
    try {
      return XmlDocument.parse(text);
    } on XmlException {
      throw const EsclException('The answer was not what a scanner sends. Check the address.');
    }
  }

  // Scanners differ in the namespace prefixes they use, so elements are matched by their local name.
  static Iterable<XmlElement> _all(XmlElement root, String name) => root.descendantElements.where((e) => e.name.local == name);
  static XmlElement? _first(XmlElement root, String name) => _all(root, name).firstOrNull;
  static String? _text(XmlElement root, String name) => _first(root, name)?.innerText.trim();
}
