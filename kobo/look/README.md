<h1 align="center">kobo-reader</h1>

<p align="center">
  What happens when you plug a Kobo into a laptop and hand it to Claude Code.
</p>

<p align="center">
  <img src="docs/screens/library.png" width="31%" alt="Library: a 4 by 3 grid of book covers under a bold Books heading, each cover with a progress strip along its bottom edge">
  &nbsp;
  <img src="docs/screens/reading.png" width="31%" alt="Reading page from Walden with a one-line status bar: page 1 of 33 in the chapter, 34 minutes left, 178 words per minute, and the time">
  &nbsp;
  <img src="docs/screens/sleep.png" width="31%" alt="Sleep screen: Walden's cover beside a large 32 percent, the title, book and chapter progress bars, and days, time read and pages read">
</p>

<p align="center">
  <b>Library</b> &nbsp;·&nbsp; <b>Reading</b> &nbsp;·&nbsp; <b>Sleep screen</b>
</p>

---

## The experiment

A Kobo Libra Colour running [KOReader](https://github.com/koreader/koreader) had stopped launching it.
The whole fix and redesign happened in one Claude Code session, with the e-reader mounted over USB:

1. **Diagnosis.** A firmware update had wiped the launchers (KFMon and NickelMenu). Claude Code
   read the device's logs and settings, reinstalled both, and switched off preview firmware updates.
2. **Updates.** KOReader and the [Project: Title](https://github.com/joshuacant/ProjectTitle)
   library plugin were updated together, since the plugin only loads on the exact KOReader version it targets.
3. **Design.** It mocked up library and reading-screen options as a web page. The picks were a
   *Swiss Grid* library and a *Spread* status bar; the sleep screen came later.
4. **Build.** Three KOReader user patches (Lua), two fonts and the settings to go with them.
5. **Seeing its own work.** To check the UI without the device, it built a headless KOReader
   emulator in Docker that renders at the Kobo's 1264×1680 and takes screenshots. Bugs reported
   from photos of the real screen (stacked headings, misaligned progress bars, a sleep screen that
   only worked inside a book) were reproduced, fixed and re-checked there before going back on the Kobo.

The screenshots above come from that emulator, with a demo library of public-domain books.

## What's here

| Path | What |
|---|---|
| `patches/2-swiss-grid.lua` | Library: Inter Tight fonts, bold folder heading with sort order and count, progress strip along the bottom of each cover, covers aligned per row |
| `patches/2-spread-statusbar.lua` | Reader: `(12/31)` · `8 min left · 248 wpm` · `10:42` status line |
| `patches/2-sleep-screen.lua` | Sleep screen: cover, progress, chapter, reading stats, message; also works from the library |
| `fonts/` | Inter Tight and Literata static instances (OFL), built by `scripts/build_fonts.py` |
| `scripts/apply_settings.py` | KOReader and Project: Title settings this look expects |
| `scripts/deploy.sh` | Copy patches and fonts to a mounted Kobo (`--settings` applies settings too) |
| `emulator/run.sh` | Headless KOReader at 1264×1680; screenshots go to `emulator/out/` |
| `tests/test_spread.lua` | LuaJIT unit test for the status line layout |
| `design/kobo-look-book.html` | The design options page |

## Use it

You need a Kobo with KOReader **v2026.07.1** and Project: Title **v3.8.3** installed (other
versions may not match the patches). Tools come from the Nix flake at the top of the repo; the emulator also needs Docker.
Paths here are relative to `kobo/look`.

```sh
nix develop                      # luajit, python with fontTools/Pillow, sqlite, gh
./scripts/deploy.sh --settings   # Kobo mounted at /Volumes/KOBOeReader
```

To undo a part, delete its file from `.adds/koreader/patches/` on the Kobo.

### Emulator

```sh
DEMO=1 ./emulator/run.sh                                   # demo library, README screenshots
BACKUP=$PWD/backups/<device-backup> ./emulator/run.sh      # your own settings and covers
python scripts/frame_screens.py emulator/out docs/screens  # frame screenshots for this README
```

It downloads KOReader's Linux build and Project: Title, assembles a copy with this repo's
patches, fonts and settings, and drives it through a scripted session
(`emulator/driver/2-zz-emulator-driver.lua`): open a book, jump to a chapter, sleep, return to
the library.

## Credits

[KOReader](https://github.com/koreader/koreader) (AGPL-3.0) ·
[Project: Title](https://github.com/joshuacant/ProjectTitle) ·
[Inter Tight](https://github.com/googlefonts/inter-tight) and
[Literata](https://github.com/googlefonts/literata) (SIL Open Font License) ·
*Walden* by Henry David Thoreau (public domain).
