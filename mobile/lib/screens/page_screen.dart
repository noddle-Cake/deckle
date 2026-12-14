import 'package:flutter/material.dart';
import 'package:scan_engine/scan_engine.dart';

import '../model/document_store.dart';
import '../model/scan_page.dart';
import '../services/capture_gate.dart';
import 'crop_screen.dart';

/// One page, large, with the things that can be changed about it.
class PageScreen extends StatefulWidget {
  const PageScreen({super.key, required this.store, required this.pageId});

  final DocumentStore store;
  final String pageId;

  @override
  State<PageScreen> createState() => _PageScreenState();
}

class _PageScreenState extends State<PageScreen> {
  bool _busy = false;

  Future<void> _change(Future<void> Function() change) async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      await change();
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('The page could not be changed.')));
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final store = widget.store;
    return ListenableBuilder(
      listenable: store,
      builder: (context, _) {
        final index = store.pages.indexWhere((e) => e.id == widget.pageId);
        if (index < 0) return const Scaffold(body: SizedBox.shrink()); // just deleted; the screen is closing
        final ScanPage page = store.pages[index];
        return Scaffold(
          appBar: AppBar(
            title: Text('Page ${index + 1} of ${store.pages.length}'),
            bottom: _busy ? const PreferredSize(preferredSize: Size.fromHeight(4), child: LinearProgressIndicator()) : null,
          ),
          body: InteractiveViewer(
            maxScale: 6,
            child: Center(child: Image.file(store.outputOf(page), key: ValueKey(page.outputFile), fit: BoxFit.contain)),
          ),
          bottomNavigationBar: BottomAppBar(
            child: Row(mainAxisAlignment: MainAxisAlignment.spaceAround, children: [
              IconButton(
                tooltip: 'Set the corners',
                icon: const Icon(Icons.crop),
                onPressed: _busy
                    ? null
                    : () => Navigator.of(context)
                        .push(MaterialPageRoute<void>(builder: (_) => CropScreen(store: store, page: page))),
              ),
              IconButton(
                tooltip: 'Turn right',
                icon: const Icon(Icons.rotate_right),
                onPressed: _busy ? null : () => _change(() => store.edit(page, quarterTurns: page.quarterTurns + 1)),
              ),
              PopupMenuButton<PageFilter>(
                tooltip: 'Filter',
                enabled: !_busy,
                icon: const Icon(Icons.auto_fix_high),
                initialValue: page.filter,
                onSelected: (filter) => _change(() => store.edit(page, filter: filter)),
                itemBuilder: (_) => [
                  for (final filter in PageFilter.values) PopupMenuItem(value: filter, child: Text(filterLabel(filter))),
                ],
              ),
              IconButton(
                tooltip: 'Delete page',
                icon: const Icon(Icons.delete_outline),
                onPressed: _busy
                    ? null
                    : () async {
                        final navigator = Navigator.of(context);
                        await store.remove(page);
                        navigator.pop();
                      },
              ),
            ]),
          ),
        );
      },
    );
  }
}
