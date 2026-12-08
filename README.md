# reading

A self-hosted system for learning from books. You read and highlight on a Kobo. When you put it to sleep, the highlights travel to a home server, which turns them into pages in your Obsidian vault. Each page is a workbook: your own words about a chapter, with that chapter's highlights folded beneath.

```text
Books       phone → Archive → Library → Shelf on the Kobo
Highlights  Kobo → server database → pages → Obsidian Sync → phone and laptop
```

Each flow goes one way. The Kobo cannot change the Library, and the server never writes highlights back to the Kobo.

The point is learning, and the claim behind the design is that learning comes from wrestling with the material in your own words. Capture, sync and page layout exist to make that easier. `AGENTS.md` says more, and `CONTEXT.md` defines the words used here.

## What is in the repo

| Folder | What it holds |
|---|---|
| `kobo/plugin/` | The Sleep sync plugin for KOReader: runs Syncthing when the Kobo is put to sleep, until both sides confirm they match |
| `kobo/look/` | KOReader's look on a Kobo Libra Colour: library grid, reading status bar, sleep screen, with an emulator to check changes |
| `nixbox/` | The server side as a NixOS module: the books pipeline (Archive, Calibre-Web, Library), the Kobo's shares, and the Export, the program that turns highlights into pages |
| `docs/adr/` | Decisions that would otherwise look odd, and why they were made |

Each folder has its own README or notes with the details.

## A page

```text
# Title
Author · 12 highlights · last read 7 Dec 2026

## Chapter
(your words about this chapter: never changed by a rebuild)
▸ 11 highlights · pages 15 to 19        folded; rebuilt at every sync
```

- A highlight's colour on the Kobo sets its kind. Orange is a question and green is something to act on; both are collected at the top of the page.
- A highlight made after you wrote a chapter up is marked new, and that chapter's box opens.
- A page you changed in the last five minutes is left alone until you stop.

## Using the server side

The server side is a NixOS module. A host that already runs Syncthing imports it and supplies what is particular to that machine:

```nix
# flake.nix
inputs.reading.url = "github:jjmachan/reading";

# in the host's configuration
imports = [ inputs.reading.nixosModules.default ];
services.reading = {
  enable = true;
  user = "alice";
  group = "media";
  booksDir = "/srv/media/books";
  kobo.deviceId = "XXXXXXX-…";   # the Kobo's Syncthing device ID
  openFirewall = true;           # the Kobo syncs over the local network
  # Optional: the books side too (Calibre-Web in a container, the phone's share)
  library = { enable = true; uid = 1000; gid = 100; phone.deviceId = "XXXXXXX-…"; };
};
```

`nixbox/module.nix` and `nixbox/library.nix` document every option and the one-time setup of Obsidian's sync client. That client is not open source, so the host must allow unfree packages.

## Working on it

```sh
nix develop        # luajit, python, syncthing, sqlite, just
just test          # the Export, the look's status line, the plugin's sync engine
nix flake check    # the first two, in a sandbox
just               # the other recipes: install the plugin, deploy the look, run the emulator
```

## Licence and credits

AGPL-3.0, see `LICENSE`.

- The plugin began as [arthurrump/syncthing.koplugin](https://github.com/arthurrump/syncthing.koplugin) and borrows Kobo fixes from [KOSyncthing+](https://github.com/d0nizam/kosyncthing_plus.koplugin), both AGPL-3.0.
- The look builds on [KOReader](https://github.com/koreader/koreader) and [Project: Title](https://github.com/joshuacant/ProjectTitle).
- The fonts in `kobo/look/fonts/`, Inter Tight and Literata, are under the SIL Open Font License; each folder carries its `OFL.txt`.
