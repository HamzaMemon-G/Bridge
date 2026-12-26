# Bridge mixer guide

A native Apple silicon mixer with SwiftUI, a Rust audio engine, a C Core Audio adapter and six BlackHole-derived loopbacks. Independent software, unaffiliated with VB-Audio. Core, Plus and Pro are included in the same app.

## Capture one app

Direct capture requires macOS 14.2 or later. On 14.0 and 14.1 use the virtual playback devices instead.

1. Start unprotected playback in the source app. Stop Bridge and choose **Rescan apps and devices** in the Main source menu.
2. Select **App · [name]** on Main. For a second app use a free hardware input strip. Select each app once. Match the Main rate to the source.
3. Choose headphones under A1. Switching sources clears sends, so enable A in Core or A1 in Plus and Pro. Start at low volume. Capture mutes the original playback path while active. Avoid feeding the mix back to the source.
4. Allow system audio recording when macOS asks. If a route stays silent, check Privacy & Security and relaunch Bridge. Unsigned updates can prompt again. A hardware microphone or installed virtual inputs may also require Microphone access. With an app on Main, its menu can skip unused Aux and Extra inputs.
5. Check the strip and output meters. Stop to restore normal playback. Virtual microphones still require the optional drivers.

Chrome and Safari were tested on macOS 26. Capture is browser-wide, including tabs and profiles. Helpers that cannot be attributed safely may be missing. Shared WebKit audio services are excluded from Safari matching. Protected content may remain silent.

## Menu bar and recovery

Click the Bridge icon, choose Inputs or Outputs, then use the speaker buttons and gain sliders. Mute all outputs leaves each output muted until you restore it. **Keep mixing when closed** allows background operation after closing the console.

Enable Device recovery before starting. If Main stops advancing for a second, Bridge can restart the graph once. Ten seconds of progress rearm the retry. Recording and file playback suppress automatic clock-stall restarts. During a device loss, recording and file playback stop. A dedicated Bluetooth A1 can change between stereo and call mode in place. Short interruptions remain possible.

## Choose a mode

Use the segmented control under the toolbar. Stop before switching. Stopping ends file playback, recording, all network streams and all device I/O. The selection persists. Each mode remembers its mixer, devices, network endpoints, scenes and shortcut assignments. Reconnect MIDI after switching. Appearance and background behavior are shared. Existing Plus settings migrate automatically. Legacy settings are separate.

| Mode | Sources | Independent buses | Recommended use |
|---|---|---|---|
| Core | 2 hardware or network + Main | A feeds A1 and A2 together. B feeds Mix. | Simple monitoring or a single outgoing mix |
| Plus | 3 hardware or network + Main and Aux | A1–A3, B1–B2 | Independent monitor and recording mixes |
| Pro | 5 hardware or network + Main, Aux and Extra | A1–A5, B1–B3 | Streaming, separate call and music feeds, multiple computers |

## First setup

Run `bash Scripts/package.sh` from the repository root. Review `target/Bridge.pkg` in macOS Installer. Quit Bridge before updating. If another app already occupies /Applications/Bridge.app, preserve it in a separate location first. The installer targets the startup disk and does not change audio defaults, preferences or network settings.

For an app-only update, deselect **Six virtual audio devices**. If installing drivers, close audio applications, keep both components selected, authorize the installation and restart the Mac. Driver-only builds are available via `bash Drivers/build.sh` at `target/BridgeDevices.pkg`. The package is unsigned, with locally ad hoc signed drivers. It installs six system-wide virtual devices even if you only use Core. No legacy drivers are included. Driver version 1.1 (package revision 6) updates all six loopbacks. Updating Bridge.app alone does not update an installed driver. The new driver tracks the continuous range of written frames, returns silence for missing audio and pre-touches the ring at startup. It avoids a full ring clear in the audio callback. Stop audio before replacing older drivers and restart after installation.

Select a playback destination in your audio app and use a recording source in your call or recording software. Each loopback appears in both menus. Use the correct direction to avoid feedback.

| App playback destinations | App recording sources |
|---|---|
| Bridge Main 2ch → Main | Bridge Mix 2ch ← B or B1 |
| Bridge Aux 2ch → Aux | Bridge Voice 2ch ← B2 |
| Bridge Extra 2ch → Extra | Bridge Stream 2ch ← B3 |

Start with low volume and headphones. Choose a hardware output under A1 and route Main to A or A1 for local sound. Choose distinct channels per port and direction. Bridge remembers Core Audio UIDs. When names collide, select the entry with the desired UID. Changing an input source clears its routes. Re-enable only the sends you want. Allow microphone access when starting and local network access for VBAN. Hardware rate changes or disconnects stop the engine. Reconnect and start again, or enable Device recovery in VBAN before starting. Recovery checks for the original UIDs every 125 ms for the first second and once a second thereafter. It requires two stable scans before restarting audio and VBAN. Stop cancels the wait. Recording and file playback stay stopped.

## Two-way VBAN

