# Sleep sync: a Syncthing plugin for KOReader

Keeps a Kobo in step with a home server through [Syncthing](https://syncthing.net):

- **Books come down** from the server into the Shelf, a folder on the Kobo.
- **Highlights go up** from KOReader to the server.

Each direction is one-way. The Kobo cannot change the server's books, and the server never writes highlights back.

This is a fork of [arthurrump/syncthing.koplugin](https://github.com/arthurrump/syncthing.koplugin), which starts and stops Syncthing from a menu. This fork runs Syncthing only for the length of a sync and stops it again once both sides confirm they match.

## Status

- **Working:** "Sync now" from the menu, and a sync each time the Kobo is put to sleep (KOReader v2026.07.1, Kobo Libra Colour, Syncthing v2.0.10 on the Kobo and v2.1.7 on the server).
- **Not built yet:** a line on the sleep screen with the last result.

## Sync at sleep

Switched on with **Sync when the Kobo goes to sleep** in the menu. `sleepsync_sleep.lua` does this when the device is put to sleep:

1. If the last sync succeeded under an hour ago, and no book is open or was opened since, it does nothing.
2. Otherwise it takes KOReader's scheduled sleep off the timer, brings Wi-Fi up the quiet way KOReader itself uses after waking (up to 30 seconds), and runs a sync (up to 5 minutes).
3. It turns Wi-Fi off, puts KOReader's "Wi-Fi was on" memory back, and reschedules the real sleep 2 seconds later.

Waking the device stops the sync at once. A watchdog lets the device sleep whatever happens.

KOReader has no official way for a plugin to delay sleep. Unscheduling `Device.suspend` is what KOReader does itself on wake, but it is an internal, so a KOReader update can break this. On a Kobo with a MediaTek chip, such as the Libra Colour, KOReader never truly sleeps while charging, so test off the charger.

A sleep-time sync with little to transfer took 12 seconds on a Libra Colour: 5 to get on Wi-Fi and 7 for the sync.

## How a sync runs

`sleepsync_engine.lua` is a small state machine driven by a timer:

1. Start Syncthing and wait for its local API.
2. Make Syncthing's folders match `sleepsync_config.lua`: create any that are missing, and drop any that are not listed (their files are left alone).
3. Scan the folders this device sends, so new highlights are known before anything is compared.
4. Wait for the server to connect.
5. Wait until every folder is settled in both directions: this device needs nothing more, and the server reports it holds everything this device has.
6. Stop Syncthing and append one line to the sync log.

Step 5 is the reason this plugin exists. A sync is not "done" when the Kobo has finished downloading; it is done when the server confirms it received the highlights.

## Files

| File | What it holds |
|---|---|
| `main.lua` | The menu, messages and Wi-Fi handling |
| `sleepsync_engine.lua` | One sync run, start to stop |
| `sleepsync_sleep.lua` | Running a sync when the device is put to sleep |
| `sleepsync_config.lua` | The folders this device syncs |
| `sleepsync_api.lua` | A small client for Syncthing's local REST API |
| `sleepsync_daemon.lua` | Starting and stopping the Syncthing program |
| `sleepsync_log.lua` | One JSON line per sync |
| `install-to-kobo.sh` | Copies the plugin to a Kobo plugged in over USB |
| `test/` | Runs the engine against two local Syncthing instances |

## Setup

The plugin expects three things on the Kobo already:

1. **The Syncthing program** at `plugins/syncthing.koplugin/syncthing` (the 32-bit ARM build for most e-readers). It is not in this repository, and the plugin never updates it.
2. **Syncthing's own settings** in `settings/syncthing/`, with the server paired as a device. The plugin reads the server from there; no device ID or address lives in this repository.
3. **The server sharing three folders** with these IDs: `kobo-library` (send-only on the server), `kobo-highlights` and `kobo-log` (receive-only on the server).

Then install and use it:

```sh
./install-to-kobo.sh            # with the Kobo plugged in over USB
```

In KOReader, open the network section of the top menu and choose **Sleep sync**:

- **Sync now** runs a sync.
- **Keep highlights in one central place** switches KOReader's "Book metadata location" to the content-matched folder that this plugin sends to the server.
- **Use the Shelf as the home folder** points KOReader's file browser at the Shelf.

## The sync log

Each run appends one JSON line to `settings/sleepsync/sync.log`, which is itself synced to the server:

```json
{"ts":"2026-12-07T16:06:30","trigger":"manual","result":"ok","wifi_s":8.2,"daemon_s":0.6,"scan_s":2.9,"connect_s":12.3,"sync_s":173.4,"stop_s":0.5,"total_s":186.5,"sent_bytes":5954607,"recv_bytes":1077959871}
```

The line is written after Syncthing has stopped, so it reaches the server with the next sync.

## Tests

The engine runs outside KOReader against two real Syncthing instances, one playing the Kobo and one the server:

```sh
just test                      # from the top of the repo, with the other tests
nix develop --command ./test/engine-test.sh   # this one alone, from this folder
```

It covers a first sync that also drops a stale share, a sync with nothing to do, changes in both directions, a cancelled sync, a resumed sync, the server switching to a flat folder, and the server being off. The sleep-time flow runs with a pretend device around it: a normal sync, the skip, waking mid-sync, no Wi-Fi, Wi-Fi dropping out, and the server being off. It needs `syncthing`, `luajit`, `curl` and `perl`, and about 100 MB of free disk.

The menu code in `main.lua`, and the real hold-back of sleep and Wi-Fi start in `sleepsync_sleep.lua`, only run inside KOReader and are not covered.

## Things learned the hard way

- **One connection, not several.** With default settings Syncthing opens a second connection to the server a few seconds in, and that makes shutdown wait a full 10 seconds. The engine sets `numConnections` to 1 for the server.
- **Kobo storage is FAT.** Folders are created with `ignorePerms` on and a 2-second timestamp window.
- **Loopback.** Kobo does not bind 127.0.0.1 by default; the plugin does it before starting Syncthing.
- **A deleted book can come back.** The Shelf is receive-only, so deleting a book on the Kobo is a local change. If the server's copy of that book later changes, Syncthing brings it back.

## Licence

AGPL-3.0, as the original plugin. Parts of the approach are taken from [KOSyncthing+](https://github.com/d0nizam/kosyncthing_plus.koplugin), also AGPL-3.0.
