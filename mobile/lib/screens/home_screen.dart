import 'dart:io';

import 'package:flutter/material.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:share_plus/share_plus.dart';

import '../model/document_store.dart';
import '../model/scan_page.dart';
import '../model/settings.dart';
import '../services/capture_gate.dart';
import '../services/exporter.dart';
import 'camera_screen.dart';
import 'page_screen.dart';
import 'scanner_screen.dart';

enum _ShareAs { pdf, jpeg }

/// The document: its pages in order, and the two ways to add more.
class HomeScreen extends StatefulWidget {
  const HomeScreen({super.key, required this.store, required this.settings});

  final DocumentStore store;
  final Settings settings;

  @override
  State<HomeScreen> createState() => _HomeScreenState();
}

class _HomeScreenState extends State<HomeScreen> {
  bool _sharing = false;

  DocumentStore get _store => widget.store;

  void _open(Widget screen) => Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => screen));

  Future<void> _share(_ShareAs format, Rect? origin) async {
    setState(() => _sharing = true);
    try {
      // Written fresh into the cache each time; the system clears that folder when it needs room.
      final folder = Directory(p.join((await getTemporaryDirectory()).path, 'share'));
      if (await folder.exists()) await folder.delete(recursive: true);
      final files = format == _ShareAs.pdf
          ? [await const Exporter().writePdf(_store, folder)]
          : await const Exporter().writeJpegs(_store, folder);
      await SharePlus.instance.share(ShareParams(
        files: [for (final file in files) XFile(file.path, mimeType: format == _ShareAs.pdf ? 'application/pdf' : 'image/jpeg')],
        sharePositionOrigin: origin,
      ));
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('The document could not be prepared for sharing.')));
      }
    } finally {
      if (mounted) setState(() => _sharing = false);
    }
  }

  Future<void> _clear() async {
    final count = _store.pages.length;
    final sure = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(count == 1 ? 'Delete the page?' : 'Delete all $count pages?'),
        content: const Text('This starts a new, empty document. Pages you have not shared are lost.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(context, true), child: const Text('Delete')),
        ],
      ),
    );
    if (sure == true) await _store.clear();
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: _store,
      builder: (context, _) {
        final pages = _store.pages;
        return Scaffold(
          appBar: AppBar(
            title: Text(pages.isEmpty ? 'Deckle' : pages.length == 1 ? '1 page' : '${pages.length} pages'),
            actions: [
              if (pages.isNotEmpty) ...[
                if (_sharing)
                  const Padding(
                      padding: EdgeInsets.all(14), child: SizedBox(width: 20, height: 20, child: CircularProgressIndicator(strokeWidth: 3)))
                else
                  Builder(builder: (context) {
                    return PopupMenuButton<_ShareAs>(
                      tooltip: 'Share',
                      icon: const Icon(Icons.ios_share),
                      onSelected: (format) {
                        // Tablets anchor the share sheet to the button.
                        final box = context.findRenderObject() as RenderBox?;
                        _share(format, box == null ? null : box.localToGlobal(Offset.zero) & box.size);
                      },
                      itemBuilder: (_) => [
                        const PopupMenuItem(value: _ShareAs.pdf, child: Text('Share as PDF')),
                        PopupMenuItem(value: _ShareAs.jpeg, child: Text(pages.length == 1 ? 'Share as picture' : 'Share as pictures')),
                      ],
                    );
                  }),
                IconButton(tooltip: 'Delete all pages', icon: const Icon(Icons.delete_outline), onPressed: _clear),
              ],
            ],
          ),
          body: pages.isEmpty
              ? const _Empty()
              : ReorderableListView.builder(
                  padding: const EdgeInsets.only(bottom: 96),
                  itemCount: pages.length,
                  onReorderItem: _store.move,
                  itemBuilder: (context, index) {
                    final page = pages[index];
                    return _PageTile(
                      key: ValueKey(page.id),
                      store: _store,
                      page: page,
                      number: index + 1,
                      onTap: () => _open(PageScreen(store: _store, pageId: page.id)),
                    );
                  },
                ),
          floatingActionButtonLocation: FloatingActionButtonLocation.centerFloat,
          floatingActionButton: Row(mainAxisSize: MainAxisSize.min, children: [
            FloatingActionButton.extended(
              heroTag: 'camera',
              icon: const Icon(Icons.photo_camera),
              label: const Text('Camera'),
              onPressed: () => _open(CameraScreen(store: _store, settings: widget.settings)),
            ),
            const SizedBox(width: 12),
            FloatingActionButton.extended(
              heroTag: 'scanner',
              backgroundColor: Theme.of(context).colorScheme.secondaryContainer,
              foregroundColor: Theme.of(context).colorScheme.onSecondaryContainer,
              icon: const Icon(Icons.scanner),
              label: const Text('Scanner'),
              onPressed: () => _open(ScannerScreen(store: _store, settings: widget.settings)),
            ),
          ]),
        );
      },
    );
  }
}

class _Empty extends StatelessWidget {
  const _Empty();

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Center(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(32, 0, 32, 96),
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          Icon(Icons.description_outlined, size: 72, color: theme.colorScheme.primary),
          const SizedBox(height: 16),
          Text('No pages yet', style: theme.textTheme.headlineSmall),
          const SizedBox(height: 8),
          Text(
            'Scan paper with the camera, or use a scanner on your Wi-Fi. Pages collect here, ready to share as one PDF.',
            textAlign: TextAlign.center,
            style: theme.textTheme.bodyLarge,
          ),
        ]),
      ),
    );
  }
}

class _PageTile extends StatelessWidget {
  const _PageTile({super.key, required this.store, required this.page, required this.number, required this.onTap});

  final DocumentStore store;
  final ScanPage page;
  final int number;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return InkWell(
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 8, 4, 8),
        child: Row(children: [
          Container(
            width: 72,
            height: 96,
            decoration: BoxDecoration(border: Border.all(color: theme.colorScheme.outlineVariant), color: theme.colorScheme.surfaceContainerHighest),
            child: Image.file(store.outputOf(page), fit: BoxFit.contain, cacheHeight: 288),
          ),
          const SizedBox(width: 16),
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text('Page $number', style: theme.textTheme.titleMedium),
              Text(
                page.fromScanner ? 'Scanner, ${page.dpi} dpi' : 'Camera, ${filterLabel(page.filter).toLowerCase()}',
                style: theme.textTheme.bodyMedium?.copyWith(color: theme.colorScheme.onSurfaceVariant),
              ),
            ]),
          ),
          ReorderableDragStartListener(
            index: number - 1,
            child: const Padding(padding: EdgeInsets.all(12), child: Icon(Icons.drag_handle, semanticLabel: 'Move page')),
          ),
        ]),
      ),
    );
  }
}
