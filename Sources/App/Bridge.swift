import AVFoundation
import Combine
import CoreAudio
import SwiftUI

enum Brand {
  static let signal = Color(.sRGB, red: 1, green: 104 / 255, blue: 69 / 255)
  static let carbon = Color(.sRGB, red: 22 / 255, green: 25 / 255, blue: 23 / 255)
  static let paper = Color(.sRGB, red: 245 / 255, green: 243 / 255, blue: 235 / 255)
  // Use cached masks at native scale. No vector parsing during rendering.
  static func mask(_ sizes: [Int], points: CGFloat) -> NSImage {
    let size = NSSize(width: points, height: points)
    let image = NSImage(size: size)
    for pixels in sizes {
      if let url = Bundle.main.url(forResource: "Splice" + String(pixels), withExtension: "png"),
        let data = try? Data(contentsOf: url), let rep = NSBitmapImageRep(data: data)
      {
        rep.size = size
        image.addRepresentation(rep)
      }
    }
    image.isTemplate = true
    return image
  }
  static let toolbar = mask([64], points: 32)
  static let tray = mask([20, 40], points: 20)
}
let mint = Color(red: 0.45, green: 0.94, blue: 0.64)
let gold = Color(red: 1, green: 0.71, blue: 0.29)
let blue = Color(red: 0.38, green: 0.8, blue: 1)
let bus = ["A1", "A2", "A3", "B1", "B2", "A4", "A5", "B3"]

struct Channel: Codable, Equatable {
  var db = 0.0, pan = 0.0, low = 0.0, mid = 0.0, high = 0.0, gate = 0.0, comp = 0.0
  var mute = false, solo = false, mono = false
  var mask = 0
  var extra: Rack? = nil
  func apply(_ i: Int, _ hardware: Bool, refreshRack: Bool = true) {
    if refreshRack { rack.apply(i) }
    func gain(_ v: Double) -> Float { Float(pow(10, v / 20)) }
    control(
      UInt(i), db <= -60 ? 0 : gain(db), Float(pan),
      (mute ? 1 : 0) + (solo ? 2 : 0) + (mono ? 4 : 0) + (hardware ? 8 : 0), Int32(mask), gain(low),
      gain(mid), gain(high), gate == 0 ? 0 : gain(-70 + gate * 5), Float(comp))
  }
}
struct SceneData: Codable, Equatable {
  var channels =
    [Channel(mask: 16), Channel(), Channel(), Channel(mask: 8), Channel(mask: 8)]
    + Array(repeating: Channel(), count: 5) + [
      Channel(), Channel(), Channel(mask: 128), Channel(), Channel(), Channel(),
    ]
  var devices = [
    "VBAN", "Off", "Off", "Bridge Main 2ch", "Bridge Aux 2ch", "Off", "Off", "Off",
    "Bridge Mix 2ch", "Bridge Voice 2ch", "Off", "Off", "Bridge Extra 2ch", "Off", "Off",
    "Bridge Stream 2ch",
  ]
  var local = "", peer = "", rx = "6980", tx = "6980", input = "Mic", output = "Laptop"
  var rate = 48000, buffer = 256, nq = 1, quality = 0
  var adaptive: Bool?
  var prioritizeNetwork: Bool?
  var softenNetworkGaps: Bool?
  var wantsNetworkDeadline: Bool { buffer == 256 && prioritizeNetwork == true }
  mutating func selectLowLatency() {
    buffer = 256
    adaptive = false
    reserveBlocks = 0
    prioritizeNetwork = true
  }
  var compensate: Bool?
  var followFrames: Int?
  var alignmentMode: Int {
    get {
      if compensate == false { return -1 }
      guard let frames = followFrames, frames == 8192 || frames == 192000 else { return 0 }
      return frames
    }
    set {
      compensate = newValue != -1
      followFrames = newValue > 0 ? newValue : nil
    }
  }
  var reserveBlocks: Int?
  var learnedBlocks: Int?
  var coverMeasuredGaps: Bool?
  var measured256: Int?
  var measuredRate: Int?
  var liveOutput: LiveOutput?
  var matrixOut: LiveOutput {
    get { liveOutput ?? LiveOutput() }
    set { liveOutput = newValue }
  }
  var recoveryFrames: UInt32 {
    reserveBlocks == 0 || adaptive == false ? 0 : UInt32(clamping: buffer)
  }
  var learning: Bool { buffer == 256 && adaptive != false && !patch.insert && reserveBlocks == nil }
  mutating func learnReserve(_ added: Int) {
    guard learning, added >= 256 else { return }
    learnedBlocks = min(3, min(3, max(1, learnedBlocks ?? 1)) + added / 256)
  }
  var startupFrames: Int {
    let observed =
      coverMeasuredGaps == true && measuredRate == rate ? min(8, max(1, measured256 ?? 1)) : 1
    let automatic = learning ? max(observed, min(3, max(1, learnedBlocks ?? 1))) : 0
    return min(8, max(0, reserveBlocks ?? automatic)) * buffer
  }
  var spatial: Field?
  var units: [Int: InsertAU]?
  var hardware: Patch?
  var pins: [Int: String]?
  var skipAppLoopbacks: Bool?
  var appMain: Bool { pins?[3]?.hasPrefix(CaptureSource.prefix) == true }
  func skipsInput(_ i: Int) -> Bool {
    (i == 4 || i == 12) && skipAppLoopbacks == true && appMain
  }
  var reconnect: Bool?
  var expansion: MixTools?
  var wires: [Int: Wire]?
  var links: [Int: Endpoint]?
  var receive = false, send = false
}
struct AudioPort: Identifiable, Hashable {
  let id: Int32
  let name: String
  let uid: String
  static func match(_ list: [AudioPort], _ name: String, _ pin: String?) -> AudioPort? {
    // Keep old driver names and saved routes usable across the display rename.
    let aliases = ["Main", "Aux", "Mix", "Voice", "Extra", "Stream"]
    let role = pin == nil && name.hasPrefix("Bridge") ? aliases.first {
      name == "Bridge \($0) 2ch" || name == "Bridge2\($0) 2ch"
    } : nil
    let matches = list.filter { port in
      guard !port.uid.isEmpty else { return false }
      if let pin { return port.uid == pin }
      if let role, port.uid == "Bridge2\(role)2ch_UID" { return true }
      return port.name == name
    }
    return matches.count == 1 ? matches.first : nil
  }
}
struct StreamProgress {
  private var last: UInt64?
  private var advancedAt = 0.0
  private var healthySince: Double?
  private var retried = false
  enum Action { case none, restart, warn }

  mutating func resetObservation() {
    last = nil
    healthySince = nil
  }

  mutating func check(_ blocks: UInt64, canRestart: Bool,
                      now: Double = ProcessInfo.processInfo.systemUptime) -> Action {
    if last != blocks {
      last = blocks
      advancedAt = now
      if healthySince == nil { healthySince = now }
      if let since = healthySince, now - since >= 10 { retried = false }
      return .none
    }
    healthySince = nil
    guard now - advancedAt >= 1 else { return .none }
    guard canRestart && !retried else { return .warn }
    retried = true
    resetObservation()
    return .restart
  }
}

