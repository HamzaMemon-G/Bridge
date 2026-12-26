import AppKit
import AVFoundation

@main struct LiveRouting {
  static func wait(_ seconds: Double) {
    RunLoop.main.run(until: Date(timeIntervalSinceNow: seconds))
  }
  static func main() throws {
    _ = NSApplication.shared
    setbuf(stdout, nil)
    // Bound the test even if HAL waits indefinitely for a permission prompt.
    DispatchQueue.global().asyncAfter(deadline: .now() + 75) { _exit(124) }
    let id = Bundle.main.bundleIdentifier!
    if id.hasSuffix(".tone") || id.hasSuffix(".other") {
      let second = id.hasSuffix(".other")
      let engine = AVAudioEngine()
      let node = AVAudioPlayerNode()
      engine.attach(node)
      let format = AVAudioFormat(standardFormatWithSampleRate: 48000, channels: 2)!
      engine.connect(node, to: engine.mainMixerNode, format: format)
      let b = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 48000)!
      b.frameLength = 48000
      for c in 0..<2 {
        for i in 0..<48000 {
          b.floatChannelData![c][i] = Float(sin(Double(i) * Double.pi / (second ? 40 : 60))) * (second ? 0.0005 : 0.002)
        }
      }
      node.volume = 0
      node.scheduleBuffer(b, at: nil, options: .loops)
      try engine.start()
      node.play()
      wait(4)
      node.volume = 1
      for _ in 0..<1040 {
        wait(0.05)
        if !engine.isRunning || !node.isPlaying {
          print("Source stopped, restarting playback")
          node.stop()
          node.scheduleBuffer(b, at: nil, options: .loops)
          try engine.start()
          node.play()
        }
      }
      node.stop()
      engine.stop()
      return
    }
    let d = Desk()
    d.mode = .pro
    var scene = d.mode.initial()
    scene.devices = Array(repeating: "Off", count: 16)
    scene.reconnect = true
    let uid = CaptureSource.prefix + id + ".tone"
    guard let source = CaptureSource.discover().first(where: { $0.port.uid == uid }) else {
      print("Missing test source"); exit(2)
    }
    scene.devices[3] = source.port.name
    scene.pins = [3:uid]
    scene.channels[3].mask = 1
    let secondUID = CaptureSource.prefix + id + ".other"
    guard let other = CaptureSource.discover().first(where: { $0.port.uid == secondUID }) else {
      print("Missing second test source"); exit(2)
    }
    scene.devices[2] = other.port.name
    scene.pins?[2] = secondUID
    scene.channels[2].mask = 8
    let headset = CommandLine.arguments.dropFirst().first
    d.scan()
    let mic = d.ports.first { $0.name == headset && supports($0.id,1) != 0 }
    if let headset {
      guard let out = d.ports.first(where: { $0.name == headset && supports($0.id,0) != 0 }),
        mic != nil else { print("Headset unavailable"); exit(3) }
      scene.devices[5] = out.name
      scene.pins?[5] = out.uid
    }
    d.config = scene
    d.start()
    var stereoBefore = false, call = false, stereoAfter = false
    var good = 0, lastGood = 0, overruns: UInt64 = 0
    // Poll only in the fixture. Measure how long the observed output format
    // differs from the active HAL binding, not Bluetooth acoustic latency.
    var mismatch: TimeInterval?
    var blocksAtChange: UInt64 = 0
    var pendingSince: TimeInterval?
    var restarted = false
    var hadUnderrun = false
    for i in 1...50 {
      if let mic, [8, 20, 35].contains(i) {
        d.stop()
        d.config.devices[1] = i == 35 ? "Off" : mic.name
        d.config.pins?[1] = i == 35 ? nil : mic.uid
        d.config.channels[1].mask = 0
        d.start()
      }
      if headset != nil && ((8...13).contains(i) || (35...41).contains(i)) {
        let end = ProcessInfo.processInfo.systemUptime + 1
        repeat {
          wait(0.010)
          let now = ProcessInfo.processInfo.systemUptime
          if d.recovering { restarted = true }
          if headsetSwitching() != 0 {
            if pendingSince == nil { pendingSince = now }
          } else if let start = pendingSince {
            print("Observed wait for matching A1 callback ms", Int((now - start) * 1000))
            pendingSince = nil
          }
          if d.running && healthy() == 0 && mismatch == nil {
            mismatch = now
            blocksAtChange = renderMetric(11)
          } else if let start = mismatch, d.running && healthy() != 0 {
            let blocks = renderMetric(11)
            print("Binding recovered in ms", Int((now - start) * 1000),
                  "Main blocks before and after", blocksAtChange, blocks)
            if blocks < blocksAtChange { restarted = true }
            mismatch = nil
          }
        } while ProcessInfo.processInfo.systemUptime < end
      } else {
        wait(1)
      }
      let formats = d.ports.filter { $0.name == headset }.map {
        portFormat($0.id, supports($0.id,1)) & 0xffffffff
      }
      if traffic(3) != 0 {
        if !hadUnderrun || [10, 19, 34, 37, 50].contains(i) {
          print("Underruns at", i, "mic", device_underruns(1), "app", device_underruns(2),
                "A1", device_underruns(5))
        }
        hadUnderrun = true
      }
      let a = meter(5,0), b = meter(8,0)
      overruns = max(overruns, renderMetric(3))
      if d.running && healthy() != 0 && renderMetric(2) == 5333333
        && abs(a - 0.002) < 0.0003 && abs(b - 0.0005) < 0.0001 {
        good += 1
        lastGood = i
        if formats.contains(where: { $0 >= 44100 }) {
          if i < 8 { stereoBefore = true }
          if i > 35 { stereoAfter = true }
        } else if i >= 8 && i < 35 && !formats.isEmpty { call = true }
      }
      print(i, d.status, formats, AVCaptureDevice.authorizationStatus(for:.audio).rawValue,
            a, b, d.running ? healthy() : 0, renderMetric(11), renderMetric(3), renderMetric(2),
            renderMetric(4), renderMetric(6), traffic(3))
    }
    d.stop()
    guard !hadUnderrun, !restarted, mismatch == nil, good >= (headset == nil ? 44 : 30), lastGood >= 49, overruns == 0, headset == nil || (stereoBefore && call && stereoAfter)
    else { print("FAIL", good, overruns, stereoBefore, call, stereoAfter); exit(1) }
    print("PASS two independent app routes at 256 frames, valid samples", good)
  }
}
