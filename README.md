<img src="Assets/Splice.svg" width="96" alt="Bridge Splice icon">

# Bridge

Bridge is an open-source audio mixer for macOS. Route audio between apps, hardware devices and VBAN streams. Send each input to multiple outputs with independent levels, processing and monitoring.

[Official website](https://bridge.hamzamemon.me/) · **[Download for Apple silicon](https://github.com/HamzaMemon-G/Bridge/releases/download/v1.0.0-preview/Bridge-Setup.zip)** · [All downloads](https://github.com/HamzaMemon-G/Bridge/releases/tag/v1.0.0-preview) · [Mixer guide](Docs/GUIDE.md) · [Release notes](RELEASE_NOTES.md)

> **Unsigned developer preview · macOS 14+**
> macOS may block the installer. Read the [installation guide](PREVIEW.md) before opening it. Testing so far covers macOS 26.

![Bridge in Banana mode with three hardware inputs, two virtual inputs and five buses](Docs/Banana.png)

## Features

- **Routing** — combine Core Audio devices, six optional virtual stereo devices and bidirectional VBAN streams.
- **Processing** — adjust EQ and dynamics per strip, apply bus effects and host Audio Units.
- **Recording** — capture separate tracks and play audio files through the mixer.
- **Automation** — recall scenes, assign keyboard shortcuts and control the mixer with MIDI.

## Mixer layouts

Choose a layout while the mixer is stopped. Each layout saves its own routing and settings.

| Layout | Hardware or network inputs | Virtual inputs | Output buses |
| --- | ---: | --- | --- |
| [Standard](Docs/Standard.png) | 2 | Main | A, B |
| [Banana](Docs/Banana.png) | 3 | Main, Aux | A1–A3, B1–B2 |
| [Potato](Docs/Potato.png) | 5 | Main, Aux, Extra | A1–A5, B1–B3 |

## Installation

- **Bridge-Mac.zip** lets you explore the mixer without installing drivers.
- **Bridge-Setup.zip** includes the installer and uninstaller. Install the six virtual devices for app playback and microphone routing. This requires administrator approval and a restart. Deselect the devices if you already have working drivers.
- **Source code (zip)** contains the corresponding source, tests, artwork and build scripts.

Keep the setup folder for [removal](Docs/GUIDE.md#uninstall-bridge). Use VBAN only on trusted private networks. Audio and MIDI traffic are unencrypted.

## Project layout

| Directory | Contents |
| --- | --- |
| [Sources](Sources) | SwiftUI app, Rust mixer and Core Audio integration |
| [Drivers](Drivers) and [Installer](Installer) | Virtual devices and macOS packages |
| [Scripts](Scripts) and [Tests](Tests) | Builds, checks and benchmarks |
| [Docs](Docs) | Routing guide, screenshots and performance reports |
| [Assets](Assets) | Splice logo and icon generation |
| [Tools](Tools) | Repository maintenance |

## Build from source

Use an Apple silicon Mac with Xcode and its command line tools, Python 3 and stable Rust on your PATH. The Rust engine has no third-party Cargo dependencies.

```sh
bash Scripts/build.sh
open target/Bridge.app
```

Run `bash Scripts/package.sh` for the installer and uninstaller in `target/Bridge-Setup.zip`. Run `bash Scripts/verify.sh` to build and test without installing. The [live device probe](Docs/GUIDE.md#real-core-audio-load-test) is separate and temporarily changes the buffer size of idle devices.

SwiftUI handles the interface, Rust processes audio and VBAN packets, and C connects Core Audio and Audio Units. The [timing report](Docs/Comparison.md) distinguishes offline processing time from live callback deadlines.

## Contribute

Start with [CONTRIBUTING.md](CONTRIBUTING.md). For dropouts, report the layout, sample rate, block size, reserve, duration and counters. Remove addresses, device identifiers and recordings. Send security reports privately to **bridge-security@hamzamemon.me**. See [SECURITY.md](SECURITY.md) for what to include.

## License and credits

Bridge is independent of VB-Audio and Existential Audio. The layout names describe channel counts. Voicemeeter feature parity is incomplete.

Bridge's original code, documentation and [Splice artwork](Assets/README.md) are licensed under the [GNU General Public License version 3 only](LICENSE) (`GPL-3.0-only`). The virtual drivers derive from BlackHole by Existential Audio. See [attribution and modifications](NOTICE.md) and the [upstream notice](Drivers/UPSTREAM-LICENSE).
