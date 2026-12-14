# Deckle: notes for coding agents

Two apps in one repository. Design decisions and open items are in `tasks.md`.

## desktop/ (C#, .NET 10, Avalonia)

- The .NET 10 SDK on the development host is per-user in `~/.dotnet`; the scripts find it.
- Test: `desktop/scripts/test.sh` (about 2 minutes; enables SANE's virtual scanner). Expect 9 skipped opt-in tests.
- Build all platforms: `desktop/scripts/publish.sh`.

## mobile/ (Flutter, Dart + C)

- Test the app: `cd mobile && flutter analyze && flutter test`.
- Test the page finder: `cd mobile/packages/scan_engine && flutter analyze && flutter test` (builds the C code for
  the host; needs clang or gcc).
- Build: `cd mobile && flutter build apk --debug` (first build takes several minutes).
- Widget tests that touch files, the engine or the network must do so inside `tester.runAsync`; see `until` in
  `mobile/test/screens_test.dart`.
- The Android emulator crashes at start on the development host, so nothing can be run on a device there.
- `rg` is not installed on the development host; use `grep`.

## Both

- New dependencies: pick versions at least a week old.
- Text for users is plain and short; errors say what to do next.
