# Bridge • Performance and feature coverage

Historical report labels use the current layout names. Measurements are unchanged.

## Pro limiter and scheduling checks

When limiter gain is already unity and both channels are within the ceiling, Bridge skips the identity gain and clamp operations. The release curve still runs on every frame during recovery. This change adds no lookahead, buffering or threads. The regression test compares sample bits and gain state against the original calculation.

Two 20-second probes overlapped a local verification build. Both used 48 kHz, 256 frames, independent Main, Mix and Voice callbacks, zero reserve and a localhost VBAN peer. The callback budget was 5.33 ms.

| Main workload | Callbacks | Peak render | Overruns | CPU share of one core |
|---|---:|---:|---:|---:|
| [Flat](Reports/pro-flat.txt) | 3,903 | 0.096 ms | 0 | 1.89% |
| [Six EQ bands](Reports/pro-eq.txt) | 3,902 | 0.133 ms | 0 | 2.42% |

CPU includes the probe and its network worker. The GUI and separate peer are excluded. Both probes restored the three devices to 512 frames. These short local trials cannot predict a Windows peer, Wi-Fi conditions or long sessions.

To repeat, first check that the three virtual devices are idle at 48 kHz. This temporarily sets their block size to 256. Run the commands sequentially. The probe sends silence to HAL and uses internal test data.

```sh
BRIDGE_TEST_FLAT=1 BRIDGE_TEST_SEPARATE=1 BRIDGE_TEST_DEADLINE=1 BRIDGE_TEST_PEER_DEADLINE=1 bash Scripts/live_load.sh 20
BRIDGE_TEST_SEPARATE=1 BRIDGE_TEST_DEADLINE=1 BRIDGE_TEST_PEER_DEADLINE=1 bash Scripts/live_load.sh 20
```

The [original offline benchmark](Reports/pro-bench.txt) runs 11,250 blocks per condition back to back. Reproduce that mode with `BRIDGE_BENCH_CONTINUOUS=1 target/bench`. The [Preview 2 timing guide](Preview-2-testing.md) describes the new paced default. It requests user-initiated priority on its own thread. Core Audio controls the live callback policy. A wall-only miss means elapsed time exceeded budget while thread CPU remained below budget. Earlier runs saw intermittent wall-only stalls, including one 12.14 ms effects block with 0.053 ms of thread CPU during optimization. Keep these visible even when the next run passes. For paced simulations run `bash Scripts/paced.sh 256 flat` and `bash Scripts/paced.sh 256`.

## 256-frame release checks

At 48 kHz each 256-frame callback has 5.33 ms. These measurements used a real Mac with separate Bridge2Main, Bridge2Mix and Bridge2Voice callbacks, Pro EQ and localhost VBAN. The test sent silence to the devices and processed synthetic data internally. All three devices returned to their original 512 frames. No additional playback reserve was used. This does not measure the Windows PC, home network or acoustic latency.

| Swift compilation and AAC load | Main callbacks | Peak worker notification | RX interruptions |
|---|---:|---:|---:|
| [Ordinary scheduling](Reports/triple-ordinary-0.txt) | 8,796 | 34.860 ms | 3 |
| [Only Bridge prioritized](Reports/triple-ordinary-1.txt) | 8,778 | 0.028 ms | 2 |
| [Both ends prioritized](Reports/triple-load.txt) | 12,708 | 0.027 ms | 0 |
| [Both prioritized with two Apple effects](Reports/effect-stress.txt) | 11,745 | 0.029 ms | 0 |

The first two runs requested 45 seconds each. At the interruptions the first trace showed eight packets awaiting transmission. In the second trace eight packets were waiting at the peer. Both runs had zero Main overruns. The third and fourth runs requested 65 and 60 seconds respectively. Apple Dynamics reported 256 frames of processing latency, separate from playback reserve. These were development measurements before the partial-block change. Peak notification time can include an already busy worker. It is not an end-to-end measurement.

### Independent sender clock after the partial-block change

The peer sent synthetic input packets independently of outgoing traffic for 26 seconds per run. All three runs had zero Main overruns, sample discontinuities and missing sequence numbers.

