# Bridge Developer Preview 2 local test guide

Use the app-only build on Apple silicon. Quit the previous Bridge first. Save a copy of your scene before changing sources. The two builds share preferences.

## Route one application on macOS 14.2 or later

1. Play ordinary, unprotected audio in the source app. Stop the mixer and choose **Rescan apps and devices** from the Main menu. Apps with the same name show their bundle identifiers. An app assigned elsewhere shows its strip and cannot be selected twice.
2. Choose **App · [name]** on Main for an app-only setup, or on a hardware input strip alongside Bridge Main. For a driver-free test, use Main, turn unused inputs off and choose a physical A1 output. Match the mixer rate to the source clock.
3. Enable A1 on the selected strip. Changing sources clears sends. Keep monitoring volume low and avoid sending the signal back to its source.
4. Start Bridge and allow system audio recording if prompted. Verify the strip meter and fader affect only that app. Its normal output is muted during capture. Stop and check normal playback returns.
5. Try a second app on another strip. Verify independent mutes. Quit and reopen a source with recovery enabled and check it returns to its original strip.

Bridge groups embedded audio helpers under supported running browsers, including Chrome, Edge, Firefox, Brave and Safari. Each browser route covers all captured tabs and profiles sharing its bundle ID. Shared WebKit services outside the browser bundle can still be missing. Reselect the browser after upgrading if a saved scene referenced a helper directly.

Use `bash Scripts/helper_changes.sh` on macOS 14.2+ to create two silent playback processes and check that Bridge retains its aggregate device when one joins and leaves. This checks membership updates without measuring audio continuity. A missing source gets one extra health interval to return before normal device recovery.

## Menu bar and stream recovery

Click the Bridge icon and choose **Outputs** or **Inputs**. Use the speaker buttons to mute individual channels and the sliders to adjust gain in half-decibel steps. Changes share the main mixer's scene. **Mute all outputs** leaves individual mutes engaged until you clear them. Enable **Keep mixing when closed** to keep audio running when closing the main window.

When starting with automatic recovery enabled, Bridge samples the existing Main callback counter every 250 ms. The same timer keeps device checks near one second. One second without progress allows one restart. Ten seconds of continuous progress rearm it. During a pending Bluetooth switch the observation window resets. The timer runs in common run-loop modes so UI tracking can continue during monitoring. During recording or file playback, including pause, a clock stall shows a warning instead. Device loss still follows the existing full recovery path.

## App capture permissions

If silent, check system audio recording access in Privacy & Security and relaunch Bridge. When Main captures an app, reopen its menu in Plus or Pro and select **Skip Aux input** or **Skip Aux and Extra inputs** to avoid opening unused virtual inputs. This setting is saved with the scene and defaults to off. Existing virtual outputs remain available. A physical mic still requires microphone permission. System audio recording permission is separate.

To check recovery, disable the option and confirm the original Aux and Extra sends return. Selecting Bridge Main also restores these inputs. With the option enabled, confirm the corresponding strips show **Off** and a physical mic can still be selected independently.

## Bluetooth and microphone

Enable **Resume audio and VBAN when the same devices return** in Device recovery. Select a Bluetooth headset on A1. Start a call using the headset mic and end it. Check both transitions for audio return, correct pitch, meters, and stable routing. Disconnect and reconnect the same headset. With recovery enabled, a dedicated Bluetooth A1 using the default channel pair listens for rate and channel changes. A worker reads the output stream rate and channel count together. Notifications received during a read trigger one follow-up read. The main queue checks the session and device before preparing the converter outside the render callback. An existing kernel for the same ratio is reused with fresh playback state. A1 changes to it on the first complete mono or stereo buffer. Empty, incomplete and mismatched buffers leave the switch pending without consuming queued audio. The new converter can use unplayed audio mixed since preparation began, trimming excess to the normal target. Bridge does not stop and reopen A1 during this switch. The other routes keep running. If no matching callback arrives, the device health check falls back to full recovery after a 750 ms grace period. No additional audio frames are buffered. If the headset disappears, the format is unsupported or the device is shared, the mixer falls back to full recovery. It checks every 125 ms for the first second and once a second thereafter. Two matching scans are required. A changed device identity or incompatible custom patch may require manual reselection. Full recovery leaves recording and file playback stopped.

Test a physical mic with permission denied. Use the settings shortcut, allow Bridge under Microphone and press Start again. Relaunch if macOS requests it. Check revocation while running as well. Unsigned updates can prompt again.

Record macOS version, headset, sample rates, buffer size, interruption duration and any errors. The running process can retain the previous microphone authorization status after a change in Settings. Quit and reopen if access appears stale. Do not rely on the mixer detecting a permission change immediately.

## Repeatable live checks

Run `bash Scripts/live_routing.sh` on macOS 14.2 or later to launch two quiet, generated tone sources and a separate BridgeProbe. It uses the actual Desk startup, Core Audio taps and Rust mixer in Pro mode. Outputs A1 and B1 are metered independently. The probe does not install drivers, send VBAN, save raw audio or load the production scene. The tone sources use normal system playback before and after their taps are active.