final class Desk: ObservableObject {
  private var progress = StreamProgress()
  @Published var alignmentWarning = ""
  var lastReport: SessionReport?
  @Published var mode = Mode.last
  @Published var config = Mode.last.load() {
    didSet {
      #if !SMOKE
        for i in config.channels.indices
        where config.channels[i] != oldValue.channels[i]
          || (i == 0 && config.devices[0] != oldValue.devices[0])
        {
          config.channels[i].apply(
            i, i == 0 && config.devices[0] != "VBAN",
            refreshRack: config.channels[i].extra != oldValue.channels[i].extra)
        }
        if config.expansion != oldValue.expansion { config.tools.apply() }
        if config.spatial != oldValue.spatial || config.units != oldValue.units {
          config.updatePro(mode)
        }
        if running && config.liveOutput != oldValue.liveOutput { config.matrixOut.apply(mode) }
        remote.feedback(config)
        pendingSave?.cancel()
        let item = DispatchWorkItem { [weak self] in self?.persist() }
        pendingSave = item
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3, execute: item)
      #endif
    }
  }
  var pendingSave: DispatchWorkItem?
  private var timer: Timer?
  private let capture = AppCapture()
  private var sources = [CaptureSource]()
  @Published var microphoneBlocked = false
  private var usingMicrophone = false
  private var generation = 0
  private var startingHAL = false
  private var deferredStop: String?
  static func needsMicrophone(_ selected: [Int: AudioPort]) -> Bool {
    selected.contains { isInput($0.key) && !$0.value.uid.hasPrefix(CaptureSource.prefix) }
  }
  func checkPermission(_ required: Bool, completion: @escaping (Bool) -> Void) {
    guard required else { completion(true); return }
    switch AVCaptureDevice.authorizationStatus(for: .audio) {
    case .authorized: completion(true)
    case .notDetermined: AVCaptureDevice.requestAccess(for: .audio, completionHandler: completion)
    default: completion(false)
    }
  }
  func persist() {
    UserDefaults.standard.set(try? JSONEncoder().encode(config), forKey: mode.key("scene"))
  }
  private var outputListener: AudioObjectPropertyListenerBlock?
  private var watchedOutput: AudioObjectID = 0
  private var readingOutput = false
  private var outputDirty = false
  private static var outputProperties: [AudioObjectPropertyAddress] {
    [AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyNominalSampleRate,
                                mScope: kAudioObjectPropertyScopeGlobal, mElement: 0),
     AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyStreamConfiguration,
                                mScope: kAudioObjectPropertyScopeOutput, mElement: 0)]
  }
  private func unwatchOutput() {
    readingOutput = false
    outputDirty = false
    guard let listener = outputListener else { return }
    for var property in Self.outputProperties {
      AudioObjectRemovePropertyListenerBlock(watchedOutput, &property, .main, listener)
    }
    outputListener = nil
    watchedOutput = 0
  }
  private func watchOutput() {
    let device = headsetOutput()
    guard device != 0, config.reconnect == true, config.patch.custom?[5] == nil,
          config.patch[pair: 5] == 0, config.matrixOut.width == 0 else { return }
    let token = generation
    let listener: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
      guard let d = self, token == d.generation, d.running else { return }
      d.refreshOutput()
    }
    outputListener = listener
    watchedOutput = device
    for var property in Self.outputProperties {
      AudioObjectAddPropertyListenerBlock(device, &property, .main, listener)
    }
    refreshOutput()
  }
  private func refreshOutput(checkHealth: Bool = false) {
    let device = watchedOutput
    guard device != 0, config.reconnect == true else { return }
    if readingOutput { outputDirty = true; return }
    readingOutput = true
    let token = generation
    // HAL may block during profile negotiation. Only pass the device ID
    // across queues. A stop or restart invalidates the outstanding result.
    DispatchQueue.global(qos: .userInitiated).async { [weak self] in
      #if SMOKE
        let start = ProcessInfo.processInfo.systemUptime
      #endif
      let format = headsetFormat(device)
      #if SMOKE
        let readTime = ProcessInfo.processInfo.systemUptime - start
      #endif
      DispatchQueue.main.async { [weak self] in
        guard let d = self, d.running, token == d.generation, device == d.watchedOutput else { return }
        d.readingOutput = false
        let again = d.outputDirty
        d.outputDirty = false
        guard d.config.reconnect == true else { return }
        #if SMOKE
          let started = ProcessInfo.processInfo.systemUptime
        #endif
        let result = refreshHeadset(device, format, Int32(d.config.rate), Int32(d.config.buffer))
        #if SMOKE
          if result != 0 {
            print("A1 rebind", result, "HAL read µs", Int(readTime * 1e6),
                  "main preparation µs", Int((ProcessInfo.processInfo.systemUptime - started) * 1e6))
          }
        #endif
        if again {
          d.refreshOutput(checkHealth: checkHealth)
        } else if result < 0 || (checkHealth && result == 0 && headsetSwitching() == 0 && healthy() == 0) {
          d.stop("Headset changed")
          d.waitForDevices()
        }
      }
    }
  }
  func watch() {
    timer?.invalidate()
    progress.resetObservation()
    var nextHealth = 0.0
    // Only sample the existing block counter on fast ticks. HAL queries,
    // process discovery and UI publication keep their one-second cadence.
    let interval = config.reconnect == true ? 0.25 : 1.0
    let clockTimer = Timer(timeInterval: interval, repeats: true) { [weak self] _ in
      guard let d = self, d.running else { return }
      let now = ProcessInfo.processInfo.systemUptime
      if d.readingOutput || headsetSwitching() != 0 {
        d.progress.resetObservation()
        return
      }
      if now >= nextHealth {
        nextHealth = max(nextHealth + 1, now + 0.875)
        d.checkDevices()
        guard d.running, !d.readingOutput else { return }
      }
      let warning = "Main audio clock stalled • Stop and restart when ready"
      let safe = d.config.reconnect == true && !d.recorder.active && !d.player.playing && !d.player.paused
      switch d.progress.check(renderMetric(11), canRestart: safe, now: now) {
      case .restart:
        d.stop("Restarting stalled audio clock")
        d.waitForDevices()
        return
      case .warn: if d.status != warning { d.status = warning }
      case .none:
        if d.status == warning { d.status = "Engine live" }
      }
    }
    clockTimer.tolerance = 0.01
    timer = clockTimer
    RunLoop.main.add(clockTimer, forMode: .common)
  }
  private func checkDevices() {
    if self.usingMicrophone && AVCaptureDevice.authorizationStatus(for: .audio) != .authorized {
      self.stop("Microphone access lost • Grant access and retry or relaunch")
      self.microphoneBlocked = true
      return
    }
    let devicesOK = healthy() != 0
    if !devicesOK && self.watchedOutput != 0 && self.config.reconnect == true {
      self.refreshOutput(checkHealth: true)
      return
    }
    if !devicesOK || self.capture.changed {
      let recover = self.config.reconnect == true
      self.stop("Device changed • reconnect and restart")
      if recover { self.waitForDevices() }
      return
    }
    if self.config.alignmentMode > 0 {
      let code = min(unit_refresh(0), unit_refresh(1))
      let warning =
        code == -70003
        ? "AU delay exceeds the live range • stop and check alignment"
        : (code < 0 ? "Could not read AU latency • previous timing retained" : "")
      if self.alignmentWarning != warning {
        if !warning.isEmpty {
          self.status = warning
        } else if self.status == self.alignmentWarning {
          self.status = "Running"
        }
        self.alignmentWarning = warning
      }
    }
    if let i = self.mode.active.first(where: { unit_error(UInt($0)) != 0 }) {
      self.status = "Effect bypassed • " + labels[i] + " (" + String(unit_error(UInt(i))) + ")"
    }
    let summary =
      "RX  \(traffic(0))     TX  \(traffic(1))     Rejected  \(traffic(2))     Underruns  \(traffic(3))"
    if stats != summary { stats = summary }
  }
  private var latencyActivity: NSObjectProtocol?
  private var termination: NSObjectProtocol?
  init() {
    #if !SMOKE
      termination = NotificationCenter.default.addObserver(
        forName: NSApplication.willTerminateNotification, object: nil, queue: .main
      ) { [weak self] _ in self?.stop() }
    #endif
  }
  let recorder = Recorder()
  let player = Player()
  let plugins = PlugIns()
  let remote = Remote()
  @Published var copyFX: Channel?
  @Published var scenes = Mode.last.snapshots()
  func recall(_ channels: [Channel]) {
    if let next = normalizedScene(channels) { config.channels = next }
  }
  func normalizedScene(_ channels: [Channel]) -> [Channel]? {
    guard channels.count == 10 || channels.count == 16 else { return nil }
    var next = channels
    if next.count == 10 { next += mode.initial().channels.suffix(6) }
    for i in next.indices where next[i].rack.sends.count == 5 { next[i].rack.sends += [0, 0, 0] }
    if config.devices[0] == "VBAN" { next[0].mask &= ~8 }
    return next
  }
  @Published var ports = [AudioPort]()
  @Published var recovering = false
  @Published var running = false
  @Published var pending = false
  @Published var status = "Choose devices and VBAN settings"
  @Published var stats = ""
  var locked: Bool { running || pending || recovering }
  func scan(binding: Bool = false) {
    if !binding { sources = CaptureSource.discover() }
    var found = (0..<scanDevices()).map {
      AudioPort(id: $0, name: String(cString: deviceName($0)), uid: String(cString: deviceUID($0)))
    }
    if binding { capture.bind(&found) }
    ports = found
  }
  func choices(_ i: Int) -> [AudioPort] {
    if i == 3 {
      return [AudioPort(id: -3, name: "Bridge Main 2ch", uid: "")] + sources.map(\.port)
    }
    var options = [AudioPort(id: -1, name: "Off", uid: "")]
    if physical(i) { options.append(AudioPort(id: -2, name: "VBAN", uid: "")) }
    if physical(i) { options += sources.map(\.port) }
    return options
      + ports.filter {
        !$0.uid.isEmpty && !$0.uid.hasPrefix(CaptureSource.prefix)
          && !$0.name.hasPrefix("Bridge") && supports($0.id, isInput(i) ? 1 : 0) != 0
      }
  }
  func label(_ p: AudioPort) -> String {
    if p.uid.hasPrefix(CaptureSource.prefix) {
      return sources.filter { $0.port.name == p.name }.count > 1
        ? p.name + " • " + String(p.uid.dropFirst(CaptureSource.prefix.count)) : p.name
    }
    return ports.filter { $0.name == p.name }.count > 1 ? p.name + " • " + p.uid : p.name
  }
  func otherStrip(_ uid: String, excluding index: Int) -> Int? {
    guard uid.hasPrefix(CaptureSource.prefix) else { return nil }
    return mode.inputs.first { $0 != index && config.pins?[$0] == uid }
  }
  func resolve(binding: Bool = false) -> [Int: AudioPort]? {
    var result = [Int: AudioPort]()
    for i in mode.ports where !config.skipsInput(i) {
      let name = config.devices[i]
      if name == "Off" || name == "VBAN" { continue }
      let pin = config.pins?[i]
      if !binding, let pin, pin.hasPrefix(CaptureSource.prefix) {
        guard (physical(i) || i == 3), !(config.patch.insert && i == 1) else {
          status = "Select an app on Main or a free hardware input"
          return nil
        }
        guard otherStrip(pin, excluding: i) == nil else {
          status = name + " • Choose this app on only one strip"
          return nil
        }
        guard let source = sources.first(where: { $0.port.uid == pin }) else {
          status = name + " • Open the app, play audio and rescan"
          return nil
        }
        result[i] = source.port
        continue
      }
      guard let port = AudioPort.match(ports, name, pin) else {
        // With a process clock on Main, absent optional loopbacks are not required.
        if config.appMain,
           [4, 8, 9, 12, 15].contains(i), name.hasPrefix("Bridge ") { continue }
        status = "Missing or ambiguous • " + name + " • reconnect, install drivers or reselect"
        return nil
      }
      guard !result.contains(where: { $0.value == port && config.patch.conflict(i, $0.key) }) else {
        status = "Choose distinct hardware channels in VBAN → Hardware patch"
        return nil
      }
      result[i] = port
    }
    if config.patch.insert && (result[1] == nil || result[6] == nil) {
      status = "Insert needs Stereo 2 and A2 hardware"
      return nil
    }
    let map = config.matrixOut
    if map.width > 0 {
      guard map.valid(mode), !config.patch.insert, config.field.pairs == 0, let device = result[5],
        mode.speakers.prefix(map.width / 2).allSatisfy({
          result[$0] == device && config.patch.sides($0, Int(channelCount(device.id, 0))).right >= 0
        })
      else {
        status =
          "Composite needs consecutive A buses on one interface • check Buses and Hardware patch"
        return nil
      }
    }
    return result
  }
  func waitForDevices() {
    recovering = true
    status = "Waiting for original devices • Stop cancels"
    var stable: [Int: AudioPort]?
    var formats = [Int: UInt64]()
    var checks = 0
    let retry = Timer(timeInterval: 0.125, repeats: true) { [weak self] timer in
      guard let d = self, d.recovering else {
        timer.invalidate()
        return
      }
      checks += 1
      if checks >= 8 { timer.fireDate = Date(timeIntervalSinceNow: 1) }
      d.scan()
      var observed = [Int: UInt64]()
      guard let selected = d.resolve(), selected.allSatisfy({ i, port in
        if port.id < 0 { return true }
        let format = portFormat(port.id, isInput(i) ? 1 : 0)
        observed[i] = format
        return format != 0
      }) else {
        stable = nil
        d.status = "Waiting for original devices • Stop cancels"
        return
      }
      guard stable == selected, formats == observed else {
        stable = selected
        formats = observed
        return
      }
      timer.invalidate()
      d.recovering = false
      d.start(resuming: true)
    }
    timer = retry
    RunLoop.main.add(retry, forMode: .common)
  }
  func sync() {
    config.updatePro(mode)
    config.tools.apply()
    layout(UInt32(mode.rawValue))
    for (i, ch) in config.channels.enumerated() {
      ch.apply(i, i == 0 && config.devices[0] != "VBAN")
    }
    UserDefaults.standard.set(try? JSONEncoder().encode(config), forKey: mode.key("scene"))
  }
  func stop(_ message: String = "Stopped") {
    // Never tear down an IOProc while Core Audio is still starting it.
    if startingHAL {
      deferredStop = message
      status = "Stopping when Core Audio returns…"
      return
    }
    timer?.invalidate()
    timer = nil
    recovering = false
    unwatchOutput()
    let sessionConfig = config
    if running && config.buffer == 256 && !config.patch.insert {
      let need = mode.outputs.map { Int(reserve_needed(UInt($0))) }.max() ?? 0
      if need > 0 {
        let previous = config.measuredRate == config.rate ? config.measured256 ?? 0 : 0
        config.measured256 = max(previous, (need + 255) / 256)
        config.measuredRate = config.rate
      }
    }
    if running && config.learning {
      let extra = mode.outputs.map { Int(reserve_added(UInt($0))) }.max() ?? 0
      if extra >= 256 { config.learnReserve(extra) }
    }
    persist()
    remote.endNetwork()
    player.stop()
    closeDevices()
    capture.close()
    ports.removeAll { $0.uid.hasPrefix(CaptureSource.prefix) }
    usingMicrophone = false
    generation += 1
    if running { lastReport = SessionReport(sessionConfig, mode) }
    alignmentWarning = ""
    if let token = latencyActivity {
      ProcessInfo.processInfo.endActivity(token)
      latencyActivity = nil
    }
    pending = false
    plugins.close()
    recorder.stop()
    finish()
    running = false
    status = message
    stats = ""
  }
  func start(resuming: Bool = false) {
    guard !locked else { return }
    if !resuming { progress = StreamProgress() }
    microphoneBlocked = false
    scan()
    let s = config
    guard let rx = UInt16(s.rx), let tx = UInt16(s.tx), rx > 0, tx > 0 else {
      status = "Check UDP ports"
      return
    }
    guard let chosen = resolve() else { return }
    pending = true
    let token = generation
    let required = Self.needsMicrophone(chosen)
    let apps = sources.filter { chosen.values.contains($0.port) }
    if required { status = "Checking microphone access…" }
    checkPermission(required) { ok in
      DispatchQueue.main.async { [self] in
        guard pending, token == generation else { return }
        guard ok else {
          pending = false
          microphoneBlocked = true
          status = "Allow microphone access and retry • Relaunch Bridge if still blocked"
          return
        }
        plugins.load(s, mode) { [self] failure in
          guard token == generation else { return }
          pending = false
          if let failure = failure {
            stop(failure)
            return
          }
          if let error = capture.prepare(apps) { stop(error); return }
          usingMicrophone = required
          scan(binding: true)
          var pinned = config
          var pins = pinned.pins ?? [:]
          for (i, port) in chosen {
            pins[i] = port.uid
            pinned.devices[i] = port.name
          }
          pinned.pins = pins
          config = pinned
          guard let selected = resolve(binding: true) else {
            stop(status)
            return
          }
          s.updatePro(mode)
          if let error = s.prepareUnits(mode, plugins) {
            stop(error)
            return
          }
          let code = setupNetwork(s, rx, tx)
          if code != 0 {
            stop()
            status =
              [
                "", "Enter the PC IPv4 address", "Use distinct stream names of 1–16 bytes",
                "Check local IP and port • another app may be using it", "Network unavailable",
                "Check the VBAN channel patch and quality for this layout",
                "Split receivers need distinct channels and matching rate and NQ",
              ][Int(code)]
            return
          }
          sync()
          s.matrixOut.apply(mode)
          output_reserve(UInt32(s.startupFrames))
          adaptive_reserve(s.recoveryFrames)
          main_insert(s.patch.insert ? 1 : 0)
          for i in mode.ports {
            let name = s.devices[i]
            if name == "Off" || name == "VBAN" { continue }
            if chosen[i] == nil { continue }
            guard let port = selected[i] else {
              stop("Device unavailable")
              return
            }
            let sides = s.patch.sides(i, Int(channelCount(port.id, isInput(i) ? 1 : 0)))
            let code = openDevice(
              Int32(i), port.id, Int32(s.rate), Int32(s.buffer), Int32(clamping: sides.left),
              Int32(clamping: sides.right))
            if code != 0 {
              stop(
                name + " • "
                  + [
                    "", "Unsupported format", "Match sample rate in Audio MIDI Setup",
                    "Buffer unavailable", "Cannot start device",
                  ][Int(code)])
              return
            }
          }
          let n = max(s.field.pairs, s.matrixOut.width / 2)
          if !s.patch.insert && (2...4).contains(n) && mode.speakers.count >= n {
            let ids = mode.speakers.prefix(n)
            if let device = selected[5],
              ids.allSatisfy({
                selected[$0] == device
                  && s.patch.sides($0, Int(channelCount(device.id, 0))).right >= 0
              })
            {
              hardware_group(UInt32(n))
            }
          }
          latencyActivity = ProcessInfo.processInfo.beginActivity(
            options: [.latencyCritical, .userInitiatedAllowingIdleSystemSleep],
            reason: "Bridge live audio")
          // Starting a process tap can wait for system audio permission.
          // Keep the UI responsive and serialize teardown with startup.
          pending = true
          startingHAL = true
          status = apps.isEmpty ? "Starting audio…" : "Starting app audio • Check system audio access"
          DispatchQueue.global(qos: .userInitiated).async { [self] in
            let started = startDevices() != 0
            DispatchQueue.main.async { [self] in
              startingHAL = false
              pending = false
              if let message = deferredStop {
                deferredStop = nil
                stop(message)
                return
              }
              guard started else {
                stop(apps.isEmpty ? "Cannot start patched devices" : "Check system audio access and retry")
                return
              }
              running = true
              remote.beginNetwork(s.patch)
              watch()
              status = "Engine live"
              watchOutput()
            }
          }
        }
      }
    }
  }
}
struct Key: View {
  var text: String, on: Bool, color: Color
  var action: () -> Void
  init(_ t: String, _ v: Bool, _ c: Color, _ a: @escaping () -> Void) {
    text = t
    on = v
    color = c
    action = a
  }
  var body: some View {
    Button(action: action) {
      Text(text).font(.system(size: 11, weight: .bold, design: .rounded)).frame(
        maxWidth: .infinity, minHeight: 23
      ).foregroundStyle(on ? Color.black : Color(white: 0.78)).background(
        on ? color : Color(white: 0.24), in: RoundedRectangle(cornerRadius: 5)
      ).contentShape(Rectangle())
    }.buttonStyle(.plain)
  }
}
struct Dial: View {
  var title: String
  @Binding var value: Double
  var range: ClosedRange<Double>
  @State var initial: Double?
  var body: some View {
    VStack(spacing: 4) {
      ZStack {
        Circle().fill(Color(white: 0.09))
        Circle().trim(from: 0, to: 0.75).stroke(Color(white: 0.32), lineWidth: 3).rotationEffect(
          .degrees(135))
        Circle().trim(from: 0, to: 0.75 * fraction).stroke(Brand.signal, lineWidth: 3)
          .rotationEffect(
            .degrees(135))
        Capsule().fill(.white).frame(width: 2, height: 9).offset(y: -8).rotationEffect(
          .degrees(270 * fraction - 135))
      }.frame(width: 29, height: 29).contentShape(Rectangle()).gesture(
        DragGesture(minimumDistance: 1).onChanged { v in
          if initial == nil { initial = value }
          value = max(
            range.lowerBound,
            min(
              range.upperBound,
              (initial ?? value) - Double(v.translation.height)
                * (range.upperBound - range.lowerBound) / 140))
        }.onEnded { _ in initial = nil }
      ).onTapGesture(count: 2) { value = 0 }
      Text(initial == nil ? title : String(format: "%.1f", value)).font(
        .system(size: 10, weight: .medium, design: .monospaced)
      ).foregroundStyle(.secondary)
    }.frame(maxWidth: .infinity).help(
      title + " • " + String(format: "%.1f", value) + " • Drag vertically, double-click to reset")
  }
  var fraction: Double { (value - range.lowerBound) / (range.upperBound - range.lowerBound) }
}
struct Meter: View {
  let id: Int, live: Bool
  @ViewBuilder var body: some View {
    if live { bars.onReceive(Self.ticks) { _ in update() } } else { bars }
  }
  // One connection for all live strips. No scheduled work while stopped.
  private static let ticks = Timer.publish(every: 0.07, tolerance: 0.007, on: .main, in: .common)
    .autoconnect().share()
  @State private var levels = SIMD2<Double>.zero
  static func next(_ previous: Double, peak: Float) -> Double {
    let decay = previous > 0.001 ? previous * 0.82 : 0
    guard peak > 0.001 else { return decay }
    return max(decay, min(1, 1 + log10(Double(peak)) / 3))
  }
  private var bars: some View {
    HStack(spacing: 2) {
      ForEach(0..<2, id: \.self) { c in
        GeometryReader { g in
          LinearGradient(
            colors: [.green, mint, .yellow, .red], startPoint: .bottom, endPoint: .top
          ).mask(alignment: .bottom) { Rectangle().frame(height: g.size.height * levels[c]) }
            .background(Color.black.opacity(0.6))
        }
      }
    }.frame(width: 13)
  }
  private func update() {
    let previous = levels
    let next = SIMD2(Self.next(previous.x, peak: meter(UInt(id), 0)),
                     Self.next(previous.y, peak: meter(UInt(id), 1)))
    if next != previous { levels = next }
  }
}
struct Fader: View {
  @Binding var db: Double
  var color: Color
  func position(_ v: Double) -> Double { v >= 0 ? (12 - v) / 48 : 0.25 - v / 80 }
  var body: some View {
    GeometryReader { g in
      let h = g.size.height - 26
      ZStack {
        Capsule().fill(.black.opacity(0.8)).frame(width: 5)
        ForEach([12, 6, 0, -6, -12, -24, -36, -48, -60], id: \.self) { v in
          HStack(spacing: 5) {
            Rectangle().fill(v == 0 ? color : .gray).frame(width: 9, height: 1)
            Spacer()
            Text(v == -60 ? "∞" : String(v)).font(.system(size: 8, design: .monospaced))
              .foregroundStyle(.secondary)
          }.offset(y: h * (position(Double(v)) - 0.5))
        }
        RoundedRectangle(cornerRadius: 4).fill(Brand.paper)
          .frame(width: 26, height: 26)
          .overlay(Rectangle().fill(Brand.carbon).frame(height: 2))
          .offset(y: h * (position(db) - 0.5))
      }.frame(maxWidth: .infinity, maxHeight: .infinity).contentShape(Rectangle()).gesture(
        DragGesture(minimumDistance: 0).onChanged { v in
          let p: Double = max(0, min(1, (Double(v.location.y) - 13) / Double(h)))
          db = p < 0.25 ? 12 - p * 48 : (0.25 - p) * 80
        }
      ).onTapGesture(count: 2) { db = 0 }
    }.frame(width: 46).help("Drag to adjust level • Double-click for unity")
  }
}
struct Strip: View {
  let i: Int, live: Bool
  var mode: Mode
  var protected: Set<Int>
  @Binding var ch: Channel
  var color: Color { ch.color(i) }
  var body: some View {
    VStack(spacing: 9) {
      if isInput(i) {
        HStack {
          Dial(title: "LOW", value: $ch.low, range: -12...12)
          Dial(title: "MID", value: $ch.mid, range: -12...12)
          Dial(title: "HIGH", value: $ch.high, range: -12...12)
        }
        Divider()
        HStack {
          Dial(title: "COMP", value: $ch.comp, range: 0...10)
          Dial(title: "GATE", value: $ch.gate, range: 0...10)
          Dial(title: "PAN", value: $ch.pan, range: -1...1)
        }
        Divider()
      } else {
        Text(mode == .core && ch.rack.name.isEmpty ? (i == 5 ? "A" : "B") : ch.title(i))
          .lineLimit(1).font(.headline).foregroundStyle(color)
      }
      HStack(spacing: mode == .core ? 16 : 5) {
        Meter(id: i, live: live).id(live)
        Fader(db: $ch.db, color: color)
        if isInput(i) {
          VStack(spacing: 7) {
            ForEach(mode.bits, id: \.self) { j in
              let locked = protected.contains(j)
              Key(
                mode.name(j), !locked && ch.mask & (1 << j) != 0,
                hardwareBus(j) ? Brand.signal : Brand.paper
              ) {
                ch.mask ^= 1 << j
              }
              .disabled(locked).opacity(locked ? 0.3 : 1).help(
                locked ? "Return protected" : "Route to " + bus[j])
            }
          }.frame(width: mode == .core ? 64 : 37)
        }
      }
      Button(ch.db <= -60 ? "−∞ dB" : String(format: "%+.1f dB", ch.db)) { ch.db = 0 }.font(
        .system(size: 11, weight: .medium, design: .monospaced)
      ).buttonStyle(.plain).foregroundStyle(color)
      if isInput(i) {
        HStack {
          Key("MONO", ch.mono, blue) { ch.mono.toggle() }
          Key("SOLO", ch.solo, gold) { ch.solo.toggle() }
        }
      } else {
        Key("MONO", ch.mono, blue) { ch.mono.toggle() }
      }
      Key("MUTE", ch.mute, .red) { ch.mute.toggle() }
    }
  }
}
struct SettingsPanel: View {
  @State private var page = 0
  @ObservedObject var d: Desk
  @Environment(\.dismiss) var dismiss
  func options(_ label: String, _ binding: Binding<Int>, _ items: [Int]) -> some View {
    Picker(label, selection: binding) { ForEach(items, id: \.self) { Text(String($0)).tag($0) } }
  }
  var body: some View {
    VStack(alignment: .leading, spacing: 15) {
      HStack {
        Text("Audio & network").font(.title3.bold())
        Spacer()
        Text("\(d.mode.title)  ·  \(d.config.rate) Hz  ·  \(d.config.buffer) frames")
          .monospacedDigit().foregroundStyle(.secondary)
      }
      Picker("Audio & network", selection: $page) {
        Text("VBAN").tag(0)
        Text("Channels").tag(1)
        Text("Hardware").tag(2)
        Text("MIDI").tag(3)
        Text("Timing").tag(4)
      }.pickerStyle(.segmented).labelsHidden()
      Form {
        switch page {
        case 0:
          Section("Network • VBAN audio") {
            TextField("Peer IPv4", text: $d.config.peer)
            TextField("Local IPv4", text: $d.config.local, prompt: Text("Automatic"))
            Toggle("Receive on input 1", isOn: $d.config.receive).disabled(
              d.config.devices[0] != "VBAN")
            TextField("Incoming stream", text: $d.config.input)
            TextField("Local UDP port", text: $d.config.rx)
            Toggle("Transmit " + d.mode.name(3), isOn: $d.config.send)
            TextField("Outgoing stream", text: $d.config.output)
            TextField("Remote UDP port", text: $d.config.tx)
          }
          Links(d: d)
        case 1:
          StreamOptions(d: d)
        case 2:
          PatchPanel(d: d)
          Section("Device recovery") {
            Toggle(
              "Resume audio and VBAN when the same devices return",
              isOn: Binding(get: { d.config.reconnect ?? false }, set: { d.config.reconnect = $0 }))
            Text(
              "A dedicated Bluetooth A1 can switch profiles in place. Full recovery waits for two matching scans and leaves recording and file playback stopped. Stop cancels recovery."
            )
          }
        case 3:
          MIDIPanel(d: d)
        default:
          timing
        }
      }.id(page).formStyle(.grouped).disabled(d.locked)
      HStack {
        Text(
          d.locked
            ? "Stop the engine to edit settings."
            : "Use a trusted LAN. VBAN streams are unencrypted."
        )
        .foregroundStyle(.secondary)
        Spacer()
        Button("Done") { dismiss() }.keyboardShortcut(.defaultAction)
      }
    }.padding(22).frame(width: 650, height: 636)
  }
  @ViewBuilder var timing: some View {
    Section("Engine") {
      options("Sample rate (Hz)", $d.config.rate, [44100, 48000, 96000])
      options("Virtual device buffer", $d.config.buffer, [64, 128, 256, 512, 1024])
      Button("Use 256 frames, prioritize VBAN and turn off extra reserve") {
        d.config.selectLowLatency()
      }
    }
    Section("VBAN delivery") {
      options("Receive quality", $d.config.nq, [0, 1, 2, 3, 4])
      options("Send quality", $d.config.quality, [0, 1, 2])
      Toggle(
        "Prioritize VBAN delivery at 256 frames",
        isOn: Binding(
          get: { d.config.prioritizeNetwork == true }, set: { d.config.prioritizeNetwork = $0 })
      )
      Text(
        "Requests a deadline for one audio stream each way. Extra streams, rate conversion or MIDI input use ordinary scheduling. Check FX & Player → Packets for status. May increase power use."
      ).font(.caption)
      Toggle(
        "Soften receive interruptions without lookahead",
        isOn: Binding(
          get: { d.config.softenNetworkGaps != false }, set: { d.config.softenNetworkGaps = $0 }
        ))
    }
    Section("Playback") {
      Picker(
        "Extra output reserve",
        selection: Binding(
          get: { d.config.reserveBlocks ?? -1 },
          set: { d.config.reserveBlocks = $0 < 0 ? nil : $0 })
      ) {
        Text("Automatic").tag(-1)
        Text("Off").tag(0)
        ForEach([1, 2, 3, 4, 5, 6, 7, 8], id: \.self) { k in
          Text(
            String(
              format: "%d blocks • +%.1f ms", k,
              1000 * Double(k * d.config.buffer) / Double(d.config.rate))
          ).tag(k)
        }
      }
      if d.config.reserveBlocks != 0 {
        Toggle(
          "Auto reserve after underruns • up to two extra blocks",
          isOn: Binding(get: { d.config.adaptive != false }, set: { d.config.adaptive = $0 }))
      }
      Text(
        "Startup reserve • \(d.config.startupFrames) frames (+\(String(format:"%.2f",1000*Double(d.config.startupFrames)/Double(d.config.rate))) ms). At 256 frames, automatic reserve starts with one block when enabled. Playback reserve does not change VBAN buffering."
      )
      if d.config.learning {
        Toggle(
          "Cover measured virtual playback gaps on next start • up to eight blocks",
          isOn: Binding(
            get: { d.config.coverMeasuredGaps == true },
            set: { d.config.coverMeasuredGaps = $0 }))
        if d.config.coverMeasuredGaps == true {
          Text(
            String(
              format:
                "Maximum startup reserve %.2f ms. Based on the worst observed gap at this rate in this layout.",
              2_048_000 / Double(d.config.rate)))
        }
      }
      if let need = d.config.measured256, d.config.buffer == 256,
        d.config.measuredRate == d.config.rate, !d.config.patch.insert
      {
        Text(
          "Largest virtual output gap • estimated \(need) blocks to cover the gap. Manual reserve is capped at eight blocks."
        )
        HStack {
          let target = min(need, 8)
          Button(
            String(
              format: "Use %d blocks (+%.2f ms)", target,
              256000 * Double(target) / Double(d.config.rate))
          ) { d.config.reserveBlocks = target }
          Button("Dismiss estimate") { d.config.measured256 = nil }
        }
      }
      if (d.config.learnedBlocks ?? 1) > 1 {
        Button("Reset learned playback reserve") {
          d.config.learnedBlocks = nil
          d.config.measured256 = nil
        }
      }
    }
  }
}
struct Console: View {
  @State private var proOpen = false
  @State private var toolsOpen = false
  @ObservedObject var d: Desk
  @AppStorage("appearance") var theme = 0
  @AppStorage("backgroundMix") var backgroundMix = false
  var panel: Color {
    [
      Color(white: 0.158), Color(red: 0.09, green: 0.15, blue: 0.22),
      Color(red: 0.20, green: 0.12, blue: 0.16), .black,
    ][theme]
  }

