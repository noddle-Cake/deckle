# scan_engine

Deckle's page finder for phone cameras. C (`src/scan_engine.c`, API in `src/scan_engine.h`), built by
`hook/build.dart` for every platform Flutter targets, called from Dart in `lib/`.

- **Live frames** (`LiveTracker`): finds the sheet, follows it from frame to frame, says how long it has been
  held still and whether the view changed since the last picture.
- **Still pictures** (`detectPage`, `renderPage`): places the corners on the photo, flattens the page, evens out
  the lighting, writes a JPEG.

`flutter test` builds the C code for this computer and runs it on drawn scenes; no phone needed.

`src/third_party/stb_image_write.h` is the public-domain JPEG writer from github.com/nothings/stb, commit
`aeb69073d7570a481245a665dc17726d68827062` (v1.16), unchanged.
