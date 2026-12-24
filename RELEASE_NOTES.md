# Bridge 1.0.0 · Unsigned Developer Preview 1

**Apple silicon · macOS 14 or later · Build 5 · `v1.0.0-preview`**

**[Download Bridge for Mac](https://github.com/HamzaMemon-G/Bridge/releases/download/v1.0.0-preview/Bridge-Setup.zip)**

Bridge is an open-source macOS mixer for hardware inputs, application audio and VBAN network streams. This preview includes three mixer layouts, audio processing, recording and automation.

## What to try

- Switch between Standard, Banana and Potato while stopped. Each layout remembers its routing.
- Separate app playback from a microphone return with six optional virtual devices.
- Shape a mix with EQ, dynamics and Audio Units. Test scene recall, shortcut banks, MIDI control and multitrack recording.

## Pick a download

| File | Contents |
| --- | --- |
| `Bridge-Setup.zip` | Mixer installer, optional system-wide drivers and standalone uninstaller |
| `Bridge-Mac.zip` | Portable mixer for exploring the UI or using existing devices |
| `SHA256.txt` | Checksums for both Mac downloads |
| Source code (zip or tar.gz) | Complete corresponding source from the release tag |

The installer has no Developer ID signature. Executables are ad hoc signed. Apple has not notarized this preview and macOS may block it. Keep system protections enabled. Check the download against a trusted copy of the checksum list, for example with `shasum -a 256 Bridge-Setup.zip`. See PREVIEW.md for setup and removal.

## Installation and updates

Quit earlier builds and start at low volume. For first-time virtual routing, install the devices and restart. If your Bridge devices already work, deselect them for a mixer-only update. Existing device identifiers and preference storage are retained. Keep Uninstall Bridge.app for removal. Removing drivers affects all users and requires a restart.

## Test results and limitations

- In two short local Potato tests at 48 kHz and 256 frames, 7,805 Main callbacks completed without overruns or added playback reserve. The peak render time was 0.133 ms. The tests used localhost and did not measure end-to-end latency over a home network.
- Other offline runs have shown intermittent scheduling stalls. Test your own devices and plug-ins before relying on the mixer for live work.
- On macOS 26.6.2, a clean Apple silicon VM passed installation, update, launch and full removal with earlier test builds. Core Audio recognized all six devices after restart and none after removal. The versioned preview has only been tested offline. Earlier macOS versions and a fresh physical Mac remain untested.
- Intel Macs are unsupported. Voicemeeter feature parity is incomplete. Use unencrypted VBAN audio and MIDI only on trusted networks.

## Feedback and license

For a routing bug, describe the expected signal path and what you heard. For a dropout, include your Mac chip, macOS, layout, sample rate, buffer, reserve, duration and packet counters. Remove personal audio, IP addresses and device IDs. Send security reports privately to **bridge-security@hamzamemon.me**. Start with a brief summary and omit sensitive details.

Original Bridge work is licensed under GNU GPL version 3 only (`GPL-3.0-only`). See LICENSE and NOTICE.md. The modified drivers derive from BlackHole by Existential Audio. Bridge is independent of VB-Audio and Existential Audio.
