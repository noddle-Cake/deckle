import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:deckle_mobile/escl/discovery.dart';
import 'package:deckle_mobile/escl/escl_client.dart';
import 'package:deckle_mobile/escl/escl_models.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nsd/nsd.dart' as nsd;
import 'package:xml/xml.dart';

const _capabilities = '''<?xml version="1.0" encoding="UTF-8"?>
<scan:ScannerCapabilities xmlns:scan="http://schemas.hp.com/imaging/escl/2011/05/03" xmlns:pwg="http://www.pwg.org/schemas/2010/12/sm">
  <pwg:Version>2.63</pwg:Version>
  <pwg:MakeAndModel>Fake OfficeJet 9000</pwg:MakeAndModel>
  <scan:Platen><scan:PlatenInputCaps>
    <scan:MinWidth>16</scan:MinWidth><scan:MaxWidth>2550</scan:MaxWidth>
    <scan:MinHeight>16</scan:MinHeight><scan:MaxHeight>3508</scan:MaxHeight>
    <scan:SettingProfiles><scan:SettingProfile>
      <scan:ColorModes><scan:ColorMode>BlackAndWhite1</scan:ColorMode><scan:ColorMode>Grayscale8</scan:ColorMode><scan:ColorMode>RGB24</scan:ColorMode></scan:ColorModes>
      <scan:DocumentFormats><pwg:DocumentFormat>application/pdf</pwg:DocumentFormat><pwg:DocumentFormat>image/jpeg</pwg:DocumentFormat></scan:DocumentFormats>
      <scan:SupportedResolutions><scan:DiscreteResolutions>
        <scan:DiscreteResolution><scan:XResolution>600</scan:XResolution><scan:YResolution>600</scan:YResolution></scan:DiscreteResolution>
        <scan:DiscreteResolution><scan:XResolution>75</scan:XResolution><scan:YResolution>75</scan:YResolution></scan:DiscreteResolution>
        <scan:DiscreteResolution><scan:XResolution>300</scan:XResolution><scan:YResolution>300</scan:YResolution></scan:DiscreteResolution>
      </scan:DiscreteResolutions></scan:SupportedResolutions>
    </scan:SettingProfile></scan:SettingProfiles>
  </scan:PlatenInputCaps></scan:Platen>
  <scan:Adf>
    <scan:AdfSimplexInputCaps>
      <scan:MaxWidth>2550</scan:MaxWidth><scan:MaxHeight>4200</scan:MaxHeight>
      <scan:SettingProfiles><scan:SettingProfile>
        <scan:ColorModes><scan:ColorMode>Grayscale8</scan:ColorMode></scan:ColorModes>
        <scan:DocumentFormats><scan:DocumentFormatExt>image/jpeg</scan:DocumentFormatExt></scan:DocumentFormats>
        <scan:SupportedResolutions><scan:XResolutionRange><scan:Min>100</scan:Min><scan:Max>300</scan:Max></scan:XResolutionRange></scan:SupportedResolutions>
      </scan:SettingProfile></scan:SettingProfiles>
    </scan:AdfSimplexInputCaps>
    <scan:AdfDuplexInputCaps>
      <scan:MaxWidth>2550</scan:MaxWidth><scan:MaxHeight>4200</scan:MaxHeight>
      <scan:SettingProfiles><scan:SettingProfile>
        <scan:ColorModes><scan:ColorMode>BlackAndWhite1</scan:ColorMode></scan:ColorModes>
        <scan:DocumentFormats><pwg:DocumentFormat>image/jpeg</pwg:DocumentFormat></scan:DocumentFormats>
        <scan:SupportedResolutions><scan:DiscreteResolutions><scan:DiscreteResolution><scan:XResolution>300</scan:XResolution></scan:DiscreteResolution></scan:DiscreteResolutions></scan:SupportedResolutions>
      </scan:SettingProfile></scan:SettingProfiles>
    </scan:AdfDuplexInputCaps>
  </scan:Adf>
</scan:ScannerCapabilities>''';

/// A scanner that speaks just enough eSCL, and writes down what it was asked.
class FakeScanner {
  late HttpServer server;
  final log = <String>[];
  String? lastRequest;
  int pagesLoaded = 1, busyAnswers = 0, createStatus = 201;
  String adfState = 'ScannerAdfLoaded', state = 'Idle';
  String location = 'http://localhost/eSCL/ScanJobs/7/';

  Uint8List page(int n) => Uint8List.fromList([0xFF, 0xD8, n, 0xFF, 0xD9]);

