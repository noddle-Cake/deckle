import 'package:flutter/material.dart';

import '../escl/discovery.dart';
import '../escl/escl_client.dart';
import '../escl/escl_models.dart';
import '../model/document_store.dart';
import '../model/settings.dart';

/// Scan from a scanner on the network: pick one, pick the options, press Scan.
class ScannerScreen extends StatefulWidget {
  const ScannerScreen({super.key, required this.store, required this.settings});

  final DocumentStore store;
  final Settings settings;

  @override
  State<ScannerScreen> createState() => _ScannerScreenState();
}

class _ScannerScreenState extends State<ScannerScreen> {
  final _discovery = ScannerDiscovery();
  EsclClient? _client;
  EsclCapabilities? _caps;
  bool _connecting = false, _scanning = false;
  String? _problem;
  int _received = 0;

  EsclSource _source = EsclSource.platen;
  EsclColor _color = EsclColor.color;
  int _resolution = 300;
  EsclPaper _paper = EsclPaper.max;

  @override
  void initState() {
    super.initState();
    _discovery.start();
  }

  @override
  void dispose() {
    _client?.cancel();
    _client?.close();
    _discovery.dispose();
    super.dispose();
  }

  Future<void> _connect(EsclDevice device) async {
    _client?.close();
    final client = EsclClient(device);
    setState(() {
      _client = client;
      _caps = null;
      _problem = null;
      _connecting = true;
    });
    try {
      final caps = await client.capabilities();
      if (!mounted || _client != client) return;
      setState(() {
        _caps = caps;
        _source = caps.inputs.containsKey(_source) ? _source : caps.inputs.keys.first;
        _fit();
      });
    } on EsclException catch (e) {
      if (mounted && _client == client) setState(() => _problem = e.message);
    } finally {
      if (mounted && _client == client) setState(() => _connecting = false);
    }
  }

  /// Keeps color and resolution to what the chosen paper source offers.
  void _fit() {
    final input = _caps!.inputs[_source]!;
    if (!input.colors.contains(_color)) _color = input.colors.first;
    if (!input.resolutions.contains(_resolution)) _resolution = EsclCapabilities.preferredResolution(input.resolutions);
  }

  Future<void> _scan() async {
    final client = _client!, input = _caps!.inputs[_source]!;
    setState(() {
      _scanning = true;
      _problem = null;
      _received = 0;
    });
    final settings = EsclSettings(source: _source, color: _color, resolution: _resolution, paper: _paper);
    try {
      await for (final jpeg in client.scan(settings, input)) {
        await widget.store.addScan(jpeg, dpi: _resolution);
        if (mounted) setState(() => _received++);
      }
    } on EsclException catch (e) {
      if (mounted) setState(() => _problem = e.message);
    } catch (e) {
      if (mounted) setState(() => _problem = 'The scanner sent a page that could not be read.');
    } finally {
      if (mounted) setState(() => _scanning = false);
    }
  }