| Sender grouping | Offset | Short reads | Unavailable frames | Recovery silence |
|---|---:|---:|---:|---:|
| [64 frames](Reports/split-even.txt) | −200 ppm | 0 | 0 | 0 |
| [512 frames](Reports/split-neg.txt) | −200 ppm | 3 | 245 | 0 |
| [512 frames](Reports/split-pos.txt) | +200 ppm | 0 | 0 | 0 |

The [final combined run](Reports/FinalLoad.txt) used the independent 64-frame sender at −200 ppm, two Apple effects with live alignment, three independent virtual devices, Swift compilation and AAC encoding. In 31.204 seconds there were 5,859 Main callbacks, zero overruns, zero underruns, no timestamp skips and zero added playback frames. Peak work was 0.225 ms and peak worker wake was 0.041 ms. The probe used 3.58% of one core and 9.89 MiB, excluding the GUI, peer and load jobs. Independent sender and receiver counters were sampled at different shutdown instants.

The slower burst sender left 5.10 ms of unavailable audio in total across three reads. A packet can arrive after the playback deadline even when every sequence number arrives. A 512-frame Windows device buffer does not establish how the PC spaces VBAN packets. The first table and the offset trials use different peer models. Older measurements below describe earlier builds.

## Which mode should I use?

Plus provides two independent virtual recording buses. Core saves processing time but has only one virtual recording bus. Pro is useful when you need a third virtual pair, more hardware or additional VBAN streams. In every mode the real-time mixer iterates only the selected input and bus lists. Queue storage is preallocated for the largest layout, so memory consumption does not scale down in proportion to the number of strips. No network worker starts if all links are off.

The installer adds six system-wide stereo devices. Inactive devices remain visible in Sound settings. Installing and restarting interrupts other audio applications. Switching modes in the installed mixer does not require a reinstall. Stop to switch. The program never automatically starts streaming on launch.

## Does bundling all three layouts cost CPU?

Only one mixer runs. Rust compiles specialized loops for Core, Plus and Pro and selects one per render block. The temporary bus buffer follows the selected size. The executable still contains all three paths and retains shared queues sized for the largest mode. This comparison isolates processing overhead. It does not compare SwiftUI memory, app launch time or the file size of three hypothetical standalone apps.

Before the shared effects update, Scripts/compare_modes.py compiled four optimized Rust engines. Three fixed builds call only one layout directly. The selectable one uses the runtime picker. Each pair used identical synthetic inputs, flat EQ and all available routes. Order alternated across ten trials per mode, each timing 11,250 blocks of 256 stereo frames at a nominal 48 kHz. These are medians of trial medians in microseconds per block.

| Active mode | Fixed | Selectable |
|---|---:|---:|
| Core | 13.08 | 13.04 |
| Plus | 26.54 | 26.25 |
| Pro | 44.58 | 44.48 |

There was no measurable median penalty in this test. Small differences in either direction should be treated as run-to-run variation. Reproduce with python3 Scripts/compare_modes.py under stable Rust and Apple Clang.

## Separate release benchmark

| Mode | Flat | Six active EQ bands | Clock conversion | Shared FX and multiband | Mapped sends and ducking |
|---|---:|---:|---:|---:|---:|
| Core | 13.38 / 28.04 | 19.92 / 28.42 | 22.08 / 31.42 | 18.33 / 28.00 | 16.29 / 23.46 |
| Plus | 26.21 / 38.29 | 39.79 / 60.88 | 40.83 / 57.29 | 36.79 / 54.62 | 33.54 / 47.92 |
| Pro | 42.96 / 65.00 | 65.75 / 109.92 | 66.25 / 95.58 | 59.54 / 86.46 | 55.58 / 84.62 |

Cells give median / p99 microseconds per 256-frame block at 48 kHz. Each synthetic load runs separately for 11,250 blocks. The last column uses alternating pre-fader and swapped sends with ducking keyed from Stereo 1. The nominal interval is 5,333 µs.

### Pro EQ stress

