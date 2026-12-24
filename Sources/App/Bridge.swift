import AVFoundation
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
final class Desk: ObservableObject {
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
  func persist() {
    UserDefaults.standard.set(try? JSONEncoder().encode(config), forKey: mode.key("scene"))
  }
  func watch() {
    timer?.invalidate()
    timer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
      guard let d = self, d.running else { return }
      if healthy() == 0 {
        let recover = d.config.reconnect == true
        d.stop("Device changed • reconnect and restart")
        if recover { d.waitForDevices() }
        return
      }
      if d.config.alignmentMode > 0 {
        let code = min(unit_refresh(0), unit_refresh(1))
        let warning =
          code == -70003
          ? "AU delay exceeds the live range • stop and check alignment"
          : (code < 0 ? "Could not read AU latency • previous timing retained" : "")
        if d.alignmentWarning != warning {
          if !warning.isEmpty {
            d.status = warning
          } else if d.status == d.alignmentWarning {
            d.status = "Running"
          }
          d.alignmentWarning = warning
        }
      }
      if let i = d.mode.active.first(where: { unit_error(UInt($0)) != 0 }) {
        d.status = "Effect bypassed • " + labels[i] + " (" + String(unit_error(UInt(i))) + ")"
      }
      d.stats =
        "RX  \(traffic(0))     TX  \(traffic(1))     Rejected  \(traffic(2))     Underruns  \(traffic(3))"
    }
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
  func scan() {
    ports = (0..<scanDevices()).map {
      AudioPort(id: $0, name: String(cString: deviceName($0)), uid: String(cString: deviceUID($0)))
    }
  }
  func choices(_ i: Int) -> [AudioPort] {
    var options = [AudioPort(id: -1, name: "Off", uid: "")]
    if physical(i) { options.append(AudioPort(id: -2, name: "VBAN", uid: "")) }
    return options
      + ports.filter {
        !$0.uid.isEmpty && !$0.name.hasPrefix("Bridge") && supports($0.id, isInput(i) ? 1 : 0) != 0
      }
  }
  func label(_ p: AudioPort) -> String {
    ports.filter { $0.name == p.name }.count > 1 ? p.name + " • " + p.uid : p.name
  }
  func resolve() -> [Int: AudioPort]? {
    var result = [Int: AudioPort]()
    for i in mode.ports {
      let name = config.devices[i]
      if name == "Off" || name == "VBAN" { continue }
      guard let port = AudioPort.match(ports, name, config.pins?[i]) else {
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
    timer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] timer in
      guard let d = self, d.recovering else {
        timer.invalidate()
        return
      }
      d.scan()
      guard d.resolve() != nil else {
        d.status = "Waiting for original devices • Stop cancels"
        return
      }
      timer.invalidate()
      d.recovering = false
      d.start()
    }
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
    timer?.invalidate()
    timer = nil
    recovering = false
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
  func start() {
    scan()
    let s = config
    guard let rx = UInt16(s.rx), let tx = UInt16(s.tx), rx > 0, tx > 0 else {
      status = "Check UDP ports"
      return
    }
    guard let chosen = resolve() else { return }
    pending = true
    AVCaptureDevice.requestAccess(for: .audio) { ok in
      DispatchQueue.main.async { [self] in
        guard pending else { return }
        guard ok else {
          pending = false
          status = "Allow microphone access in Privacy & Security"
          return
        }
        plugins.load(s, mode) { [self] failure in
          pending = false
          if let failure = failure {
            stop(failure)
            return
          }
          scan()
          var pinned = config
          var pins = pinned.pins ?? [:]
          for (i, port) in chosen {
            pins[i] = port.uid
            pinned.devices[i] = port.name
          }
          pinned.pins = pins
          config = pinned
          guard let selected = resolve() else {
            plugins.close()
            return
          }
          s.updatePro(mode)
          if let error = s.prepareUnits(mode, plugins) {
            stop(error)
            return
          }
          let code = setupNetwork(s, rx, tx)
          if code != 0 {
            plugins.close()
            finish()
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
          guard startDevices() != 0 else {
            stop("Cannot start patched devices")
            return
          }
          running = true
          remote.beginNetwork(s.patch)
          watch()
          status = "Engine live"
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
  @State var levels = [0.0, 0.0]
  var body: some View {
    HStack(spacing: 2) {
      ForEach(0..<2, id: \.self) { c in
        GeometryReader { g in
          LinearGradient(
            colors: [.green, mint, .yellow, .red], startPoint: .bottom, endPoint: .top
          ).mask(alignment: .bottom) { Rectangle().frame(height: g.size.height * levels[c]) }
            .background(Color.black.opacity(0.6))
        }
      }
    }.frame(width: 13).onReceive(
      Timer.publish(every: live ? 0.07 : 3600, on: .main, in: .common).autoconnect()
    ) { _ in
      guard live else { return }
      for c in 0..<2 {
        let v = Double(meter(UInt(id), UInt(c)))
        levels[c] = max(levels[c] * 0.82, 1 + log10(max(0.001, v)) / 3)
      }
    }.onChange(of: live) { if !live { levels = [0, 0] } }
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
        Text(mode == .standard && ch.rack.name.isEmpty ? (i == 5 ? "A" : "B") : ch.title(i))
          .lineLimit(1).font(.headline).foregroundStyle(color)
      }
      HStack(spacing: mode == .standard ? 16 : 5) {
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
          }.frame(width: mode == .standard ? 64 : 37)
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
              "Checks every two seconds after a disconnect. Recording and file playback stay stopped. Stop cancels recovery."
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
        Button(d.label(port)) {
          let s = port.name
          let pin: String? = port.uid.isEmpty ? nil : port.uid
          if physical(i) && (s != d.config.devices[i] || pin != d.config.pins?[i]) {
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
          if i == 0 {
            d.config.channels[0].mask &= ~8
            if s != "VBAN" { d.config.receive = false }
          }
        }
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
      d.mode == .potato ? 1860 : d.mode == .standard ? 1070 : 1196,
      (NSScreen.main?.visibleFrame.width ?? 1240) - 32)
  }
  var masterWidth: CGFloat { d.mode == .potato ? 572 : d.mode == .standard ? 310 : 354 }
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
      if physical(i) {
        chooser(i).frame(height: 25)
      } else {
        Text(i == 3 ? "Main" : i == 4 ? "Aux" : "Extra").font(.callout).frame(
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
              Text(m.title).fontWeight(.medium)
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
        if d.mode == .potato {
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
              d.mode == .standard
                ? "A1 + A2 share A    •    B   Mix"
                : d.mode == .potato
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
        }.frame(height: d.mode == .potato ? 582 : 512)
      }
      HStack {
        Circle().fill(d.running ? mint : gold).frame(width: 8, height: 8)
        Text(d.status)
        Spacer()
        Text(d.stats).monospacedDigit().foregroundStyle(.secondary)
      }.font(.callout).padding(.horizontal, 5)
    }.padding(13).frame(
      width: consoleWidth,
      height: d.mode == .potato ? 732 : 666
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
        d.scan()
        d.sync()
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
    var body: some View {
      Text(d.status)
      Button("Show mixer") {
        openWindow(id: "console")
        NSApp.activate(ignoringOtherApps: true)
      }
      if rec.active { Button("Stop recording") { rec.stop() } }
      if d.recovering { Button("Cancel recovery") { d.stop() } }
      if d.running {
        Button(d.config.channels[8].mute ? "Unmute B1" : "Mute B1") {
          d.config.channels[8].mute.toggle()
        }
        Button("Mute all outputs") { for i in d.mode.outputs { d.config.channels[i].mute = true } }
        Button("Stop engine") { d.stop() }
      }
      Divider()
      Button("Quit Bridge") {
        d.stop()
        NSApp.terminate(nil)
      }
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
      }
    }
  }
#endif
