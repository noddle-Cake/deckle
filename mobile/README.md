# Deckle for phones

Scan documents with the phone's camera or from a scanner on the Wi-Fi, and share them as a PDF. Android and iOS,
one Flutter codebase. See the top-level `README.md` for what it does and `tasks.md` (Phase 14) for how it works and
what is still unverified.

```bash
flutter test                                   # storage, export, network scanner (fake scanner), screens
(cd packages/scan_engine && flutter test)      # the page finder, on drawn scenes
flutter run                                    # on a connected phone
flutter build apk                              # Android; `flutter build ipa` on a Mac for iOS
```

- `packages/scan_engine`: the page finder and tracker, in C, with its Dart API.
- `lib/screens`: Home (the pages), Camera, Page, Crop, Scanner.
- `lib/escl`: the network scanner protocol (eSCL/AirScan) and discovery.
- `lib/model`, `lib/services`: pages on disk, rendering, export, when to auto-capture.