  Future<EsclDevice> start() async {
    server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    var delivered = 0;
    server.listen((request) async {
      final path = request.uri.path;
      log.add('${request.method} $path');
      final response = request.response;
      if (path == '/eSCL/ScannerCapabilities') {
        response.write(_capabilities);
      } else if (path == '/eSCL/ScannerStatus') {
        response.write('<scan:ScannerStatus xmlns:scan="s" xmlns:pwg="p"><pwg:State>$state</pwg:State>'
            '<scan:AdfState>$adfState</scan:AdfState></scan:ScannerStatus>');
      } else if (request.method == 'POST' && path == '/eSCL/ScanJobs') {
        lastRequest = await utf8.decodeStream(request);
        delivered = 0;
        response.statusCode = createStatus;
        if (createStatus == 201) response.headers.set('Location', location);
      } else if (path == '/eSCL/ScanJobs/7/NextDocument') {
        if (busyAnswers > 0) {
          busyAnswers--;
          response.statusCode = 503;
        } else if (delivered < pagesLoaded) {
          response.headers.contentType = ContentType('image', 'jpeg');
          response.add(page(++delivered));
        } else {
          response.statusCode = 404;
        }
      } else if (request.method == 'DELETE' && path == '/eSCL/ScanJobs/7') {
        response.statusCode = 200;
      } else {
        response.statusCode = 404;
      }
      await response.close();
    });
    return EsclDevice(name: 'Fake', base: Uri.parse('http://127.0.0.1:${server.port}/eSCL'));
  }
}