With a Bluetooth headset connected, pass its exact system audio device name as the only argument. This enables the physical A1 output and opens the headset microphone with all its sends disabled. Allow microphone access for BridgeProbe when prompted. The test requests the microphone at 8 seconds, retries at 20 seconds and removes it at 35 seconds. Expect a brief interruption when the headset changes profile. The automatic headset checks expect a high-rate stereo profile and a lower-rate voice profile. The probe logs one-second meter samples and cumulative timing counters for each run in `target/live-routing.log`. A passing run checks sustained independent levels and render timing. It also fails if the sampled underrun counter is nonzero, including during a profile change. Diagnostics distinguish the headset mic, the second app and A1. It cannot certify what was heard at the earcups.

## Local observations

A 48 kHz, 256-frame app capture test used a real Bluetooth headset with 44.1 kHz stereo playback and 16 kHz mono call mode during concurrent Swift builds and AAC encoding. The original recovery path recorded two one-second samples of waiting per profile transition. The new path measures the interval from the first observed format mismatch to a healthy binding, sampled every 10 ms during the switch. A change during initial device startup may finish before the first poll. The fixture deliberately stops and restarts the mixer to add and remove the mic, so compare callback counts within each session. Source apps can also stop their own playback during a switch. The test sources restart their player when that happens. Bridge does not control playback in other applications.

In the permission test, denying BridgeProbe access blocked the mic route while app-only capture remained usable. Re-enabling access and relaunching the same probe restored the mic route. These checks cover an isolated test bundle. Verify the packaged app separately after an unsigned upgrade.

An unsigned rebuild can invalidate the system audio permission associated with the previous executable. In one local run, the first successful meter sample arrived 28 seconds into the test. The 50-second check correctly failed its duration threshold. Run `bash Scripts/live_routing.sh --reuse` with the same optional headset argument to measure the existing test build again without changing its signature. The probe exits after 75 seconds if startup stalls. A permission change can require a relaunch even if no prompt appears.

## Offline timing at 256 frames

After building with `bash Scripts/test.sh`, use `target/bench` for the paced offline test. It renders all 11,250 blocks in each of 18 workloads. The test thread requests a preemptible time constraint, works in batches of about 0.75 ms and waits between batches at the 48 kHz, 256-frame cadence. Each batch can include many blocks. The report retains wall and CPU times for every render and reports wake jitter, late batches and scheduling policy fallbacks separately. Total elapsed time includes the waits. This makes the test slower to finish but leaves Bridge's audio buffer, latency and callback policy unchanged.

Use `BRIDGE_BENCH_CONTINUOUS=1 target/bench` to render continuously, with no sleeps or batching. This mode uses ordinary time sharing at user-initiated QoS. The summary counts all blocks and separates wall-only overruns from CPU overruns. Trial runs with a higher priority, disabled time sharing, a latency-critical activity and a dedicated worker did not consistently reduce wall-only stalls under concurrent Swift compilation and AAC encoding. None of those scheduling changes are enabled. Run `bash Scripts/paced.sh 256` for one block per simulated callback. Compare results only within the same scheduling mode. These tests cannot guarantee a deadline under arbitrary OS load.

### Repeat the continuous stress test under load

From the repository root, run `python3 -B Scripts/continuous.py`. The runner builds the optimized engine and starts one four-job Swift compiler workload and one AAC encoder. Both repeat until the three continuous passes finish. Each pass runs 11,250 blocks in each of 18 conditions, for 607,500 blocks overall. Every render is timed, including the first cold render. The runner returns a failure on any missed deadline or incomplete pass. A lock keeps two copies of the synthetic workload from competing in this checkout.

Inspect `target/continuous-1.log` through `target/continuous-3.log`. The trace lines follow the same order as the workload summaries. Context switches, page faults and page-ins are totals for each condition and do not identify what caused an individual miss. CPU misses exceed 5.33 ms of thread execution. Wall-only misses exceed that time while using less thread CPU. The stress test neither changes live scheduling nor opens audio devices.

### Earlier local measurements before the continuous scheduling and in-place output changes

During two loaded offline runs, 405,000 renders across Core, Plus and Pro completed without a per-block overrun or a late batch. The runs took 38.6 and 52.5 seconds. The worst recorded wake delay was 92 µs. Two continuous comparison runs had eight wall-only misses and no CPU misses. Keep that mode available to reproduce sustained scheduler contention.

The zero-reserve, 48 kHz Pro EQ HAL test with two independent outputs and localhost VBAN ran for 4,873 main callbacks under load. The peak render time was 0.138 ms. The test recorded zero missed deadlines, timestamp skips, packet losses and underruns. Probe CPU was 2.64% of one core, excluding the separate peer and GUI.

Before the output change, the diagnostic trace recorded two A1 underruns and none on the mic or second app. After removing the fixed notification wait, two headset tests recorded zero underruns. Observed binding recovery to stereo took 507 and 692 ms. This is a format transition interruption, not a steady-state latency measurement. Different hardware, power states and system load can change the result.