The optimized Apple Silicon path runs three consecutive active stereo filters per pass. The benchmark counts every wall-clock overrun. Each stress run covers 112,500 blocks. All durations below are in µs.

| Build | Median of trial medians | Overruns | Worst elapsed | CPU during worst block |
|---|---:|---:|---:|---:|
| Baseline | 107.62 | 2 | 14196.79 | 166.08 |
| First fused filter trial | 65.19 | 3 | 8459.62 | 87.08 |
| First full build | 65.12 | 1 | 34090.00 | 157.54 |
| Final release | 65.65 | 0 | 352.62 | 217.00 |

The release benchmark above also had one late Pro EQ block at 12,853 µs elapsed and 234 µs thread CPU. It is separate from the final 112,500-block stress run. The largest delays were predominantly off CPU. Faster filters leave more processing headroom but cannot guarantee that macOS schedules the thread on time. Runs are offline and do not measure physical device latency. The optional playback reserve mitigates some gaps at the cost of added latency. See FX & Player → Packets for actual Main render timings.

A separate paced test ran 1,125 blocks per condition. Without a latency-critical activity hint there were two late completions and zero work overruns. With the hint there were 18 late completions and two work overruns. This short comparison cannot establish causality. That earlier build did not enable the hint. The current app holds the activity while live audio runs. The harness is available as bash Scripts/paced.sh.

## Verified

- Compared the Apple Silicon three-stage EQ cascade against individual filters across six block lengths with independent left and right parameters and continuous state. Tested 1, 2, 3, 4 and 8 blocks of virtual output reserve using missing producer periods followed by starvation.
- Tested nonadjacent input and output channels, mono fold-down and overlapping selections. Wrote and reopened 2/4/6/8-channel WAVs, checking frame count, channel order, repeated lanes and silence.

- Eight send maps and polarity, pre-fader bypass and mute, sidechain response and release, invalid route rejection and persisted configuration. Script tests cover all three layouts, invalid ranges, protected VBAN returns and rollback of earlier macro steps.
- Synthetic Main callback duration, peak and over-budget counter. Real-device timing still needs a live session.

- Synthetic Core Audio buffer tests cover planar four-channel and interleaved eight-channel pair selection. The mixer test checks a Main hardware insert send, isolated return and mute.
- UDP loopback covers simultaneous audio and VBAN-MIDI, two messages per packet and duplicate rejection. Macro tests exercise press suppression, note-off, release actions and disabling network control.

- Tested a 6 dB player EQ boost at 1.5 kHz and isolation from the other channel and existing mix.

- Switched among all four shortcut banks in the Pro editor, including slot 32. Synthetic tests cover all 32 dispatch targets per mode via keyboard action and MIDI controller paths. OS shortcut conflicts and physical MIDI still require live testing.
- Tested compressor bypass, coefficient changes, scene persistence and malformed crossover rejection.

- PCM16 and PCM24 mono and stereo encoders, gap and duplicate detection, isolated wet returns, direct player level and routing, stereo-linked compression and optional configuration fields.

- All 95 ordinary input-to-bus combinations across three modes, plus Core A1/A2 mirroring. The digital return guard is separately tested.
- Concurrent synthetic UDP loopback with two incoming and two outgoing streams, including mono PCM24 and stereo PCM16. Format rejection and direct same-peer protection are implemented. No public or external endpoints used for these tests.
- Synthetic sample-rate conversion across 44.1, 48 and 96 kHz and simulated VBAN clock offsets near ±195 ppm. EQ center frequency and stereo sample limiting were tested.
- Scene serialization and validation, synthetic MIDI mapping, send trim, 1 ms channel delay, WAV record/playback and pause, seek, playlist advance and 16 equal-length input and bus recordings.
- Compiled SwiftUI app, mode selection and 64-cell Pro matrix. All six packaged plug-ins passed signature and UID lookup checks outside the live audio server.

The drivers have not been installed in this test. Live Core Audio streaming, physical MIDI, PC interoperability with this version, sleep recovery, sound quality and long-session performance remain unverified. Test before broadcast use. Stop other clients on the same port or choose a dedicated test port.

## Remaining differences

