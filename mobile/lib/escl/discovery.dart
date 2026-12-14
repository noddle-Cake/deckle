import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:nsd/nsd.dart' as nsd;

import 'escl_models.dart';

/// Finds eSCL scanners announced on the local network (mDNS/Bonjour), through the phone's own service discovery.
class ScannerDiscovery extends ChangeNotifier {
  final Map<String, EsclDevice> _found = {};
  final List<nsd.Discovery> _running = [];
  String? _error;

  static const _unavailable = 'Searching the network is not possible right now. Add the scanner by its address.';

  /// Plain HTTP entries first: a scanner announced both ways is listed once, without the certificate question.
  List<EsclDevice> get devices {
    final byName = <String, EsclDevice>{};
    for (final device in _found.values) {
      final existing = byName[device.name];
      if (existing == null || (existing.base.isScheme('https') && device.base.isScheme('http'))) byName[device.name] = device;
    }
    return byName.values.toList()..sort((a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase()));
  }

  /// Why searching is not possible (no Wi-Fi permission, no network), or null.
  String? get error => _error;

  Future<void> start() async {
    if (_running.isNotEmpty) return;
    _error = null;
    for (final type in const ['_uscan._tcp', '_uscans._tcp']) {
      try {
        final discovery = await nsd.startDiscovery(type, ipLookupType: nsd.IpLookupType.v4);
        discovery.addServiceListener((service, status) => _changed(type, service, status));
        _running.add(discovery);
      } on nsd.NsdError {
        // No Wi-Fi, no permission, or a system without service discovery.
        _error = _unavailable;
      } on Exception {
        _error = _unavailable;
      }
    }
    notifyListeners();
  }

  Future<void> stop() async {
    final running = [..._running];
    _running.clear();
    for (final discovery in running) {
      try {
        await nsd.stopDiscovery(discovery);
      } on nsd.NsdError {
        // Already stopped by the system.
      } on Exception {
        // Same.
      }
    }
  }

  void _changed(String type, nsd.Service service, nsd.ServiceStatus status) {
    final key = '$type/${service.name}';
    if (status == nsd.ServiceStatus.lost) {
      if (_found.remove(key) != null) notifyListeners();
      return;
    }
    final device = deviceFrom(type, service);
    if (device != null) {
      _found[key] = device;
      notifyListeners();
    }
  }

  /// The device a discovered service describes, or null while it has no address yet.
  @visibleForTesting
  static EsclDevice? deviceFrom(String type, nsd.Service service) {
    final address = service.addresses?.firstOrNull?.address ?? service.host, port = service.port;
    if (address == null || address.isEmpty || port == null) return null;
    String? txt(String key) {
      final value = service.txt?[key];
      return value == null ? null : utf8.decode(value, allowMalformed: true);
    }

    // "rs" is the path the scanner serves eSCL under; "ty" its model name.
    final root = (txt('rs') ?? 'eSCL').replaceAll(RegExp(r'^/+|/+$'), '');
    return EsclDevice(
      name: txt('ty') ?? service.name ?? address,
      base: Uri(scheme: type == '_uscans._tcp' ? 'https' : 'http', host: address.replaceAll(RegExp(r'\.$'), ''), port: port, path: '/${root.isEmpty ? 'eSCL' : root}'),
    );
  }

  @override
  void dispose() {
    stop();
    super.dispose();
  }
}