### Local reliability build

At 48 kHz and 256 frames, the paced offline test completed 202,500 blocks across 18 workloads with zero overruns and zero late batches. Pro EQ peaked at 0.275 ms. Under concurrent Swift compilation and AAC encoding, the continuous test recorded one wall-only miss in 607,500 blocks. Plus EQ took 9.307 ms elapsed with 0.056 ms of thread CPU on that block. The strict continuous test therefore failed. These measurements cannot establish the cause of the wait or predict an audible dropout rate.

The simulated headset tests covered empty buffers, invalid channel counts, mismatched planar lengths, valid mono and stereo switches, and old-reader progress across queue counter wrap. A physical headset handoff and the new app picker still need a live check on this build.

### Rockerz 430 follow-up

A fresh BridgeProbe build missed the initial stereo checkpoint. The second app meter stayed at zero through second seven and microphone authorization was still pending at second twelve. Reusing the same binary, both the unloaded and loaded runs passed with 48 of 50 valid meter samples each. Both exercised 44.1 kHz stereo → 16 kHz mono → stereo at 256 mixer frames, with zero reported render overruns or sampled underruns. Observed return-to-stereo binding recovery took 668 ms unloaded and 630 ms during parallel Swift compilation and AAC encoding. Main advanced only three blocks during each observed return interval, so this test does not establish uninterrupted playback. The physical output was back at 44.1 kHz stereo after the test. The packaged app picker and fresh-install permissions remain separate checks.

### Asynchronous format read and limiter measurements

On the Rockerz 430, the synchronous format refresh once occupied the main queue for 283 ms. The updated probe reports HAL read and main queue preparation time separately. The 10 ms observation interval can miss short waits. Binding recovery does not measure acoustic latency.

At 48 kHz and 256 frames with concurrent Swift and AAC work, all 3,375 individual Pro EQ callbacks completed on time. Replay of the measured callbacks needed no extra reserve. The separate paced batch run had zero late batches across 6,239 batches and zero overruns across 202,500 renders. Continuous unpaced stress failed the strict threshold with six elapsed-time misses in 607,500 renders and zero thread CPU misses. The worst block took 16.75 ms elapsed and 0.082 ms on CPU. There were no page faults counted in the affected workloads.

In a separate back-to-back continuous comparison without background load, median quiet Pro true-peak render time went from 54.50 to 22.38 µs. The limiter keeps its existing 12-frame history. Blocks near the ceiling and active gain reduction still use the sample-by-sample calculation.

After the rebuilt probe obtained mic permission, both Rockerz 430 runs passed with 48 of 50 valid samples, zero reported render overruns and zero sampled underruns. Return to stereo took 520 ms unloaded and 638 ms under Swift and AAC load. Main queue preparation on those returns was 360 µs and 82 µs respectively. The previous loaded result was 630 ms. This pair of runs does not establish a repeatable improvement under load. The headset finished in 44.1 kHz stereo.

### Chrome and Safari under load

A local test bundle ran the Pro mixer at 48 kHz and 256 frames with VBAN and hardware sends off. Chrome played a local 400 Hz WAV into Main → A1. Safari played a 600 Hz WAV into Stereo 3 → B1. Swift release compilation and AAC encoding ran concurrently. The probe logged bus levels and counters without recording browser content.

Safari used the WebKit GPU executable in Apple's Safari-specific staged framework. Bridge now recognizes that exact service when Safari is running on the system. Generic WebKit GPU services remain excluded from this match. Other macOS versions, shared helpers and protected playback are unverified.

Two loaded runs recovered both signals about four seconds after the test closed its own HAL devices. The first run showed one late render and zero sampled underruns. A repeat showed zero late renders and one underrun immediately after fault injection. In the repeat, Safari mute left A1 near 0.001987 and Chrome mute left B1 near 0.000706. Mute all silenced both. Reducing A1 by 0.5 dB brought its peak to 0.001876, preserved through the restart. The test exercised the shared Tray view in a window. The follow-up test below covers the actual status item.

### Menu bar popover and faster recovery

A separate test bundle used the app’s SwiftUI MenuBarExtra and Tray, a minimal main window, a generated tone source and no VBAN or hardware sends. In Pro at 48 kHz and 256 frames, opening the status item presented a 346 × 438 point panel. Switching inputs and outputs, changing A1 gain by −0.5 dB and toggling mute affected the panel and metered audio. The panel remained visible through both loaded restarts. The status button was activated programmatically. The controls were exercised through macOS accessibility.

The fixture stopped its own HAL devices twice per run and sampled A1 every 50 ms until the signal returned. Both unloaded restarts took about 1.4 seconds. Both restarts under Swift compilation and AAC encoding took about 1.8 seconds and retained −0.5 dB. Earlier browser tests measured roughly four seconds at one-second resolution with two sources. These are different fixtures and measure recovery after a forced outage, not steady-state playback latency. No render code, reserve or audio frame sizes changed.
