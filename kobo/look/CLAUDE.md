# kobo/look

KOReader look for a Kobo Libra Colour (1264×1680): Swiss Grid library (Project: Title),
Spread reading status bar, minimal sleep screen. See README.md for the file layout.

Paths below are relative to this folder (`kobo/look`). The Nix flake is at the top of the repo.

## Workflow

- Tools come from the Nix flake at the top of the repo. Run things via `nix develop --command …`;
  `emulator/run.sh` and `scripts/deploy.sh` re-enter the shell themselves. Add new tools to that
  `flake.nix`, don't install them ad hoc. Docker is the only host dependency (emulator).
- Check every UI change in the emulator before it goes on the device:
  `./emulator/run.sh` (use `BACKUP=$PWD/backups/<dir>` to start from a specific device backup;
  the latest is `backups/2026-10-29-after-swiss`). Look at the PNGs in `emulator/out/`.
  To capture a new screen, add a step to `emulator/driver/2-zz-emulator-driver.lua`.
- Deploy: Kobo mounted at `/Volumes/KOBOeReader`, then `./scripts/deploy.sh`
  (`--settings` also re-applies `scripts/apply_settings.py` and backs up the device settings
  first). Eject with `diskutil eject /Volumes/KOBOeReader` afterwards.
- KOReader screenshots taken on the device land in `.adds/koreader/screenshots/`; the device
  log is `.adds/koreader/crash.log` (look for `Applying patch` / `Patching failed`).
- README screenshots: `DEMO=1 ./emulator/run.sh` (public-domain demo library, generated covers,
  seeded reading history), then `python scripts/frame_screens.py emulator/out docs/screens`.
  Public images must only ever come from demo mode.
- Never commit `backups/` or `design/covers/`: personal settings, reading history, book covers.

## Versions

KOReader v2026.07.1 + Project: Title v3.8.3 (pinned in `emulator/run.sh`). Project: Title
refuses to load on any other KOReader version: update both together, and re-test the patches,
since they hook Project: Title internals (`mosaicmenu`, `titlebar`, `ptutil`).

A Kobo firmware update removes KFMon and NickelMenu (KOReader stops launching); reinstall
their `KoboRoot.tgz` into `.kobo/`.

## Writing patches

- Patches are KOReader user patches (`patches/2-*.lua`, run after UIManager is ready).
  Syntax-check with `luajit -bl file.lua`; `tests/test_spread.lua` unit-tests the status line.
- `userpatch.registerPatchPluginFunc("projecttitle", fn)` runs `fn` every time a book is
  opened or closed, while Project: Title's modules stay loaded. Guard any wrapping of their
  functions with a flag on the patched table, or wrappers stack (this caused repeated headings).
- Module-local values (e.g. Project: Title's shared `progress_widget`) are reached with
  `userpatch.getUpValue` / `replaceUpValue` on a function that uses them.
- `VerticalGroup:getSize()` caches the layout: call `resetLayout()` after adding children.
- Fonts: `Font:getFace()` takes paths relative to `koreader/fonts` (e.g.
  `intertight/InterTight-Bold.ttf`); sizes are scaled by screen width (×~2.1 here).
- The status bar's chapter marks only draw on the "thick" progress style.
- KOReader's book-status sleep screen falls back to the KOReader logo outside a book;
  `2-sleep-screen.lua` works around it with a snapshot saved on `ReaderUI.onClose`.
- `fonts/` holds static instances built from Google Fonts variable fonts with fontTools
  (named so the reading font shows up as plain "Literata").