Bridge provides three layouts in one native macOS mixer. The following limits apply to the preview.

| Area | Current boundary |
|---|---|
| Routing | Independent physical L/R selection, mono, mapped pre/post sends and one hardware insert on Main. Live 5.1/7.1 groups link hardware pairs with group gain, mute and filtered LFE. Complete groups on one physical interface use synchronized queue publication and reads. Editable stereo upmix for either group. Live 2/4/6/8-channel composite hardware mapping uses processed bus channels on one interface. Direct process capture requires macOS 14.2 or later. |
| Processing | Original tone, dynamics, sidechain ducking, pitch and strip effects. Adjustable five-band crossovers and linked attack and release per bus. Optional 4× true-peak estimation and one stereo AUv2 or AUv3 effect per strip and bus. AUv3 custom views, generic parameter editors and startup plug-in delay compensation. Scalar settings and matching AU class-info presets with .aupreset import and export. Optional live latency updates. No certified peak measurement or proprietary VB-Audio DSP. |
| Networking | One receive per eligible physical strip and one transmit per independent bus. VBAN-MIDI channel voice TX and Note/CC and 14-bit pitch bend RX. 1–8 channels, six PCM formats, per-stream conversion and split receive groups. No SysEx, TEXT, FRAME or screen sharing. |
| Automation | 32 shortcuts per mode, MIDI learn, press and release triggers and up to 16 ordered actions per shortcut. Bounded scripts include exclusive solo, clear solos, relative changes, EQ, limiter, speaker placement, group controls, AU bypass and blend. Optional local Note/CC feedback uses the first step. Pitch bend fader/pan input and feedback support 14-bit positions. No full MacroButtons scripting language, dedicated motor surface protocol, external control server or Voicemeeter configuration import. |
| Transport | Interleaved 2/4/6/8-channel composite WAV, separate input and bus WAVs, playlists, pause, seeking and transport shortcuts. Direct bus routing with player gain. Dedicated six-band player EQ. No MP3 recording. |
| Devices | Core Audio only. Windows WDM, KS, MME and ASIO drivers are platform-specific. Optional reconnect waits for matching Core Audio UIDs. A failed restart needs manual intervention. Physical reconnect remains unverified. |