Stop the mixer before editing **VBAN → VBAN**. Enter the peer address, UDP port (default 6980) and stream names. Leave Local IPv4 blank for automatic binding or select a local interface. Use distinct names for each direction.

1. Select a source bus for transmission. Route the desired strips to that bus and enable TX.
2. Assign an incoming stream to a separate input strip and enable RX. Route that strip to a monitor or recording bus.
3. Keep the return strip off the send bus on both peers to prevent feedback. Check the packet counters and meters before raising levels.

Use **Channels** to match the format and sample rate. At matching rates the mixer skips resampling. Use **Timing** to adjust buffering independently of the remote device.

### Stream patch and formats

- Select VBAN as the source of each receiving hardware strip. Add the peer and stream name in Additional streams. All receives share one local port. Transmitters can have independent addresses and ports. Names use 1–16 UTF-8 bytes. Keep transmit names distinct from incoming names on a peer.
- RX accepts 1–8 channels. Automatic uses the first pair or duplicates mono. Choose left and right separately to swap channels, split a multichannel stream or silence a side. Unavailable channels are silent. To split an 8-channel stream, repeat its address and name on four inputs, assign pairs 1–2, 3–4, 5–6 and 7–8, and match the rate and receive quality. The group decodes a single sequence, shares one timing reference, and publishes complete blocks to all four inputs together.
- TX can send the owner bus as stereo or a mono average. Custom maps allow 2–8 lanes from the processed bus channels of this layout. New lanes beyond the first pair are silent until assigned. Muting the owner silences the whole transmission. Each chosen source also follows its own bus mute.
- The engine blocks incoming strips from going to the same peer via any participating transmit bus. This includes mapped source buses, alternate sends and scripting. The first VBAN strip to B1 stays locked. These checks cannot prevent acoustic feedback, external returns or a loop through different peers. Use a trusted LAN. VBAN is unencrypted.
- Supported PCM formats are unsigned 8-bit, signed 16/24/32-bit and Float32/64, little-endian. The engine uses Float32 internally. Non-finite float samples become silence. Segments are limited to the smaller of 64/128/256 frames at the chosen transmit quality or the number of whole frames in 1,436 payload bytes. Receive quality 0–4 sets a 128–2,048 frame base cushion at the mixer rate. See the [VBAN protocol, revision 13, pages 6–10](https://vb-audio.com/Voicemeeter/VBANProtocol_Specifications.pdf#page=7).
- The optional per-stream rates are 8, 11.025, 12, 16, 22.05, 24, 32, 44.1, 48, 64, 88.2 and 96 kHz. Select the peer’s exact rate. Packets with a different rate code are rejected. The mixer still uses 44.1, 48 or 96 kHz. At different rates Bridge uses a windowed-sinc filter on the network worker, with one rational clock across every channel in a stream. This uses additional CPU. The panel shows the filter delay, exclusive of packet, jitter, device and network timing. A 48→16 kHz conversion adds 2 ms of filter delay. Matching rates add none.

## Hardware patch and external insert

Stop the mixer and select your interface on each hardware strip or output. In VBAN → Hardware choose left and right independently. Nonadjacent and swapped channels work. Selecting Mono on the right duplicates the left input or sends the average of both output sides to the left channel. For example, select one four-output interface on A1 and A2 and assign 1–2 and 3–4 respectively. Inputs and outputs can share an interface. Legacy pairs are preserved. Changing an input assignment clears its routes, send maps and shared FX sends. Changing an insert endpoint disables the insert. Virtual and VBAN buses remain stereo.

The optional external insert reserves hardware A2 as a unity-gain pre-fader send of Virtual Main, and Stereo 2 as the return. Connect A2 to your processor input and the processor output to Stereo 2. Disable direct monitoring between those ports. Use line-level hardware and turn down external monitoring before enabling. A2 stops playing its normal bus or Core mirror. The A2 software bus can still feed its own recording and network outputs. Main mute silences the send and return. A2 mute also gates the insert in Plus and Pro. Stereo 2 mute gates the return. Without return audio, Main is silent. Raw recordings of Main and Stereo 2 capture the dry source and return separately. This insert adds the physical round trip and device buffering. To bypass, stop and turn off the insert.

## Network MIDI and automation

Enable only on a trusted LAN. The UDP peer address and stream name filter are not authentication. Matching MIDI can trigger any learned macro, including scene changes or unmuting. Incoming MIDI defaults to MIDI1 and outgoing to MIDI2, both disabled. Configure the opposite names on the peer. Use the same local and remote UDP ports as audio. Connect MIDI in Keys to forward local Core MIDI channel voice messages from all connected sources. Received notes, CCs and pitch bend control assignments without retransmission. There is no virtual MIDI output, SysEx, running status or fragmented message support. See the [VBAN serial MIDI specification](https://vb-audio.com/Voicemeeter/VBANProtocol_Specifications.pdf#page=17).

In Keys, Press once triggers on the first nonzero MIDI value until a release. On release invokes a different macro using keyboard semantics on note-off or controller zero. For push-to-talk, assign Unmute to the press and Mute to the release. UDP releases may be lost, so keep a manual mute available. These options do not affect physical keyboard shortcuts.

## Send mapping and voice ducking

Open Matrix, select the output layer and set each source's level. The default is post-fader stereo. Pre taps after strip effects and ducking, before the channel EQ, dynamics, balance, fader and limiter. **Lowering an input fader does not silence Pre.** Mute and solo still apply. Bus processing and return protection remain active. Ø reverses both channels. Swap reverses stereo order, Left or Right duplicates one side, Mono averages the pair, Mono → L or R puts that average on only one side, and Invert R reverses right polarity. For a split stereo feed, put one source on Mono → L and another on Mono → R. Other enabled sends, returns and direct player audio still sum onto the bus. Scene saves include these settings.

For the PC mic and Mac playback setup, choose Plus, open FX & Player → Ducking and select Virtual Main as the target and Stereo 1 as the key. Start at −32 dBFS threshold, 12 dB reduction, 12 ms attack and 350 ms release. Leave Stereo 1 → B1 locked. The key uses post-fader peak level only. An input responds to the preceding block and a master responds to the current one. No lookahead buffer is added. Muting or lowering the key releases the reduction. Choosing a master reduces its entire mix. Select Off to bypass.

## Buses

All three sections default to off. Leave them off for basic stereo routing. The additional processing uses the selected mode’s existing buses.

### Surround

Stop the engine. In Plus choose 5.1, or in Pro choose 5.1 or 7.1. Keep the external insert off because it reserves A2. In Hardware Out select one multichannel interface for all pairs and use VBAN → Hardware patch to choose non-overlapping channels. Confirm the channel order on the interface before monitoring at low volume.

| Pair | Signal | Typical channels |
|---|---|---|
| A1 | Front L/R | 1–2 |
| A2 | Center and low-frequency effects | 3–4 |
| A3 | Surround L/R | 5–6 |
| A4 | Rear L/R in 7.1 | 7–8 |

A2 right uses two cascaded low-pass stages with a nominal 120 Hz pole each. Feed LFE explicitly. The matrix still accepts stereo sends. Route replaces one strip’s sends within the group with a mono send to the selected speaker, retaining the destination send gain. Switching the group off leaves matrix changes in place. Group gain and mute affect the paired hardware, recorded buses and their VBAN streams. Raw captures and other buses remain independent.

When all pairs use distinct stereo channels of the same physical interface, Bridge publishes their samples together. The device callback reads a shared snapshot so a new block arriving between pair reads cannot move one pair ahead. If one queue is full, the group skips that block together. With different devices, partial connections or mono outputs, the pairs use independent clocks. Match processor settings across pairs. There is no automatic surround decoding or multichannel VBAN packet mode. Match delay and limiting across pairs.

**Upmix stereo** replaces the selected strip’s group sends while leaving its other buses alone. Select an active 5.1 or 7.1 group first. Fronts receive stereo at −3 dB. A2 carries the mono average and a half-level copy to the existing LFE filter at −6 dB. Surrounds use the left/right difference and its inverse at −6 dB. In 7.1 the rears receive swapped stereo at −9 dB. These are editable matrix sends. As with speaker placement, turning off the group leaves those sends in place. A protected return cancels the whole change. This derives ambience from stereo and cannot recover discrete surround information.

### Live composite playback

In Plus or Pro, stop the mixer, disable Surround and the external insert, then open **Buses → Composite**. Choose two, four or six channels in Plus, or up to eight in Pro. Assign A1 onward to the same physical interface and select distinct left/right channels under Hardware patch. A four-channel patch uses A1 and A2. The engine checks the interface and pair assignments at start.

Each hardware lane can take either side of any processed bus or silence. For example, use B1 L/R on A1 and B2 L/R on A2. Duplicate lanes are allowed. Changes to sources take effect as a group at the next render block, followed by the normal output delay. Begin with monitoring levels low. Switching sources is immediate and can click.

The map replaces hardware playback only. It reads finished bus samples once and never feeds them into the mixer again. Source gain, effects, mute and destination mute apply. Destination gain and effects do not process a remapped signal a second time. Bus meters, VBAN and recordings retain the original bus signals. Raw inputs are unavailable in this panel. The separate Composite WAV editor still permits raw input recording.

### Audio Unit inserts

1. Stop the engine and open **Buses → Audio Units**. Choose Buses or Strips.
2. Use the four Apple shortcuts or click **Find installed effects**. The scan labels registered AUv2 and AUv3 effects. Choose an effect from the channel menu. Use trusted effects. AUv2 runs inside Bridge. For AUv3, Bridge requests out-of-process loading with a 30-second startup timeout. The mixer remembers the selected version, manufacturer and subtype for this mode.
3. Start the engine. Bridge opens one selected effect per active strip or bus and runs a silent block and reset before starting VBAN and Core Audio. A missing or incompatible effect blocks startup. Select Off on that channel to recover.
4. Adjust Wet live or toggle Dry to bypass without changing the wet setting. Hover over the wet percentage to see the effect’s last accepted reported latency. Stop and select Off to remove its CPU cost.

5. Choose **Edit** while running. Bridge asks AUv3 effects for their own editor and uses the macOS generic parameter view for AUv2 or when no custom view is returned. Stop closes editors. Use the bookmark menu beside Edit → Save controls for next start to remember supported controls for this channel and mode. Clear saved controls removes the snapshot for the next start. Switching effects clears it. Bridge saves readable and writable global scalar parameters for effects exposing up to 1,024 global parameters. It skips meters. If an updated plug-in no longer accepts a value, clear that snapshot before restarting.

**Align insert delays** defaults to At startup. Bridge rounds the [reported processing latency](https://developer.apple.com/documentation/audiotoolbox/auaudiounit/latency) to mixer frames. It delays the dry signal and pads faster paths to the longest delay in each stage. Strip and bus maxima add together. Dry and automatic failure bypass stay aligned. Off minimizes host delay for monitoring. This setting excludes hardware round trips, VBAN, intentional channel delays, true-peak lookahead and direct player paths that skip a stage.

Select **Live** while stopped to follow latency changes. Bridge reads effect properties once per second on the control thread. Each stage applies a complete update at its next block boundary and blends the old and new delays over up to 64 samples. A setting edit can therefore leave a brief mismatch. Unsupported or inaccurate plug-in reports cannot be corrected automatically. Invalid readings leave the prior plan in place and display a warning. A stage can align up to two seconds of delay.

Live mode keeps recent samples on stages that contain an active effect. The 8,192-frame option uses about 64 KiB per channel strip or bus in those stages plus another 64 KiB per effect, unless a larger startup delay is already required. Choose the two-second option for larger changes. At 48 kHz that stores about 750 KiB per path plus another 750 KiB per effect. Only the reported delay is applied. No extra playback reserve is added. At startup uses the initial fixed plan and needs a restart when plug-in latency changes. In FX & Player → Packets expand the timing details to see live targets and change counts.

For effects that expose class info, the bookmark menu can also save the full preset while running. Stop to import a trusted .aupreset matching the selected effect. Export writes the saved state as XML. Full presets replace scalar snapshots and are applied on the next start. Bridge limits input files to 512 KiB and stored binary state to 256 KiB per effect. Vendor support varies. External samples or licenses may still be required.

A strip insert runs after raw recording and before strip DSP and pre-fader sends. A bus insert runs before ducking and dynamics. Stereo 2 and A2 are reserved when the hardware insert is active. Use stereo AUv2 or AUv3 effects that support the mixer rate, non-interleaved Float32 and up to 512 frames per render. Instruments and custom AUv2 views remain unsupported.

Render errors and non-finite audio trigger dry fallback. A non-Apple insert also goes dry after three consecutive renders that each consume over 75% of their block duration. Error −70001 indicates this timing guard and −70002 indicates invalid samples. Wall time includes OS preemption. Restart to retry. A hung or crashing plug-in can still hang or crash Bridge.

### True peak

Enable per bus and set the existing ceiling. The original sample limiter stays active. A stereo-linked 4× detector checks the samples and three interpolated phases with 12-tap windowed-sinc filters. Lookahead adds 12 frames (0.25 ms at 48 kHz). Enable before monitoring to avoid a timing change. This is an intersample estimate without compliance certification. Leave headroom for later resampling or encoding.

## MIDI feedback

In Keys connect MIDI, then choose a feedback destination. Reconnect to refresh destinations. Output starts off each session. Bridge sends learned Note On, CC or pitch bend values when the first supported action at the head of a shortcut changes. The first eligible mapping wins for duplicate keys. Mute, solo, mono, route and multiband use 0/127. Note and CC positions have 7-bit resolution.

For 14-bit faders, select Fader or Pan as the first action, click Learn, then move a control that sends MIDI pitch bend. Each MIDI channel supplies one independent bend assignment. The full 0–16383 range maps to −60…+12 dB or full left through center (8192) to full right. Pitch bend follows continuous Fader and Pan actions only. It ignores button steps, press-once and release triggers. A connected surface can receive matching two-byte positions from the feedback destination. Keep feedback Off until the receiving device is ready for position updates. Repeated values are suppressed. Incoming matching local echoes within 50 ms are ignored. Avoid loopback destinations and controllers that retransmit after that window. Feedback goes to CoreMIDI only.

## Solo and effect shortcuts

Keys supports Exclusive solo, Clear solos, Toggle insert bypass and Toggle true peak. Exclusive solo selects one input and clears all other solos in this layout. Use `Strip[0].Solo = exclusive` and `Mixer.ClearSolos = on` in scripts. Bypass keeps the selected effect running at zero wet. True peak applies to output buses.

Player actions now include Play, Previous, Next, Restart and Toggle playlist loop. Load tracks in the player first. Previous and Next wrap only with looping enabled. Play resumes a paused track. Restart returns to the beginning. These actions run after the mix has passed validation.

## Mixer scripts

In Keys choose a shortcut, select Mixer script as an action and choose Write script. Save validates without running. Run applies the macro. The editor lists zero-based strip and bus numbers in display order for the active mode. Scripts are stored in that mode's shortcut settings. The following Plus example lowers Main when Stereo 1 is active and sets its B1 send.

```
# Plus only
Strip[3].Duck = 0
Strip[3].Threshold = -32
Strip[3].Depth = 12
Strip[3].Attack = 12
Strip[3].Release = 350
Strip[3].B1 = on
Strip[3].B1.Level = -3
Strip[3].B1.Pre = off
```

Use one case-insensitive assignment per line. Booleans accept on, off, 1, 0 or toggle. The maximum is 64 assignments and 4,096 UTF-8 bytes per script. Invalid commands abort the enclosing macro before it commits any mix or transport changes. Scripts run on control events, outside the audio callback. This is a limited Bridge language without loops, filesystem access or shell commands.

### Parametric EQ automation

`EQ1` through `EQ6` address the linked bank or the left bank when split. `REQ1` through `REQ6` split the right bank on first edit by copying the current left settings. Each accepts Hz (20–20000, rounded to whole Hz), Q (0.2–12), Gain (−18 to +18 dB), and Shape (bell, low-shelf, high-shelf, high-pass, low-pass, notch or band-pass). Gain affects bell and shelf shapes. EQLink on discards right-only edits. EQBypass keeps both banks intact.

```
Strip[0].EQ1.Shape = high-pass
Strip[0].EQ1.Hz = 85
Bus[0].REQ2.Shape = notch
Bus[0].REQ2.Hz = 120
Bus[0].REQ2.Q = 6
Bus[0].EQBypass = off
```

Numeric properties also accept relative changes such as `Bus[0].Gain -= 2` or `Strip[0].A1.Level += 1`. A result outside the allowed range rejects the macro. EQ1 through EQ6 set band gain in the main bank. A separate right bank stays independent.

| Target | Parameters |
|---|---|
| Strip[n] or Bus[n] | Low, Mid, High −12…12 dB, EQ1…EQ6 −18…18 dB, Trim −24…12 dB, Width 0…200%, Ceiling −24…0 dB |
| Bus[n] | TruePeak on/off/toggle |
| Strip[n] or Bus[n] | Wet 0…1 and Bypass on/off/toggle for the selected Audio Unit |
| Strip[n] | Upmix = on applies the current surround group preset |
| Strip[n] | Speaker = FL, FR, C, LFE, SL, SR, RL or RR. Replaces sends inside an enabled surround group and checks protected returns. |
| Surround | Gain −60…0 dB and Mute when a group is enabled |
| Strip[n] or Bus[n] | Gain −60…12 dB, Pan −1…1, Mute, Mono, Comp and Gate 0…10 |
| Either target | Duck = strip number or off, Threshold −80…0 dBFS, Depth 0…48 dB, Attack 1…500 ms, Release 10…3000 ms |
| Strip[n] | Solo and active bus names such as A1 and B1. Use A or B in Core. |
| Bus[n] | Multiband |
| Strip[n].A1 and other sends | Level −60…12 dB, Pre, Flip, Map = stereo, swap, left, right, mono, mono-l, mono-r, invert-r, side, mid-side or center-sub |

## Mixer controls

- Matrix (Command-R) gives an overview of every route. Click a cell to toggle the send. Select a mix layer for independent send levels, taps and channel maps. Scroll horizontally to reach the full Pro console on small screens.
- Studio (Command-E) or a strip name opens labels, colors, six EQ filters per side (bell, low/high shelf, low/high pass, notch and band pass), balance, width, trim, sample ceiling, channel modes and copy/paste. Split L/R enables independent filters. Link sides copies the displayed side to both. Each bus has separate L/R alignment delay. Input effects include echo, room, de-essing and high-pass filtering. Voice pad adjusts tone, compressor timing and threshold, noise-floor attenuation and pitch. Double-click knobs to reset. The simple pitch shifter can add up to roughly 32 ms of delay and can color complex material.
- Scenes (Command-K) saves the mix. Export current writes JSON for this mode. Import adds a scene after validation without recalling it. Presets exclude device connections, IPs, VBAN stream settings and MIDI bindings. Custom channel labels are included. Check all sends before recalling.
- Keys opens four banks of eight macros per mode. Existing assignments load in Bank 1. The other banks start empty. Use 1–8 with ⌘, ⇧⌘, ⌥⌘ or ⇧⌥⌘ while the mixer has focus. All banks stay available regardless of which one you edit.
- Choose a shortcut, name it and select its first action. Add up to 16 total steps. Use the arrows to reorder and Run to test on the current mix. A scene replaces earlier channel changes, so place overrides after Recall scene. Protected routes are skipped. Use Mute and Unmute for predictable results on repeated presses.
- Connect MIDI and click Learn to assign the next note or controller to the selected macro. Fader and Pan follow MIDI values and reset to neutral from the keyboard. Use momentary buttons for toggles. A continuous controller triggers each discrete step on every nonzero value.
- REC records one stereo float WAV or aligned WAVs for inputs, buses or both. **Raw inputs are captured before processing, mute and solo, including muted microphones.** Choose buses only to respect mixer mutes. Recording stops on a write error, low space or the file size guard. At 48 kHz allow about 1.38 GB per bus per hour, up to 22.12 GB/hour for 16. Open the player to select multiple files, seek, pause, skip or repeat the playlist. By default playback feeds Aux in Plus and Pro, Main in Core, and accepts matching-rate mono or stereo files. Check the destination before playing.
- The palette menu offers four appearances, mute-all and background mixing. When background mixing is enabled, closing a running window leaves audio, recording and MIDI active. Use the waveform menu-bar control to reopen or stop.

## FX & Player

- Enable shared effects, raise Delay or Room on a local input, then raise the corresponding return on a bus. Pre taps the signal after strip effects and before the fader, respecting mute and solo. Existing tails decay after muting the source. Mute the bus to silence it immediately. VBAN inputs cannot feed the shared effects to prevent a network return loop.
- Multiband enables a stereo-linked compressor on each selected master, before master processing. Five sliders set compression strength. Scroll down in FX & Player → Multiband for four crossover frequencies, attack (0.1–100 ms) and release (10–1500 ms). Each bus saves its own settings in scenes. Reset restores 120, 450, 1800 and 6000 Hz with 2.5 ms attack and 100 ms release, preserving strengths. The shared processors and bus compressors default to bypass.
- Player EQ adjusts six fixed bands from 60 Hz to 12 kHz before mixing. Bypass preserves your settings and Flat resets them. These controls follow the mixer mode and affect only playlist audio. Player can send the playlist directly to multiple buses with its own level. Direct mode bypasses input mutes and solo. All bus controls still apply. A bus used for VBAN transmits its returns and direct playback too.
- Packets shows per-link counters during the session. Sequence gaps can include reordered packets. Stop resets the counters.
- Scenes include per-channel sends, returns and compression. Shared effect settings, player routing and stream overrides stay with each mixer mode.

## Composite recording

Choose REC → Composite WAV to build one 2-, 4-, 6- or 8-channel float WAV. Each lane takes the left or right side of a bus, a raw input, or silence. Duplicates are allowed. Each layout remembers its map. For example, choose B1 L/R in the first two positions and B2 L/R in the next two to keep app playback and the PC mic separate. Confirm those buses are routed as intended. **A RAW lane records even when its strip is muted.** The recorder saves channels in the chosen order with no surround speaker assignments. The built-in playlist accepts mono or stereo files only.

At 48 kHz, eight channels use about 5.53 GB/hour. The 4.2 GB file limit stops an eight-channel recording in about 45 minutes, or earlier if free space runs low. File interleaving uses the writer queue and runs only during recording.

## Check real-time performance

Bridge requests latency-critical scheduling only during a live session and releases it when devices stop. This can increase battery use. The engine touches queue storage before audio starts to reduce first-use page faults.

The VBAN worker normally requests user-initiated scheduling priority. Multiple render blocks can share a pending wake-up. A macOS kqueue watches UDP reads and receives a user event from Main when audio is ready to send. In FX & Player → Packets, Peak worker wake measures the longest delay between issuing a notification and collecting that event in this session. The worker may already be moving audio during that time. This metric excludes network transit and peer buffering. The hardware callback keeps its Core Audio scheduling policy. The extra reserve applies to local playback only.

Open FX & Player → Packets while running. Skipped input frames count forward discontinuities in the Main device’s reported sample positions after accounting for the previous buffer length. Clock resets count backward jumps or implausibly large changes. Tracking restarts after missing timestamps. A gap in callback arrivals can occur without a jump in sample position. Long callback gaps count intervals greater than 1.5 times the preceding block duration. The worst gap is the full start-to-start interval among those gaps. These figures can reflect device timing changes or previous slow work as well as OS scheduling. Main render timing shows the most recent callback time, session peak, current frame budget and cumulative count over budget. The display updates once a second. The measurements cover the Main callback from entry through audio processing. Callback work times exclude scheduling delays before entry, other devices and the network. A count of zero cannot rule out dropouts elsewhere. Starting the engine resets these statistics. At 48 kHz and 256 frames the budget is 5.33 ms.

For fixed low latency, stop the mixer and choose **VBAN → Timing → Use 256 frames, prioritize VBAN and turn off extra reserve**. This requests deadline scheduling for VBAN, disables automatic growth and sets extra output reserve to Off. Choosing Off manually also prevents growth after an underrun. The unbuffered virtual output counts a gap only after the first successful read and resumes on the next complete block. Restore automatic reserve, enable auto reserve and clear Prioritize to return to the original behavior.

**Prioritize VBAN delivery at 256 frames** is optional and off for existing configurations without this setting. At 256 frames, with at most one audio stream in each direction, no rate conversion and no MIDI input, Bridge requests a preemptible [Mach time constraint](https://developer.apple.com/library/archive/documentation/Darwin/Conceptual/KernelProgramming/scheduler/scheduler.html) on the nonblocking network worker. This leaves Core Audio scheduling and existing packet sizes, jitter and output reserves unchanged. It can increase power use. The request can be refused. The worker requests standard scheduling again if a workload check exceeds 64 packet operations in a block interval or 4 ms of thread CPU over eight periods. Check the reported status. Acceptance does not guarantee wake times.

After a receive burst, the engine trims excess backlog while preserving the original jitter target. **Soften receive interruptions** fades across the first 48 frames at each interrupted edge without delaying uninterrupted audio. The interruption is still counted. The option cannot restore lost audio.

**FX & Player → Packets** retains the last stopped session until quit. Save report exports JSON counters, built-in channel labels and timing information. The export excludes audio, custom names and network addresses. Save while live for a snapshot or after Stop for the last session. Split receive rows describe a shared packet stream. Do not sum them as independent datagrams.

Long gaps are grouped by whether the preceding callback exceeded its own budget. The pause outside Main subtracts that preceding callback duration from the start-to-start interval. The pause includes the normal wait for the next block. These figures cannot identify which process or driver was running.

Under **VBAN → Timing**, Extra output reserve defaults to Automatic. At 256 frames with auto recovery enabled and the external insert disabled, the first session primes one additional block before starting playback. That costs 5.33 ms at 48 kHz. When stopping, Bridge adds the largest extra reserve used after an output underrun to the next startup amount, capped at three startup blocks (16 ms at 48 kHz). This applies to all playback devices in that mixer mode, even after changing hardware. Use Reset learned playback reserve in Timing to return to one block. Other block sizes start with zero additional reserve. Select Off to remove this startup margin. Existing explicit choices take precedence. After a primed output underruns, Bridge waits for an additional block on that output before resuming, up to two additional blocks or 8,192 total reserve frames including startup reserve. At 48 kHz and 256 frames recovery can add up to 10.67 ms beyond startup. The live recovery counter resets at stop. The external insert send and VBAN packet queues are excluded. Disable automatic reserve for fixed latency. The largest current automatic reserve appears in Packets. This is recovery from a missed delivery, not a guarantee of timely scheduling.

After a 256-frame session with a virtual output underrun, stop the engine and check Timing for the largest retained estimate at this rate. Bridge counts the frames a steady consumer needed while the queue was empty, subtracts frames already available during recovery and shows the largest estimated total in blocks. Deliberate startup silence is excluded. Select the estimate to apply a manual reserve of up to eight blocks. A five-block reserve adds 26.67 ms at 48 kHz. With Automatic selected, enable **Cover measured virtual playback gaps** to use the estimate at the next start, up to eight blocks (42.67 ms at 48 kHz). This option starts off. Bridge retains one rate per layout and ignores mismatched estimates. Dismiss estimate clears that history. The normal three-block learning limit remains independent. The extra margin applies to playback, excluding the external insert and VBAN transmission. Return to Automatic to undo a manual override.

Extra output reserve adds one to eight blocks of queued audio to physical and virtual playback. Two blocks at 48 kHz and 256 samples add about 10.7 ms. This can absorb short stalls but will not prevent late callbacks or buffer VBAN transmissions. Eight blocks at 48 kHz and 256 frames add 42.7 ms of delay. Start with the smallest reserve that works in your setup.

The offline `bash Scripts/paced.sh 256` test runs the original two cases and a third case that requests a preemptible Mach time constraint on the simulator thread for 1,125 blocks. It restores standard scheduling afterward. If the request fails the test reports that separately. The simulator changes only its own thread policy. Core Audio schedules the live audio callback. Each trial also replays its measured block completion times through the Rust virtual B1 queue at zero, one and two blocks of startup reserve. Zero-reserve replay also disables automatic growth and asserts that no frames were added. The simulator assigns each late block to the first matching cause in order of already late at entry, over-budget render with high thread CPU, over-budget render with lower thread CPU, or a combination of delayed entry and render time. The simulator also samples thread CPU. A simulated consumer requests audio at exact intervals. The counter excludes intentional startup silence and includes recovery silence. An injected two-period stall checks that one block runs out and two blocks cover the stall. The test does not model hardware drift, network jitter or a delayed consumer.

## Build, tests and removal

Use Xcode and stable Rust. Run bash Scripts/build.sh for target/Bridge.app and bash Drivers/build.sh for target/BridgeDevices.pkg. Run bash Scripts/test.sh to rebuild and execute synthetic tests and benchmarks. DriverBench.c compares ordinary reads with missing-block reads directly against the driver source. Run bash Scripts/stress.sh for 112,500 consecutive Pro EQ blocks. Run bash Scripts/paced.sh separately to measure scheduled wakeups and mixing with a macOS activity hint off and on. That comparison is confined to the test harness. See [Comparison.md](Comparison.md) for results, caveats and references.

### Uninstall Bridge

1. Extract `Bridge-Setup.zip` from your local build. Open **Uninstall Bridge** from that folder. You can rebuild the folder with `bash Scripts/package.sh` without installing anything.
2. Quit Bridge. For driver removal, switch macOS and your apps to other inputs and outputs, then close audio apps. Check whether other users need the devices.
3. The mixer is selected when found in Applications. Virtual drivers are off by default. Select either component or both. Click **Review** and check the exact paths. **Cancel** leaves everything in place.
4. For mixer-only removal, choose **Remove Mixer**. If removing drivers, type **REMOVE** in the review window and click the button naming the selected components. Approve the administrator prompt. Restart after driver removal. App-only removal needs no restart.

The utility checks bundle identifiers, skips unrelated installations and refuses redirected paths. It leaves personal settings, legacy devices and app copies outside /Applications alone. For a portable build, quit the app and move that copy to Trash manually. Removal runs in sequence. If an error interrupts it, review remaining items before retrying. Reinstall from Bridge.pkg to restore components.

Drivers derive from [BlackHole](https://github.com/ExistentialAudio/BlackHole) revision fd80bb03a7e64de91f95698acff67168d28ab195 by Existential Audio. Changes include corrected qualifier checks, device identities, sample rates, package build settings and timestamp-based ring validity. See LICENSE for GPL terms.

### Shared effect scripts

In Keys → Mixer script, configure shared delay and room processing with `FX.Enabled` (on, off or toggle), `FX.Time` (25–750 ms), `FX.Feedback` (0–0.88) and `FX.Decay` (0–0.93). Set each strip send and bus return with `FX.Delay` or `FX.Room` from 0 to 1. Input sends also accept `FX.Pre`. Pre follows mute and solo. Bridge rejects shared effect sends from VBAN receive strips to prevent feedback. A bus return is audible on that bus's network transmission if enabled.

This example sends the second local strip to the first hardware bus through both shared effects. Use a strip that is neither a VBAN receiver nor an insert return.

```
FX.Enabled = on
FX.Time = 300
FX.Feedback = 0.35
FX.Decay = 0.6
Strip[1].FX.Pre = off
Strip[1].FX.Delay = 0.2
Strip[1].FX.Room = 0.25
Bus[0].FX.Delay = 0.4
Bus[0].FX.Room = 0.3
```

### Voice scripts

Use Keys → Mixer script → Insert voice example. All three layouts support `Strip[n].Voice` on input strips. Threshold (−48 to −3 dB), Attack (0.5–80 ms) and Release (10–500 ms) control the compressor. Set strip Comp above zero to engage compression. Noise accepts 0–10, Pitch −12 to +12 semitones, HighPass 0–320 Hz, Time 20–500 ms and Echo, Room and DeEss 0–1. Numeric changes support += and -=. Time and Pitch are creative effects that can introduce their own delays.

```
Strip[0].Voice.HighPass = 80
Strip[0].Voice.DeEss = 0.25
Strip[0].Comp = 3
Strip[0].Voice.Threshold = -18
```

### Real Core Audio load test

Use `bash Scripts/live_load.sh 25` only when the Bridge Main 2ch device is idle at 48 kHz. The test temporarily changes that virtual device to 256 frames and restores its prior size during normal shutdown. Avoid force quitting. It does not change default devices. The HAL output is silent. The probe ignores device input, supplies synthetic samples to the release Rust mixer and consumes all eight buses within the callback. A native localhost process returns Laptop packets as Mic. Port numbers are ephemeral. This isolates scheduling from acoustic feedback, separate device clocks and Wi-Fi. Set BRIDGE_TEST_LOAD=1 to compile Bridge with four Swift jobs and encode synthetic stereo AAC in parallel. Temporary files are removed on completion.

Check the reported peak, callback intervals, sample timestamp continuity, receive starvation and packet counts. The phase calculation uses the first callback as a reference, so it cannot measure absolute hardware latency. FX & Player → Packets now separates receive starvation by stream from device underruns. A received sequence with no missing packets can still arrive too late for playback.

### Reproducing the independent clock test

Only run this when Main, Mix and Voice are idle at 48 kHz. The probe temporarily sets all three virtual devices to 256 frames, writes silence, then restores the original sizes. No Windows peer is contacted.

```sh
BRIDGE_TEST_LOAD=1 BRIDGE_TEST_AU=1 BRIDGE_TEST_DEADLINE=1 \
BRIDGE_TEST_SEPARATE=1 BRIDGE_TEST_PEER_DEADLINE=1 \
BRIDGE_TEST_PEER_BLOCK=64 BRIDGE_TEST_PPM=-200 bash Scripts/live_load.sh 30
```

Use 512 for eight 64-frame datagrams sent in a burst. Omit BRIDGE_TEST_PEER_BLOCK for an echo peer. The peer deadline flag is a local test control. It has no effect on Windows. PPM controls simulated clock drift. Independent RX and TX counts need not match. The process footprint excludes SwiftUI, the peer and background load.

On a partial receive the mixer now uses the available prefix immediately, softens only the missing tail when enabled and tries the next complete block before falling back to normal rebuffering. Short counts unavailable frames at the start of interruptions. Recovery counts subsequent silent frames during rebuffering. Longest interval measures time between accepted packets on the worker, including possible sender, network and worker delays.
