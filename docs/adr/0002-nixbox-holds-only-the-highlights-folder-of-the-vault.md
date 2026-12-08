---
status: accepted
---

# The nixbox holds only the Highlights folder of the Obsidian vault

The Export writes pages into the Obsidian vault, and the vault syncs through Obsidian Sync. The nixbox joins that sync with Obsidian's own headless client, and it is set to hold only the `Highlights` folder: every other top folder of the vault is on the client's exclude list. The client syncs both ways and has no push-only mode, so whatever the nixbox holds, a bug in our code on the nixbox can change or delete on every device. Keeping the rest of the vault off the nixbox limits that damage to pages the nixbox can rebuild.

Decided 2026-12-07 against `obsidian-headless` 0.0.14 (open beta).

## Considered Options

**Hold the whole vault on the nixbox.** Rejected. It needs no list to maintain, and later tools on the nixbox could read the notes. But the vault holds years of journal and notes that exist nowhere else in editable form, and the code that writes into it is new.

**Carry pages through the Mac with Syncthing.** Rejected. Nothing moves while the Mac is off, and Obsidian advises against running a second sync tool on a folder that Obsidian Sync manages.

## Consequences

- The client can only exclude folders by name; it has no "include only" setting. A new top folder in the vault reaches the nixbox until it is added to the list.
- The exclude list takes folders only, so the loose notes at the top of the vault do reach the nixbox. Its copy of the vault is readable by jjmachan alone (mode 0700).
- The vault is end-to-end encrypted, so the nixbox stores both the Obsidian login token and the means to decrypt the vault. The exclude list limits what is written to its disk, not what it could fetch.
- The client is proprietary and in beta. If it breaks, pages stop reaching the vault until it is fixed; the highlights themselves stay safe in the nixbox's database.