  Future<void> _addByAddress() async {
    final controller = TextEditingController();
    final device = await showDialog<EsclDevice>(
      context: context,
      builder: (context) {
        String? error;
        return StatefulBuilder(builder: (context, setDialogState) {
          void submit() {
            final device = EsclDevice.fromInput(controller.text);
            if (device == null) {
              setDialogState(() => error = 'Enter an address such as 192.168.1.20');
            } else {
              Navigator.pop(context, device);
            }
          }

          return AlertDialog(
            title: const Text('Add a scanner'),
            content: TextField(
              controller: controller,
              autofocus: true,
              keyboardType: TextInputType.url,
              autocorrect: false,
              decoration: InputDecoration(
                  labelText: 'Address',
                  hintText: '192.168.1.20',
                  helperText: 'The scanner\'s IP address, from its network settings',
                  helperMaxLines: 2,
                  errorText: error),
              onSubmitted: (_) => submit(),
            ),
            actions: [
              TextButton(onPressed: () => Navigator.pop(context), child: const Text('Cancel')),
              FilledButton(onPressed: submit, child: const Text('Add')),
            ],
          );
        });
      },
    );
    if (device == null) return;
    if (!widget.settings.scanners.contains(device)) await widget.settings.update((s) => s.scanners = [...s.scanners, device]);
    await _connect(device);
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Scaffold(
      appBar: AppBar(title: const Text('Scanner')),
      body: ListenableBuilder(
        listenable: Listenable.merge([_discovery, widget.settings]),
        builder: (context, _) {
          final found = _discovery.devices;
          final saved = [for (final d in widget.settings.scanners) if (!found.contains(d)) d];
          return ListView(padding: const EdgeInsets.only(bottom: 24), children: [
            _Heading('On your network', trailing: const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2))),
            if (found.isEmpty && saved.isEmpty)
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
                child: Text(
                    _discovery.error ??
                        'Looking for scanners. The scanner must be on, and on the same Wi-Fi as this phone.',
                    style: theme.textTheme.bodyMedium?.copyWith(color: theme.colorScheme.onSurfaceVariant)),
              ),
            for (final device in [...found, ...saved])
              ListTile(
                leading: const Icon(Icons.scanner),
                title: Text(device.name),
                subtitle: Text(device.base.host),
                selected: _client?.device == device,
                enabled: !_scanning,
                trailing: device.manual
                    ? IconButton(
                        tooltip: 'Forget this scanner',
                        icon: const Icon(Icons.close),
                        onPressed: _scanning
                            ? null
                            : () => widget.settings.update((s) => s.scanners = [for (final d in s.scanners) if (d != device) d]))
                    : null,
                onTap: () => _connect(device),
              ),
            ListTile(
                leading: const Icon(Icons.add), title: const Text('Add by address'), enabled: !_scanning, onTap: _addByAddress),
            if (_connecting) const Padding(padding: EdgeInsets.all(24), child: Center(child: CircularProgressIndicator())),
            if (_problem != null)
              Padding(
                padding: const EdgeInsets.all(16),
                child: Material(
                  color: theme.colorScheme.errorContainer,
                  borderRadius: BorderRadius.circular(12),
                  child: Padding(
                    padding: const EdgeInsets.all(16),
                    child: Text(_problem!, style: TextStyle(color: theme.colorScheme.onErrorContainer)),
                  ),
                ),
              ),
            if (_caps case final caps?) ..._options(caps),
          ]);
        },
      ),
    );
  }

  List<Widget> _options(EsclCapabilities caps) {
    final input = caps.inputs[_source]!;
    Widget choice<T>(String label, T value, List<(T, String)> items, void Function(T) onChanged) => Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
          child: DropdownButtonFormField<T>(
            initialValue: value,
            key: ValueKey('$label/$value/${items.length}'),
            decoration: InputDecoration(labelText: label, border: const OutlineInputBorder()),
            items: [for (final (v, text) in items) DropdownMenuItem(value: v, child: Text(text))],
            onChanged: _scanning ? null : (v) => setState(() => onChanged(v as T)),
          ),
        );
    return [
      _Heading(caps.model),
      choice('Paper source', _source, [for (final s in caps.inputs.keys) (s, s.label)], (v) {
        _source = v;
        _fit();
      }),
      choice('Color', _color, [for (final c in input.colors) (c, c.label)], (v) => _color = v),
      choice('Resolution', _resolution, [for (final r in input.resolutions) (r, '$r dpi')], (v) => _resolution = v),
      choice('Paper size', _paper, [for (final p in EsclPaper.values) (p, p.label)], (v) => _paper = v),
      Padding(
        padding: const EdgeInsets.fromLTRB(16, 16, 16, 0),
        child: _scanning
            ? Row(children: [
                const SizedBox(width: 24, height: 24, child: CircularProgressIndicator(strokeWidth: 3)),
                const SizedBox(width: 16),
                Expanded(child: Text(_received == 0 ? 'Scanning' : 'Scanning. Pages so far: $_received')),
                OutlinedButton(onPressed: () => _client?.cancel(), child: const Text('Stop')),
              ])
            : FilledButton.icon(
                style: FilledButton.styleFrom(minimumSize: const Size.fromHeight(52)),
                icon: const Icon(Icons.document_scanner),
                label: Text(_received == 0 ? 'Scan' : 'Scan more'),
                onPressed: _scan),
      ),
      if (!_scanning && _received > 0)
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 0),
          child: Row(children: [
            Expanded(child: Text(_received == 1 ? '1 page added to the document.' : '$_received pages added to the document.')),
            TextButton(onPressed: () => Navigator.of(context).pop(), child: const Text('Done')),
          ]),
        ),
    ];
  }
}

class _Heading extends StatelessWidget {
  const _Heading(this.text, {this.trailing});

  final String text;
  final Widget? trailing;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 20, 16, 4),
      child: Row(children: [
        Expanded(child: Text(text, style: theme.textTheme.titleSmall?.copyWith(color: theme.colorScheme.primary))),
        ?trailing,
      ]),
    );
  }
}