void main() {
  late FakeScanner scanner;
  late EsclClient client;
  late EsclCapabilities caps;

  setUp(() async {
    scanner = FakeScanner();
    client = EsclClient(await scanner.start(), retryDelay: const Duration(milliseconds: 5));
    caps = await client.capabilities();
    scanner.log.clear();
  });
  tearDown(() async {
    client.close();
    await scanner.server.close(force: true);
  });

  test('reads what each paper source can do', () {
    expect(caps.model, 'Fake OfficeJet 9000');
    final platen = caps.inputs[EsclSource.platen]!;
    expect((platen.maxWidth, platen.maxHeight), (2550, 3508));
    expect(platen.colors, [EsclColor.color, EsclColor.gray]);
    expect(platen.resolutions, [75, 300, 600]);
    expect(platen.formats, {'application/pdf', 'image/jpeg'});
    final feeder = caps.inputs[EsclSource.feeder]!;
    expect(feeder.colors, [EsclColor.gray]);
    expect(feeder.resolutions, [100, 150, 200, 300]); // from a range
    // The duplex unit only does black and white, which is not offered: the source is left out.
    expect(caps.inputs.containsKey(EsclSource.duplex), isFalse);
    expect(EsclCapabilities.preferredResolution(platen.resolutions), 300);
    expect(EsclCapabilities.preferredResolution([100, 200, 600]), 200);
  });

  test('flatbed: one page, asked for once, job released; the address in the answer is not trusted', () async {
    scanner.pagesLoaded = 5;
    final settings = const EsclSettings(source: EsclSource.platen, color: EsclColor.color, resolution: 300, paper: EsclPaper.a4);
    final pages = await client.scan(settings, caps.inputs[EsclSource.platen]!).toList();
    expect(pages, [scanner.page(1)]);
    expect(scanner.log, ['POST /eSCL/ScanJobs', 'GET /eSCL/ScanJobs/7/NextDocument', 'DELETE /eSCL/ScanJobs/7']);
    final sent = XmlDocument.parse(scanner.lastRequest!).rootElement;
    String value(String name) => sent.descendantElements.firstWhere((e) => e.name.local == name).innerText;
    expect(value('InputSource'), 'Platen');
    expect(value('ColorMode'), 'RGB24');
    expect((value('XResolution'), value('YResolution')), ('300', '300'));
    expect((value('XOffset'), value('Width'), value('Height')), ('0', '2480', '3508'));
    expect(value('DocumentFormat'), 'image/jpeg');
    expect(sent.descendantElements.any((e) => e.name.local == 'Duplex'), isFalse);
  });

  test('feeder: every page until it is empty, waiting while the scanner is busy; paper is centered', () async {
    scanner
      ..pagesLoaded = 3
      ..busyAnswers = 2;
    final settings = const EsclSettings(source: EsclSource.feeder, color: EsclColor.gray, resolution: 200, paper: EsclPaper.a5);
    final pages = await client.scan(settings, caps.inputs[EsclSource.feeder]!).toList();
    expect(pages, [scanner.page(1), scanner.page(2), scanner.page(3)]);
    expect(scanner.log.where((l) => l.endsWith('NextDocument')).length, 6); // 2 busy, 3 pages, 1 "no more"
    expect(scanner.log.last, 'DELETE /eSCL/ScanJobs/7');
    expect(scanner.lastRequest, contains('<scan:Duplex>false</scan:Duplex>'));
    expect(scanner.lastRequest, contains('<pwg:XOffset>401</pwg:XOffset>'));
    expect(scanner.lastRequest, contains('<pwg:Width>1748</pwg:Width>'));
  });

  test('the whole area is requested when no paper size is chosen, and sizes never exceed it', () {
    final input = caps.inputs[EsclSource.platen]!;
    String xml(EsclPaper paper) => EsclClient.requestXml(
        EsclSettings(source: EsclSource.platen, color: EsclColor.gray, resolution: 75, paper: paper), input);
    expect(xml(EsclPaper.max), contains('<pwg:Width>2550</pwg:Width><pwg:Height>3508</pwg:Height>'));
    expect(xml(EsclPaper.legal), contains('<pwg:Width>2550</pwg:Width><pwg:Height>3508</pwg:Height>'));
  });

  test('cancel ends the scan after the current page and releases the job', () async {
    scanner.pagesLoaded = 50;
    final settings = const EsclSettings(source: EsclSource.feeder, color: EsclColor.gray, resolution: 200);
    final pages = <Uint8List>[];
    await for (final page in client.scan(settings, caps.inputs[EsclSource.feeder]!)) {
      pages.add(page);
      if (pages.length == 2) client.cancel();
    }
    expect(pages.length, 2);
    expect(scanner.log.last, 'DELETE /eSCL/ScanJobs/7');
    expect(client.isScanning, isFalse);
  });

  group('says what is wrong in plain words:', () {
    const feeder = EsclSettings(source: EsclSource.feeder, color: EsclColor.gray, resolution: 200);
    Future<String> failure(EsclSettings settings) async {
      try {
        await client.scan(settings, caps.inputs[settings.source]!).toList();
        fail('The scan should have failed');
      } on EsclException catch (e) {
        return e.message;
      }
    }

    test('empty feeder (job refused)', () async {
      scanner
        ..createStatus = 409
        ..adfState = 'ScannerAdfEmpty';
      expect(await failure(feeder), 'The feeder is empty. Load paper and scan again.');
    });

    test('empty feeder (job accepted, no page comes)', () async {
      scanner
        ..pagesLoaded = 0
        ..adfState = 'ScannerAdfEmpty';
      expect(await failure(feeder), 'The feeder is empty. Load paper and scan again.');
      expect(scanner.log, contains('DELETE /eSCL/ScanJobs/7'));
    });

    test('paper jam, busy scanner, refused settings', () async {
      scanner
        ..createStatus = 503
        ..adfState = 'ScannerAdfJam';
      expect(await failure(feeder), 'Paper is jammed in the feeder.');
      scanner
        ..adfState = 'ScannerAdfLoaded'
        ..state = 'Processing';
      expect(await failure(feeder), 'The scanner is busy with another job.');
      scanner
        ..state = 'Idle'
        ..createStatus = 409;
      expect(await failure(feeder), startsWith('The scanner did not accept these settings.'));
    });

    test('scanner that is off', () async {
      await scanner.server.close(force: true);
      expect(await failure(feeder), startsWith('Could not reach the scanner at 127.0.0.1.'));
      await expectLater(client.capabilities(), throwsA(isA<EsclException>()));
    });

    test('an address that is not a scanner', () async {
      final other = EsclClient(EsclDevice(name: 'x', base: Uri.parse('http://127.0.0.1:${scanner.server.port}/other')));
      addTearDown(other.close);
      await expectLater(
          other.capabilities(), throwsA(isA<EsclException>().having((e) => e.message, 'message', contains('Is this a scanner?'))));
    });
  });

  test('addresses typed by hand', () {
    Uri? base(String input) => EsclDevice.fromInput(input)?.base;
    expect(base('192.168.1.20'), Uri.parse('http://192.168.1.20/eSCL'));
    expect(base(' printer.local:8080 '), Uri.parse('http://printer.local:8080/eSCL'));
    expect(base('https://10.0.0.5/scan/eSCL/'), Uri.parse('https://10.0.0.5/scan/eSCL'));
    expect(base('http://10.0.0.5:631/'), Uri.parse('http://10.0.0.5:631/eSCL'));
    expect(base(''), isNull);
    expect(base('my scanner'), isNull);
    expect(base('ftp://10.0.0.5'), isNull);
    final device = EsclDevice.fromInput('10.0.0.5')!;
    expect(EsclDevice.fromJson(jsonDecode(jsonEncode(device.toJson()))), device);
    expect(device.manual, isTrue);
  });

  test('a scanner found on the network becomes an address', () {
    Uint8List bytes(String s) => Uint8List.fromList(utf8.encode(s));
    final service = nsd.Service(
        name: 'HP OfficeJet [ABC123]',
        type: '_uscan._tcp',
        host: 'HPABC123.local.',
        port: 8080,
        addresses: [InternetAddress('192.168.1.20')],
        txt: {'ty': bytes('HP OfficeJet 9010'), 'rs': bytes('/eSCL/')});
    final device = ScannerDiscovery.deviceFrom('_uscan._tcp', service)!;
    expect(device.name, 'HP OfficeJet 9010');
    expect(device.base, Uri.parse('http://192.168.1.20:8080/eSCL'));
    // Secure announcement, no address list, no TXT record: the host name and the usual path.
    final secure = ScannerDiscovery.deviceFrom('_uscans._tcp', const nsd.Service(name: 'Canon', host: 'canon.local.', port: 443))!;
    expect(secure.base, Uri.parse('https://canon.local:443/eSCL'));
    expect(secure.name, 'Canon');
    expect(ScannerDiscovery.deviceFrom('_uscan._tcp', const nsd.Service(name: 'Unresolved')), isNull);
  });
}