  @State var settings = false
  @State var matrix = false
  @State var showKeys = false
  @State var inspector = false
  @State var showScenes = false
  @State var index = 0
  func chooser(_ i: Int) -> some View {
    Menu {
      ForEach(d.choices(i)) { port in
        let used = d.otherStrip(port.uid, excluding: i)
        Button(d.label(port) + (used.map { " • On " + d.config.channels[$0].title($0) } ?? "")) {
          let s = port.name
          let pin: String? = port.uid.isEmpty ? nil : port.uid
          if (physical(i) || i == 3) && (s != d.config.devices[i] || pin != d.config.pins?[i]) {
            d.config.channels[i].mask = 0
            d.config.channels[i].rack.wet = nil
            d.config.channels[i].rack.mapping = nil
          }
          if pin != d.config.pins?[i] {
            d.config.patch[pair: i] = 0
            d.config.patch.select(i, nil)
            if i == 1 || i == 6 { d.config.patch.insert = false }
          }
          var pins = d.config.pins ?? [:]
          pins[i] = pin
          d.config.pins = pins
          d.config.devices[i] = s
          if pin?.hasPrefix(CaptureSource.prefix) == true {
            d.status = "Enable a send such as A1 • Capture mutes the app’s original output"
          }
          if i == 0 {
            d.config.channels[0].mask &= ~8
            if s != "VBAN" { d.config.receive = false }
          }
        }.disabled(used != nil)
      }
      if physical(i) || i == 3 {
        Divider()
        Button("Rescan apps and devices") { d.scan() }
      }
      if i == 3 && d.config.appMain && d.mode != .core {
        Toggle(d.mode == .pro ? "Skip Aux and Extra inputs" : "Skip Aux input",
          isOn: Binding(get: { d.config.skipAppLoopbacks == true },
                        set: { d.config.skipAppLoopbacks = $0 }))
      }
    } label: {
      Text(
        (d.config.patch.insert && (i == 1 || i == 6) ? (i == 1 ? "RETURN • " : "SEND • ") : "")
          + (AudioPort.match(d.ports, d.config.devices[i], d.config.pins?[i]).map(d.label)
            ?? d.config.devices[i])
      ).lineLimit(1)
    }.disabled(d.locked).help(d.config.devices[i])
  }
  var consoleWidth: CGFloat {
    min(
      d.mode == .pro ? 1860 : d.mode == .core ? 1070 : 1196,
      (NSScreen.main?.visibleFrame.width ?? 1240) - 32)
  }
  var masterWidth: CGFloat { d.mode == .pro ? 572 : d.mode == .core ? 310 : 354 }
  var inputWidth: CGFloat {
    let count = CGFloat(d.mode.inputs.count)
    return max(148, (consoleWidth - 26 - 22 - masterWidth - count * 6) / count)
  }
  func input(_ i: Int) -> some View {
    VStack(spacing: 11) {
      Button {
        index = i
        inspector = true
      } label: {
        Label(d.config.channels[i].title(i), systemImage: "slider.horizontal.3").lineLimit(1).font(
          .system(size: 12, weight: .bold)
        ).foregroundStyle(d.config.channels[i].color(i))
      }.buttonStyle(.plain).help("Channel studio")
      if physical(i) || i == 3 {
        chooser(i).frame(height: 25)
      } else {
        Text((i == 4 ? "Aux" : "Extra") + (d.config.skipsInput(i) ? " • Off" : "")).font(.callout).frame(
          height: 25)
      }
      Strip(
        i: i, live: d.running, mode: d.mode,
        protected: Set(d.mode.bits.filter { d.config.blocked(i, $0) }),
        ch: $d.config.channels[i])
    }.padding(11).frame(width: inputWidth).background(panel, in: RoundedRectangle(cornerRadius: 9))
  }
  var body: some View {
    VStack(spacing: 10) {
      HStack(spacing: 7) {
        Image(nsImage: Brand.toolbar).renderingMode(.template).foregroundStyle(Brand.signal)
          .accessibilityHidden(true)
        Text("Bridge").font(.system(size: 23, weight: .bold)).tracking(-0.6).foregroundStyle(
          Brand.paper)
        Spacer()
        Text("\(String(d.config.rate)) Hz    /    \(d.config.buffer) frames").font(
          .system(.caption, design: .monospaced)
        ).foregroundStyle(.secondary)
        PlayButton(player: d.player, live: d.running, rate: d.config.rate)
        Tape(mode: d.mode, rec: d.recorder, live: d.running, rate: d.config.rate)
        Button("Matrix") { matrix = true }.keyboardShortcut("r")
        Button("Studio") { inspector = true }.keyboardShortcut("e")
        Button("Scenes") { showScenes = true }.keyboardShortcut("k")
        Menu {
          Picker("Appearance", selection: $theme) {
            Text("Graphite").tag(0)
            Text("Midnight").tag(1)
            Text("Plum").tag(2)
            Text("Black").tag(3)
          }
          Toggle("Keep mixing when closed", isOn: $backgroundMix)
          Button("Mute all outputs") {
            for i in d.mode.outputs { d.config.channels[i].mute = true }
          }
        } label: {
          Image(systemName: "paintpalette")
        }.frame(width: 54).help("Appearance and behavior")
        Button("Keys") { showKeys = true }
        Button("VBAN") { settings = true }
        Button {
          d.scan()
        } label: {
          Image(systemName: "arrow.clockwise")
        }.disabled(d.locked).help("Rescan devices")
        Button {
          if d.locked { d.stop() } else { d.start() }
        } label: {
          Text(d.locked ? "Stop" : "Start").fontWeight(.semibold)
            .foregroundStyle(d.locked ? Color.white : Brand.carbon)
            .frame(width: 60, height: 28)
            .background(
              d.locked ? Color(red: 0.73, green: 0.12, blue: 0.16) : Brand.signal, in: Capsule())
        }.buttonStyle(.plain).disabled(d.pending)
      }.controlSize(.large).padding(.horizontal, 5)
      HStack(spacing: 12) {
        HStack(spacing: 2) {
          ForEach(Mode.allCases) { m in
            let selected = d.mode == m
            Button {
              index = 0
              d.change(m)
            } label: {
              Text(m.title).fontWeight(.medium).monospacedDigit()
                .foregroundStyle(selected ? Brand.carbon : Brand.paper)
                .frame(maxWidth: .infinity, minHeight: 23)
                .background(
                  selected ? Brand.signal : Color.clear, in: RoundedRectangle(cornerRadius: 5)
                )
                .contentShape(Rectangle())
            }.buttonStyle(.plain).accessibilityAddTraits(selected ? .isSelected : [])
          }
        }.padding(2).background(Color.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 7))
          .frame(width: 310).disabled(d.locked).help(
            "Stop before switching. Each mode has separate settings.")
        Button("Buses") { proOpen = true }
        Button("FX & Player") { toolsOpen = true }
        Text("\(d.mode.inputs.count) inputs    /    \(d.mode.outputs.count) buses").font(
          .system(.caption, design: .monospaced)
        ).foregroundStyle(.secondary)
        Spacer()
        if d.mode == .pro {
          Text("Scroll across for all strips or open Matrix").foregroundStyle(.secondary)
        }
      }.padding(.horizontal, 5)
      ScrollView(.horizontal) {
        HStack(spacing: 6) {
          ForEach(d.mode.inputs, id: \.self) { i in input(i) }
          VStack(alignment: .leading, spacing: 8) {
            Text("HARDWARE OUT").font(.caption.bold()).foregroundStyle(Brand.signal)
            ForEach(d.mode.speakers, id: \.self) { i in
              HStack {
                Text(busName(i)).font(.caption.bold()).foregroundStyle(Brand.signal)
                chooser(i).frame(maxWidth: .infinity)
              }
            }
            Text(
              d.mode == .core
                ? "A1 + A2 share A    •    B   Mix"
                : d.mode == .pro
                  ? "B1   Mix      B2   Voice      B3   Stream" : "B1   Mix      B2   Voice"
            ).font(.caption).foregroundStyle(gold)
            Divider()
            Text("MASTER SECTION").font(.caption.bold()).foregroundStyle(.secondary)
            HStack(spacing: 7) {
              ForEach(d.mode.outputs, id: \.self) { i in
                Strip(
                  i: i, live: d.running, mode: d.mode,
                  protected: Set(d.mode.bits.filter { d.config.blocked(i, $0) }),
                  ch: $d.config.channels[i]
                ).frame(width: (masterWidth + 7) / CGFloat(d.mode.outputs.count) - 7).contextMenu {
                  Button("Edit " + busName(i)) {
                    index = i
                    inspector = true
                  }
                }
              }
            }
          }.frame(width: masterWidth).padding(11)
            .background(
              panel, in: RoundedRectangle(cornerRadius: 9))
        }.frame(height: d.mode == .pro ? 582 : 512)
      }
      HStack {
        Circle().fill(d.running ? mint : gold).frame(width: 8, height: 8)
        Text(d.status)
        if d.microphoneBlocked {
          Button("Microphone Settings") {
            if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone") {
              NSWorkspace.shared.open(url)
            }
          }
        }
        Spacer()
        Text(d.stats).monospacedDigit().foregroundStyle(.secondary)
      }.font(.callout).padding(.horizontal, 5)
    }.padding(13).frame(
      width: consoleWidth,
      height: d.mode == .pro ? 732 : 666
    ).background(Brand.carbon).tint(Brand.signal)
      .background {
        ForEach(0..<32, id: \.self) { k in
          Button("") { d.remote.execute(k, keyboard: true) }.keyboardShortcut(
            KeyEquivalent(Character(String(k % 8 + 1))), modifiers: BindingSlot.modifiers[k / 8]
          ).frame(width: 0, height: 0).opacity(0)
        }
      }
      .onAppear {
        d.remote.desk = d
        d.remote.load(d.mode)
        if !d.locked { d.scan(); d.sync() }
      }
      .sheet(isPresented: $proOpen) { ProPanel(d: d) }
      .sheet(isPresented: $toolsOpen) { ToolPanel(d: d) }
      .sheet(isPresented: $matrix) { RoutingPanel(d: d) }
      .sheet(isPresented: $inspector) { Inspector(d: d, index: index) }
      .sheet(isPresented: $showScenes) { Scenes(d: d) }
      .sheet(isPresented: $showKeys) { Macros(remote: d.remote, desk: d) }
      .sheet(isPresented: $settings) { SettingsPanel(d: d) }
      .onDisappear {
        d.persist()
        if !backgroundMix || !d.running {
          d.remote.disconnect()
          d.stop()
        }
      }
  }
}
#if !SMOKE
  struct Tray: View {
    @ObservedObject var d: Desk
    @ObservedObject var rec: Recorder
    @Environment(\.openWindow) var openWindow
    @State private var inputs = false
    private func row(_ i: Int) -> some View {
      let channel = d.config.channels[i]
      let source = d.config.devices[i]
      let name: String
      if let custom = channel.extra?.name, !custom.isEmpty { name = custom }
      else if isInput(i) && source.hasPrefix("App · ") { name = String(source.dropFirst(6)) }
      else if let bit = masters.firstIndex(of: i) { name = d.mode.name(bit) }
      else { name = labels[i] }
      return HStack(spacing: 8) {
        Button { d.config.channels[i].mute.toggle() } label: {
          Image(systemName: channel.mute ? "speaker.slash.fill" : "speaker.wave.2.fill")
            .foregroundStyle(channel.mute ? Brand.signal : Color.secondary).frame(width: 20)
        }.buttonStyle(.plain).accessibilityLabel((channel.mute ? "Unmute " : "Mute ") + name)
        Text(name).lineLimit(1).frame(width: 88, alignment: .leading).help(name + " • " + source)
        Slider(value: $d.config.channels[i].db, in: -60...12, step: 0.5)
          .controlSize(.small).accessibilityLabel(name + " gain")
        Text(channel.db <= -60 ? "−∞" : String(format: "%+.1f", channel.db))
          .monospacedDigit().frame(width: 44, alignment: .trailing).help("Gain in dB")
      }.frame(height: 26)
    }
    var body: some View {
      VStack(alignment: .leading, spacing: 10) {
        HStack {
          Image(nsImage: Brand.tray).foregroundStyle(Brand.signal)
          Text("Bridge").font(.headline)
          Text(d.mode.title).foregroundStyle(.secondary)
          Spacer()
          Button("Show mixer") {
            openWindow(id: "console")
            NSApp.activate(ignoringOtherApps: true)
          }
        }
        Text(d.status).font(.caption).foregroundStyle(.secondary).lineLimit(2)
        Picker("Channels", selection: $inputs) {
          Text("Outputs").tag(false)
          Text("Inputs").tag(true)
        }.labelsHidden().pickerStyle(.segmented)
        ForEach(inputs ? d.mode.inputs : d.mode.outputs, id: \.self) { i in row(i) }
        Divider()
        if rec.active { Button("Stop recording") { rec.stop() } }
        HStack {
          Button("Mute all outputs") {
            var scene = d.config
            for i in d.mode.outputs { scene.channels[i].mute = true }
            d.config = scene
          }
          Spacer()
          if d.locked {
            Button(d.recovering ? "Cancel recovery" : "Stop") { d.stop() }
          } else {
            Button("Start") { d.start() }
          }
          Button("Quit") { d.stop(); NSApp.terminate(nil) }
        }.controlSize(.small)
      }.padding(14).frame(width: 346).tint(Brand.signal)
    }
  }
  @main struct BridgeApp: App {
    @StateObject var d = Desk()
    var body: some Scene {
      Window("Bridge  •  Audio Mixer", id: "console") {
        Console(d: d).preferredColorScheme(.dark).accentColor(Brand.signal)
      }
      .windowResizability(.contentSize)
      MenuBarExtra {
        Tray(d: d, rec: d.recorder)
      } label: {
        HStack(spacing: 2) {
          Image(nsImage: Brand.tray)
          if d.running { Image(systemName: "circle.fill").font(.system(size: 5)) }
        }.accessibilityLabel(d.running ? "Bridge running" : "Bridge stopped")
      }.menuBarExtraStyle(.window)
    }
  }
#endif
