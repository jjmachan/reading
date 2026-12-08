---
status: accepted
---

# A small KOReader plugin of our own for sleep sync, not a fork of KOSyncthing+

Sleep sync needs a plugin on the Kobo that runs Syncthing while the device is going to sleep. We write a small one of our own, in the existing `jjmachan/syncthing.koplugin` repository, and copy only the Kobo-specific fixes from KOSyncthing+ (d0nizam/kosyncthing_plus.koplugin). The parts we would keep from KOSyncthing+ are a small share of it, and the parts sleep sync needs most have to be written either way.

Decided 2026-12-07 after reading KOSyncthing+ at v1.2.6 (commit `769f5b2`) against KOReader v2026.03.

## Considered Options

**Fork KOSyncthing+ and add a sleep trigger.** Rejected. It was the first choice, on the belief that its Quick Sync already syncs until both sides match. The code read showed otherwise:

- Its "done" check only looks at what the Kobo still needs to pull. It never checks that a peer is connected or has received the Kobo's changes. Sending highlights up is the direction this project cares about most.
- Nothing in it holds back KOReader's suspend. Its wakelock calls `Device.powerd:preventSuspend`, which does not exist in KOReader v2026.03.
- Its autostart modes, periodic sync and restart-on-resume each react to the Suspend, Resume and NetworkConnected events that a sleep-time sync causes, so all three would have to be worked around.
- It is about 12,300 lines of Lua; starting and stopping Syncthing, the REST client and the launcher are about 1,500.
- Open issue #13: the explicit folder scan times out after 1.5 s and the sync stops after about 3 s on a folder of a few hundred files. The Library has 254 books.
- It rewrites Syncthing's options on every start, always downloads the newest Syncthing 2.x with no checksum, and its self-updater pulls from upstream, which would overwrite a fork.

**Keep the old fork as it was.** Not an option on its own: it is identical to arthurrump's 2023 original, a start/stop switch with no REST client and no event hooks.

## Consequences

- The plugin must stay AGPL-3.0, because it copies code from KOSyncthing+ and builds on arthurrump's plugin, both AGPL-3.0.
- There is no pairing wizard, conflict screen or status menu. Syncthing's configuration on the Kobo is written by hand once, and the Syncthing binary is pinned.
- Kobo quirks that KOSyncthing+ already handles are ours to carry: bringing up the loopback interface, shipping a CA bundle, the FAT settings (`ignorePerms`, `modTimeWindowS=2`), and checking the binary's architecture.
- Holding back suspend uses KOReader internals (unscheduling and rescheduling `Device.suspend`), which a KOReader update can break. This is true of either option.
