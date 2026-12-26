# Bridge 1.0.0 · Unsigned Developer Preview 2

**Apple silicon · macOS 14+ · Build 6 · Direct app capture requires macOS 14.2+**

Bridge can now mix individual applications without installing virtual audio devices. Start with the portable app to try it. The optional drivers provide system-wide playback and virtual microphone endpoints.

## New in this preview

Core (3 inputs, 2 buses), Plus (5 inputs, 5 buses) and Pro (8 inputs, 8 buses) share one engine. Existing layout preferences, scenes and shortcut banks retain their original storage keys.

- Route an app to Main or a free hardware strip. Browser audio is grouped across tabs and profiles. Bridge can update a process tap in place when a helper changes.
- Control gains, mute inputs or outputs and start or stop the mixer from the menu bar.
- Enable device recovery to restart a stalled Main clock. A dedicated Bluetooth A1 can switch between playback and call profiles without reopening the entire mixer.
- Retry after restoring microphone access. Direct capture and microphone permissions are separate. Unsigned updates may require a new grant and relaunch.
- Reduce idle work with event-driven source discovery and shared metering. Quiet audio can take a shorter path through the true-peak limiter while keeping the same delay and gain history.

## Mixer showcase

[Core](Docs/Showcase/Core.png) · [Plus](Docs/Showcase/Plus.png) · [Pro](Docs/Showcase/Pro.png)

## Try a browser route

Play unprotected audio, select Core and choose the browser on Main. Select headphones on A1 and enable A on Main. Start quietly and allow system audio recording. Selecting a source clears sends. Stop Bridge to restore normal playback.

## Pick a download

| File | Contents |
| --- | --- |
| `Bridge-Setup.zip` | Mixer installer, optional system-wide drivers and standalone uninstaller |
| `Bridge-Mac.zip` | Portable mixer with direct app capture on macOS 14.2+ |
| `SHA256.txt` | Checksums for both Mac downloads |
| Source code (zip or tar.gz) | Complete corresponding source from the release tag |

The installer has no Developer ID signature. Executables are ad hoc signed. Apple has not notarized this preview and macOS may block it. Keep system protections enabled. Check the download against a trusted copy of the checksum list, for example with `shasum -a 256 Bridge-Setup.zip`. See PREVIEW.md for setup and removal.

## Installation and updates

Quit earlier builds and start at low volume. For first-time virtual routing, install the devices and restart. If your Bridge devices already work, deselect them for a mixer-only update. Existing device identifiers and preference storage are retained. Keep Uninstall Bridge.app for removal. The default removes only the mixer. Removing drivers requires selecting them and typing `REMOVE`. Removing drivers affects all users and requires a restart.

## Test results and limitations

- Chrome and Safari routed independently in local macOS 26 tests. Shared WebKit helpers, protected content and other OS versions can behave differently.
- A generated tone returned about 1.4 seconds after forced device shutdown and about 1.8 seconds under load in an isolated test. Actual recovery varies. Bluetooth profile changes can interrupt sound.
- The latest continuous stress run completed 607,500 blocks at 48 kHz and 256 frames without a missed deadline. Earlier runs recorded occasional elapsed-time misses. Test your own configuration before relying on it for live work.
- Earlier builds passed setup and removal in a clean macOS VM. On an existing Apple silicon Mac running macOS 26, we tested a mixer-only upgrade from DP1, full removal with existing drivers, mixer-only removal and reinstallation. Mixer-only removal preserved all eight installed drivers and saved settings. After restarting, the installed mixer launched and all eight existing devices appeared at 48 kHz. All six revision 6 drivers loaded after an upgrade and restart. Two 20-second Core Audio probes at 256 frames had no render deadline misses. The local VBAN return path recorded six receive underruns. A separate DP2 engine probe exchanged audio with Voicemeeter on Windows in both directions. Receive underruns occurred on the test network even at higher buffer settings. Fresh DP2 installs and earlier macOS versions remain unverified.
- Intel Macs are unsupported. Use unencrypted VBAN audio and MIDI only on trusted networks.

## Feedback and license

For a routing bug, describe the expected signal path and what you heard. For a dropout, include your Mac chip, macOS, layout, sample rate, buffer, reserve, duration and packet counters. Remove personal audio, IP addresses and device IDs. Send security reports privately to **bridge-security@hamzamemon.me**. Start with a brief summary and omit sensitive details.

Original Bridge work is licensed under GNU GPL version 3 only (`GPL-3.0-only`). See LICENSE and NOTICE.md. The modified drivers derive from BlackHole by Existential Audio. Bridge is independent of VB-Audio and Existential Audio.