[BananaSplit's macOS implementation](https://github.com/LudaLunizz/BananaSplit/tree/57887aca78da2d50563f76fbd08afd3b52f4ff25/macos) was studied for device timing, scenes, recording and control design. No head-to-head timing comparison was performed.

## Bus processing build — offline measurements

At 48 kHz and 256 frames, the 5,333 µs budget applies to each block. The final release benchmark ran 11,250 blocks per test. Pro median / p99 times in µs were 41.17 / 67.88 flat, 63.46 / 96.92 with EQ, and 76.00 / 119.08 with true-peak detection on every bus. Each load ran separately without Audio Units. The limiter adds 12 frames to the signal path independently of CPU cost.

Plus and Pro limiting missed two and three deadlines respectively. The worst Pro limiting block took 19.90 ms elapsed and 0.31 ms thread CPU. An earlier EQ run had one 29.11 ms outlier. In a separate paced Pro EQ simulation, 23 of 1,125 completions were late without the activity hint and six were late with it. Two and one respectively exceeded the processing budget after waking. These results include scheduling stalls. Live dropout resistance is unverified.

Offline checks covered group gain and mute isolation, the LFE filter, intersample reconstruction, Apple effect rendering and dry blend, MIDI response values and script validation. Physical interfaces, controller feedback, Windows interoperability and live audio remain untested for this build.

## AUv2 and scheduling build

The release test passed nine Rust tests, the Core Audio patch checks, the Swift smoke suite and an in-process non-Apple AUv2 fixture. The fixture tested stereo output, reported latency, missing components and bypass after invalid samples or repeated slow renders. Apple effects exercised discovery, selection recall and silent warm-up. No commercial plug-in or live audio session was tested.

At 48 kHz and 256 frames the unpaced Pro median / p99 in microseconds was 42.17 / 61.04 flat, 63.46 / 93.75 with EQ and 74.83 / 112.92 with all true-peak limiters. None missed the deadline in 11,250 blocks each. The clock-conversion workload missed twice, including a block with 18.09 ms elapsed and 0.17 ms thread CPU. These workloads exclude external effects.

Paced Pro EQ results at 48 kHz, 1,125 blocks per row, with no live HAL devices or network traffic. Late completions include wake delay. Work overruns measure time after waking.

| Frames | Activity hint | Work overruns | Late completions |
|---|---|---:|---:|
| 256 | Off | 3 | 26 |
| 256 | On | 1 | 12 |
| 512 | Off | 0 | 3 |
| 512 | On | 2 | 4 |

These are single trials on a regular scheduled thread. The activity hint had mixed results. The 512-frame setting doubles one block from 5.33 to 10.67 ms. No buffer defaults changed. Reproduce with `bash Scripts/paced.sh` and `bash Scripts/paced.sh 512`. Check live timing and underruns before drawing conclusions about the real hardware.

## AUv3 and synchronized hardware groups

The 3.5 MB ad-hoc signed build passed the Rust suite, hardware patch tests, AUv2 and local AUv3 fixtures, editor construction, delayed dry bypass, cross-block compensation and Swift smoke checks. An interleaved producer update during four resampled pair reads produced identical output across the pairs. Automatic reserve growth, cap and reset were checked offline. No installed AUv3 effect was available. The process-local AUv3 test does not verify a third-party extension process, its custom editor or physical multichannel playback.

Pro at 48 kHz, 256 frames, median / p99 in µs without plug-ins: flat 41.08 / 65.96, EQ 63.17 / 92.75, true peak 75.21 / 113.42. All six unpaced Pro workloads completed 11,250 blocks each without a work overrun in this run.

| Paced EQ frames | Activity hint | Work overruns | Late completions out of 1,125 |
|---|---|---:|---:|
| 256 | Off | 0 | 3 |
| 256 | On | 0 | 6 |
| 512 | Off | 0 | 0 |
| 512 | On | 0 | 0 |

These simulations measure scheduled thread wake-up and work duration. They do not model the actual device callback, live extensions or network traffic. Recovery buffers protect subsequent output after a starvation event. They cannot make a late wake-up arrive on time. No fixed buffer size was changed.

## 256-frame playback and automation update

The 3.6 MB build primes a single playback block when the reserve is Automatic, recovery is on, the buffer is 256 frames and the external hardware insert is off. This adds 5.33 ms at 48 kHz. Explicit settings are preserved. The VBAN worker requests user-initiated QoS and coalesces pending wake notifications without adding a packet buffer.

Three paired Pro EQ trials at 48 kHz, 1,125 blocks per condition per trial, measured zero work overruns. With the latency activity hint enabled, the late completion counts were 3, 1 and 0. Without it they were 0, 0 and 0. Earlier trials varied in both directions. No completion exceeded two periods. The second threshold estimates available slack assuming a primed reserve. It does not measure device playback. The paced benchmark excludes live Core Audio and VBAN traffic. No conclusion about network scheduling or elimination of audible glitches follows from this simulation.

Unpaced Pro EQ measured 63.04 µs median and 87.33 µs p99 for 11,250 blocks. The regression suite covered reserve selection, playback through a missing block, exclusive solo, clear solos, insert bypass, true peak and recall of saved Apple low-pass controls.

## 256-frame timing and surround update

At 48 kHz the 256-frame budget is 5.33 ms. The optimized path skips inactive dynamics calculations while continuing to track levels and tone filters. Pro EQ measured 54.21 µs median and 73.21 µs p99, versus 63.04 and 87.33 µs in the preceding build. The flat median was 31.92 µs. All six unpaced Pro workloads finished within budget.

Three paced trials of 1,125 blocks per setting gave the following totals.

| Simulator scheduling | Late completions | Work overruns | Beyond one extra block |
|---|---:|---:|---:|
| Ordinary, no activity hint | 8 | 2 | 0 |
| Ordinary, latency hint | 6 | 1 | 1 |
| Time constraint plus latency hint | 0 | 0 | 0 |

Worst wake delay under the time constraint was 68.2 µs. The policy change is confined to the offline simulator. Core Audio controls scheduling in the app. The ordinary runs still showed stalls, with one completion beyond the estimated reserve. No live hardware or VBAN dropout guarantee follows. Main sample timestamp counters now distinguish skipped frames from long callback intervals.

Tests covered timestamp discontinuities, invalid map rejection, surround upmix with VBAN return protection, preserved B sends and playlist transport.

## Composite playback and reserve learning

Three 256-frame Pro EQ runs at 48 kHz, with 1,125 producer blocks per condition per run. Each completion timeline was replayed through the actual virtual B1 output queue using a steady simulated consumer. Counts exclude intentional priming.

| Simulator | Late completions | Work overruns | Silent blocks with one-block reserve |
|---|---:|---:|---:|
| Ordinary | 6 | 2 | 0 |
| Latency hint | 6 | 0 | 0 |
| Latency hint and time constraint | 0 | 0 | 0 |

The injected control produced one silent block with one block of reserve and none with two. Automatic reserve now remembers output recovery at stop for the next 256-frame session, per mixer layout. This can add playback latency. The render thread borrows interleaved Main stereo input directly. No Core Audio thread policy changes were made. Late scheduling remains possible. A queue simulation cannot establish physical or VBAN reliability.

Pro EQ median and p99 were 54.12 and 76.46 µs in the unpaced run. The 3.7 MB build also passed an offline eight-channel composite test using four synchronized hardware readers, duplicated lanes, silence, channel reversal and the original B3 output. Physical multichannel devices were not exercised.

## Driver continuity and high-resolution control update

The six virtual devices now track a continuous written sample interval. A missing 256-frame block clears only the requested output buffer. Previously the first such miss after writing could also clear 65,536 stereo frames. The allocation is touched on startup. DriverTest.c exercises the real callbacks offline with discontinuities, wraparound, mute and a stop/start cycle.

DriverBench.c ran 10,000 reads per condition per build, alternating writes with reads. Gap-read median / p99 fell from 5,250 / 9,250 ns to 83 / 125 ns on this Mac. These are microbenchmark times including clock access. They do not measure system wake-up latency. The driver needs the separately built package revision 3. All six expanded plug-ins passed local ad-hoc signature checks. The installer is unsigned and was not installed during this test.

Gain and pan changes now leave unchanged racks alone. CoreMIDI and VBAN-MIDI can drive 14-bit pitch bend assignments. The feedback encoder was tested for exact round trips at endpoints, center and fine increments. No external motorized controller was operated.

The final unpaced Pro EQ run measured 54.12 µs median and 88 µs p99. In the clock-conversion workload four blocks exceeded budget out of 11,250. The longest took 28.47 ms elapsed with 0.258 ms thread CPU.

At 48 kHz and 256 frames the final paced test had 3 late completions without the activity hint, 7 with the hint, and 0 with the hint plus the simulator-only time constraint (1,125 blocks per case). One startup block covered the first and third traces. The hint-only replay had three silent blocks using one startup block. The measured three-block reserve covered that trace at a cost of 16 ms. An earlier hint-only run had a 27.6 ms wake delay. An injected five-block deficit was independently measured and covered using five startup blocks. Actual scheduling remains variable. Live HAL, Windows and physical MIDI behavior were not measured.

## Playback recovery and AU preset recall

The VBAN worker now checks for pending sends before processing a receive burst and at eight-packet intervals. It sends one packet per ready stream per round. This limits queuing behind other traffic. The loopback test checks audio, MIDI and two outgoing streams. It does not measure the Windows network path.

At 48 kHz with 256 frames, Pro EQ took 53.83 µs median and 76.96 µs at p99 in the unpaced benchmark. In the first paced run of 1,125 blocks per policy, the ordinary thread had zero late completions. With the activity hint there were seven late completions and one work overrun. Replay lost one block with one block of startup reserve and none with two. Simulator-only time constraints had zero late completions. Core Audio controls live device scheduling.

The optional measured reserve covered injected five- and eight-block stalls on replay. It can add up to 42.67 ms at startup and remains off by default. The AU preset test saved, exported, imported and restored an Apple low-pass effect and rejected a mismatched effect. Third-party preset compatibility remains unverified.

The repeat recorded six late completions and one work overrun without the hint, one late completion with the hint and zero with simulator time constraints. Two-block replay had no silence after startup in all six measured traces.

## Fixed zero-reserve timing and EQ scripts

Two post-build Pro EQ runs at 48 kHz and 256 frames each measured 1,125 blocks per policy. The zero-reserve replay now disables adaptive growth and checks zero added frames. Older zero-startup replays allowed recovery to add latency. The first injected two-block gap in each log is a control and excluded below.

| Simulator policy | Late / 2,250 | Already late on entry | Combined wake and work | Replay silent blocks |
|---|---:|---:|---:|---:|
| Ordinary | 9 | 5 | 4 | 3 |
| Activity hint | 11 | 8 | 3 | 2 |
| Activity hint and simulator time constraint | 0 | 0 | 0 | 0 |

No render alone exceeded the period in these two runs. During a separate concurrent build the ordinary thread had seven late entries and one elapsed overrun with thread CPU under budget. The tests cannot identify a specific competing task or predict live Core Audio or VBAN reliability. The app keeps Core Audio scheduling. The zero-reserve setting does not change the VBAN jitter queue.

Pro clears 16 KiB of active bus samples per 256-frame block instead of 32 KiB. The reusable 32 KiB scratch area belongs to the mixer. Unpaced Pro EQ median was 53.54 µs and p99 was 80.46 µs. This is broadly similar to the prior build. No reduction in scheduler jitter has been established.

All three modes now support script control of per-side EQ frequency, Q, gain and shape plus linking and bypass. See GUIDE for examples.

## Core Audio at 256 frames under load

The new HAL test uses an actual Core Audio virtual output callback at 48 kHz. Each cycle runs synthetic signals, Pro EQ on sixteen channels, eight bus reads and a bidirectional localhost VBAN connection using the normal 64-frame TX packets and NQ 1 receiver. The same callback consumes the buses. Neither startup reserve nor adaptive growth is enabled. This exercises the engine and the OS scheduler independently of hardware clock drift. The output device receives silence. A separate local peer renames the outgoing stream and sends it back. All packets stay on localhost.

The callback plan now handles other inputs first, Main second and outputs last within a shared device. This fixes a one-cycle ordering problem on duplex configurations that registered an output before Main. Independent clocks still require buffering and drift correction. Interleaved stereo output now reads directly into the destination. Other layouts keep the conversion path.

The new Packets view distinguishes VBAN starvation from other device underruns. RX gaps count interruptions after playout starts. TX frames is the maximum queue depth sampled just before the network worker tries to send. A 256-frame render can normally enqueue 256 frames at once. Greater depth may reflect delayed service or mismatched packet and block lengths.

With compilation and AAC encoding, the native peer test observed two receive starvation events over 4,862 cycles. There were no Core Audio timestamp discontinuities, no late completions against the first callback cadence and no packet sequence gaps. Raising the network thread priority gave one and two starvation events in separate trials. The second priority run observed a 576-frame transmit queue. Bridge retains its original user-initiated worker priority. The runs cannot separate time in the local peer scheduler from time in the Bridge worker or predict a Windows LAN connection.

The script editor now includes a voice example and supports voice compression timing, threshold, noise, pitch, de-essing, high-pass filtering, echo, delay time and room controls in all layouts.

The final 60-second run overlapped a release build, automated tests and AAC encoding. Out of 11,653 callbacks the longest measured work took 0.181 ms, the largest positive phase deviation was 0.127 ms and there were zero missed cadence deadlines or sample timestamp skips. All 46,612 packets returned. One VBAN receive starvation occurred. Peak TX depth was 512 frames. The peer observed a longest interval of 11.943 ms. Those peaks are independent observations. No extra playback frames were added. See Reports/Live256.txt.

## Bridge2Main worker timing and shared effects

A macOS kqueue now handles UDP read readiness and the user event that signals queued audio. This removes a Unix datagram socket pair and the notification receive loop. The render callback still signals at most once per pending wake. No polling timer or extra playback reserve was introduced. The session peak measures elapsed time from starting the notification to collecting the user event. A busy worker can already be handling RX or TX while an event is pending.

Bridge2Main was idle at 48 kHz before each test and restored to 512 frames afterward. The new live probe uses that driver in place of the previous BridgePlayback driver. Runs exercise synthetic Pro EQ, localhost VBAN and an ideal bus consumer within one real Core Audio callback. The tests overlapped compilation and AAC encoding. The Windows PC, LAN, independent input and output device clocks and third-party plug-ins are outside the test.

| Requested duration | Blocks | Callback overruns | Cadence misses | VBAN RX underruns | Peak worker wake | Extra frames |
|---|---:|---:|---:|---:|---:|---:|
| 25 seconds | 4,854 | 0 | 0 | 0 | 8.294 ms | 0 |
| 60 seconds | 11,750 | 0 | 0 | 1 | 8.943 ms | 0 |

All 47,000 packets came back in the 60-second run. Peak processing was 0.162 ms. Peak TX queue depth was 512 frames. The longest interval observed by the peer was 13.435 ms. The measurements do not establish a reduction in underruns compared with the previous build. See Reports/Bridge2Main-60.txt.

All layouts now support macro control of shared effects, input sends and bus returns. Tests reject VBAN receive sends, invalid ranges and pre-fader bus returns. See GUIDE for the command list.

## Packaging check

The [two offline runs](Reports/PackagingBench.txt) used the same engine executable. Plus shared effects and multiband missed six deadlines in the first run. The longest block took 26.31 ms elapsed and 55.29 microseconds of thread CPU. In the repeat run its maximum was 150.75 microseconds with no late blocks. The difference is consistent with time spent off CPU. These runs cannot establish the cause or predict physical device dropouts.

## Amplura and Bridge Developer Preview 2

This is a source review of [Amplura at 7b37b37](https://github.com/amarsakore/Amplura/tree/7b37b3764bb30ac1020ec4bbbefdb2ca7c6b102a/Sources/Sound). No side-by-side CPU, memory or latency measurements were made.

| Area | Amplura approach | Bridge decision |
|---|---|---|
| App discovery | [SoundApps](https://github.com/amarsakore/Amplura/blob/7b37b3764bb30ac1020ec4bbbefdb2ca7c6b102a/Sources/Sound/SoundApps.swift#L35-L78) observes process membership and playback activity. | Monitor membership with one listener only while taps exist. Keep paused sources assigned. Coalesce events on the existing health tick, rescan after 30 quiet ticks and retry failed reads. If registration fails, scan every tick. |
| Browser audio | [Helper identity](https://github.com/amarsakore/Amplura/blob/7b37b3764bb30ac1020ec4bbbefdb2ca7c6b102a/Sources/Sound/SoundApps.swift#L98-L129) uses process responsibility and app bundle ancestry. | Bridge groups processes inside a supported running browser bundle, rejects ambiguous matches and updates process taps in place. Shared WebKit services remain unassigned to browsers. |
| Recovery | [MixEngine](https://github.com/amarsakore/Amplura/blob/7b37b3764bb30ac1020ec4bbbefdb2ca7c6b102a/Sources/Sound/MixEngine.swift#L530-L565) monitors stream progress. | With recovery enabled, Bridge checks Main progress every 250 ms. One second without advancement allows one recovery attempt. Ten seconds of steady progress rearm recovery. |
| Idle audio | [Amplura's audio path](https://github.com/amarsakore/Amplura#readme) can stop when playback goes idle. | Preserve the mixer clock for VBAN, recording, external inputs, effects and virtual outputs. Profile inactive strips independently before enabling any suspension. |

A standalone Core Audio probe observed both the start and exit of a silent playback process. With a registered listener and no changes, the scan gate requested one enumeration over 30 simulated health ticks. This measures enumeration frequency only. The change adds no render callback operations, dedicated timer or audio buffer.
