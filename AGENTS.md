# reading

jjmachan's system for learning from books. It spans a Kobo e-reader running KOReader, a home server (the nixbox), and an Obsidian vault.

## Objective

Maximise what jjmachan learns from what they read.

They learn by **wrestling** with the material: writing about it in their own words, questioning it, and connecting it to what they already think. The wrestling happens in Obsidian. Highlights are its raw material.

So the system has two jobs, in this order:

1. Put every highlight in Obsidian with no effort from the reader.
2. Make wrestling in Obsidian easier and more likely.

Judge every feature by one question: does it lead to more wrestling, or better wrestling? Capture, sync and page format are means to that.

## How to design here

Work in this order, every time:

1. **Start from what helps learning.** Recalling from memory and coming back after a gap rate highest. Explaining in your own words and asking "why?" rate next. Highlighting and rereading rate low by themselves ([Dunlosky et al. 2013](https://doi.org/10.1177/1529100612453266)).
2. **Look at what the tools already do.** KOReader on the Kobo, Obsidian and its plugins. A feature that exists beats one we build.
3. **Fit it to how jjmachan reads.** Look at their real highlights and notes before proposing anything. The numbers are in the nixbox's highlights database and the vault's old `Readwise/` pages.
4. **Shape the experience** so the helpful act is the easy one at the moment it matters.
5. **Propose, then wait for use.** Offer an idea for jjmachan to try while reading. What they reach for decides what gets built.

## The reader

- **The loop:** read and highlight on the Kobo → put it to sleep → open Obsidian → today's highlights are there → revise and write.
- **Typing on the Kobo is slow**, because the screen is e-ink. jjmachan typed notes readily when they read on an Android phone and rarely does on the Kobo. Capture on the Kobo should need a tap or a colour, and writing belongs in Obsidian.
- **Readwise came before this.** Its old pages sit in the vault's `Readwise/` folder and are due to be converted.
- **jjmachan is learning Nix.** Explain each nixbox change as a lesson before applying it.
- **Commit and push when jjmachan asks**, and confirm a plan before building it.

## Now (2026-12-07)

jjmachan is reading a trial book with the loop. Pages are **workbooks**: under each chapter there is a space for the reader's own words, and beneath it a folded box of that chapter's highlights.

- Boxes and headings come from the Kobo and are rebuilt at every sync.
- Text between a `%% yours: <chapter> %%` line and the next `%% end %%` line is the reader's. The program that builds pages reads it back and writes it out unchanged. Treat that promise as the one thing that must hold: run its tests before changing it.
- A highlight's colour on the Kobo sets its kind: orange is a question, green is something to act on, any other colour is a plain highlight.

Still open, to settle from use: what each colour should mean, special notes, a daily review, and publishing.

Designs: https://claude.ai/artifact/E4zz7Wu395hadTiVibdcoe. Ideas offered for the trial: https://claude.ai/artifact/KagfKBSqLtPXFHxcG4x1Mx

## Where things are

| What | Where |
|---|---|
| The Sleep sync plugin for KOReader | `kobo/plugin/` (its README covers how a sync runs and its tests) |
| The Kobo's look, emulator, deploy script | `kobo/look/` (its `CLAUDE.md` covers the workflow and the pitfalls) |
| The server side: NixOS module and the Export | `nixbox/` (`module.nix` for the Kobo and Obsidian side, `library.nix` for Archive → Library, `highlights-ingest.py` and its tests) |
| The glossary | `CONTEXT.md` |
| Decision records | `docs/adr/` |

Use the glossary's words (Highlight, Note, Source, Page, Shelf, Library, Archive, Sleep sync, Export) in code, docs and conversation. Read the decision records before changing how the Kobo syncs or how much of the vault the nixbox holds.

Run `just test` before and after a change. The Export's tests guard the promise about the reader's text.

What is particular to jjmachan's machines stays out of this repo: the nixbox switches the module on from `~/workspace/personal/nixos-config` (`hosts/nixbox/media/reading.nix`), which holds the paths and the Kobo's device ID. A change to `nixbox/` reaches the nixbox in two steps: commit and push here, then `just update reading` and switch there. That repo also keeps Syncthing itself, the tunnel that publishes Calibre-Web, and the secret file.
