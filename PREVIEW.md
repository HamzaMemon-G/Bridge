# Bridge 1.0.0 · Unsigned Developer Preview 2

Bridge mixes Mac audio and exchanges VBAN streams with a compatible peer.
This preview targets Apple silicon on macOS 14 or later. Testing so far has
been on macOS 26. Intel Macs and other platforms are outside this build.

## Before you install

The installer has no Developer ID signature. The app, uninstaller and six
virtual drivers use local ad hoc signatures. Apple has not notarized this
preview. macOS may block it. If you cannot verify its origin, stop. Keep
system protections enabled. See [Apple's app security guide](https://support.apple.com/en-us/102445).

Choose one download to start.

- **Source code (zip)** contains the source, build scripts and tests. To review
  and build locally, extract it, open Terminal in the extracted folder and run
  `bash Scripts/build.sh` with Xcode, Python 3 and stable Rust installed.
- **Bridge-Mac.zip** contains the mixer alone. On macOS 14.2 or later, capture individual apps without
  installing system-wide drivers. The virtual microphone and playback devices
  need compatible drivers already installed.
- **Bridge-Setup.zip** includes Bridge.pkg and Uninstall Bridge.app. Keep this
  folder for removal. The installer can change audio devices for all users.

To check a binary download, run `shasum -a 256 Bridge-Setup.zip` in its folder,
substituting your filename. Compare the full result with SHA256.txt
from a trusted source. A matching checksum alone cannot identify the publisher.

## First run

1. Quit existing mixer builds. Keep the volume low. If another application
   already uses /Applications/Bridge.app, preserve that copy before proceeding.
2. For full setup, open Bridge.pkg. Keep the virtual devices selected for
   first installation, close audio apps and restart afterward. Deselect the
   devices to update just the mixer without restarting.
3. Select a layout and choose a hardware output under A1. Route one input to
   A or A1 and check its meters before increasing the volume.
4. For network audio, match the stream name, format and port on both peers.
   Keep received audio out of the bus sent back to its source. VBAN is
   unencrypted. Use a trusted private network.

## Direct capture on macOS 14.2 or later

Play audio in the source app. Select it on Main while stopped, then enable A or A1 again. The tap silences the original output while active. Allow system audio recording when prompted. Check Privacy & Security and relaunch if an unsigned update loses access. Stop Bridge to restore playback. Browser capture can include multiple tabs and profiles.

## Removal and feedback

Switch macOS and your apps away from Bridge devices and quit Bridge.
Open Uninstall Bridge.app, review the paths and authorize only the components
you want removed. Drivers are off by default. Removing them requires typing REMOVE and restarting your Mac. Settings
are retained. Move a portable copy outside Applications to Trash manually.

The three layouts have different channel counts. Test with your devices before relying on Bridge
for live work. For dropouts, record the build, macOS, layout, rate, frame
size, reserve, duration and packet counters. Remove addresses, personal audio
and device identifiers before sharing. For security issues, email
**bridge-security@hamzamemon.me** privately. See SECURITY.md for reporting guidance
and Docs/GUIDE.md in the source archive for routing details.
