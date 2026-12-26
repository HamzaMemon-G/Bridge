import SwiftUI
import UniformTypeIdentifiers

let masters = [5, 6, 7, 8, 9, 13, 14, 15]
func isInput(_ i: Int) -> Bool { i < 5 || (10...12).contains(i) }
func physical(_ i: Int) -> Bool { [0, 1, 2, 10, 11].contains(i) }
func busName(_ i: Int) -> String { bus[masters.firstIndex(of: i) ?? 0] }
func hardwareBus(_ k: Int) -> Bool { [0, 1, 2, 5, 6].contains(k) }
enum Mode: Int, CaseIterable, Identifiable {
  case core = 0
  case plus, pro
  var id: Int { rawValue }
  var title: String { ["Core", "Plus", "Pro"][rawValue] }
  var inputs: [Int] { [[0, 1, 3], [0, 1, 2, 3, 4], [0, 1, 2, 10, 11, 3, 4, 12]][rawValue] }
  var bits: [Int] { [[0, 3], [0, 1, 2, 3, 4], [0, 1, 2, 5, 6, 3, 4, 7]][rawValue] }
  var outputs: [Int] { bits.map { masters[$0] } }
  var speakers: [Int] { [[5, 6], [5, 6, 7], [5, 6, 7, 13, 14]][rawValue] }
  var active: [Int] { inputs + outputs }
  var ports: [Int] {
    inputs.filter { $0 != 3 } + speakers + outputs.filter { !speakers.contains($0) } + [3]
  }
  func name(_ bit: Int) -> String { self == .core ? (bit == 0 ? "A" : "B") : bus[bit] }
  // Keep DP1 preference keys stable across display name changes.
  func key(_ base: String) -> String {
    base + [".Standard", "", ".Potato"][rawValue]
  }
  static var last: Mode {
    Mode(rawValue: UserDefaults.standard.object(forKey: "layoutType") as? Int ?? 1) ?? .plus
  }
  func initial() -> SceneData {
    var s = SceneData()
    if self == .core {
      s.channels[0].mask = 0
      s.channels[3].mask = 8
    }
    return s
  }
  func load() -> SceneData {
    let fallback = initial()
    var v =
      UserDefaults.standard.data(forKey: key("scene")).flatMap {
        try? JSONDecoder().decode(SceneData.self, from: $0)
      } ?? fallback
    if v.channels.count == 10 { v.channels += fallback.channels.suffix(6) }
    if v.devices.count == 10 { v.devices += fallback.devices.suffix(6) }
    guard v.channels.count == 16 && v.devices.count == 16 else { return fallback }
    for i in v.channels.indices where v.channels[i].rack.sends.count == 5 {
      v.channels[i].rack.sends += [0, 0, 0]
    }
    return v
  }
  func snapshots() -> [String: [Channel]] {
    UserDefaults.standard.data(forKey: key("scenes")).flatMap {
      try? JSONDecoder().decode([String: [Channel]].self, from: $0)
    } ?? [:]
  }
}
struct Endpoint: Codable, Equatable {
  var on = false, ip = "", name = "", port = "6980"
}
extension SceneData {
  subscript(link i: Int) -> Endpoint {
    get { links?[i] ?? Endpoint(name: isInput(i) ? "Input" + String(i) : busName(i)) }
    set {
      var updated = links ?? [:]
      updated[i] = newValue
      links = updated
    }
  }
  func blocked(_ i: Int, _ k: Int) -> Bool {
    guard devices[i] == "VBAN" else { return false }
    if i == 0 && k == 3 { return true }
    let source = i == 0 ? peer : self[link: i].ip
    if send && peer == source && (k == 3 || self[wire: 8].includes(k)) { return true }
    for (bit, out) in masters.enumerated() where bit != 3 {
      guard let target = links?[out], target.on, target.ip == source else { continue }
      if k == bit || self[wire: out].includes(k) { return true }
    }
    return false
  }
}
extension Desk {
  func change(_ next: Mode) {
    guard !locked, mode != next else { return }
    pendingSave?.cancel()
    persist()
    remote.disconnect()
    copyFX = nil
    mode = next
    config = next.load()
    scenes = next.snapshots()
    remote.load(next)
    UserDefaults.standard.set(next.rawValue, forKey: "layoutType")
    sync()
    status =
      next.title + "  •  " + String(next.inputs.count) + " inputs / " + String(next.bits.count)
      + " buses"
  }
  func setupNetwork(_ s: SceneData, _ rx: UInt16, _ tx: UInt16) -> Int32 {
    func safe(_ values: String...) -> Bool {
      values.allSatisfy { !$0.utf8.contains(0) }
    }
    guard safe(s.peer, s.local, s.input, s.output, s.patch.input, s.patch.output) else { return 2 }
    layout(UInt32(mode.id))
    clear_links()
    network_deadline(s.wantsNetworkDeadline ? 1 : 0)
    smooth_rx(s.softenNetworkGaps != false ? 1 : 0)
    for i in mode.active {
      let w = s[wire: i]
      guard w.apply(i, mode) else { return 5 }
    }
    for i in mode.active where i != 0 && i != 8 {
      let l = s[link: i]
      guard l.on && (!isInput(i) || s.devices[i] == "VBAN") else { continue }
      guard safe(l.ip, l.name) else { return 2 }
      guard let port = UInt16(l.port), port > 0 else { return 3 }
      let code = add_link(
        UInt(masters.firstIndex(of: i) ?? i), isInput(i) ? 0 : 1, l.ip, l.name, port)
      if code != 0 { return code }
    }
    let p = s.patch
    guard midi_config(p.rx ? 1 : 0, p.tx ? 1 : 0, p.input, p.output) == 0 else { return 2 }
    return network(
      s.local, s.peer, rx, tx, s.input, s.output, Int32(s.rate), Int32(s.nq), Int32(s.quality),
      s.receive && s.devices[0] == "VBAN" ? 1 : 0, s.send ? 1 : 0)
  }
}
struct Links: View {
  @ObservedObject var d: Desk
  var body: some View {
    Section("Additional streams • one local UDP port") {
      ForEach(
        d.mode.active.filter { ($0 != 0 && physical($0)) || (!isInput($0) && $0 != 8) }, id: \.self
      ) { i in
        let l = $d.config[link: i]
        HStack {
          Toggle(
            isInput(i) ? "RX " + labels[i] : "TX " + d.mode.name(masters.firstIndex(of: i) ?? 0),
            isOn: l.on
          ).frame(
            width: 121, alignment: .leading)
          TextField("IPv4", text: l.ip).frame(width: 118)
          TextField("Stream", text: l.name)
          if !isInput(i) { TextField("Port", text: l.port).frame(width: 61) }
        }.disabled(isInput(i) && d.config.devices[i] != "VBAN")
      }
      Text(
        "Choose VBAN on an input first. Incoming streams cannot return to the same peer. Use Channels to patch a stream."
      ).font(.caption).foregroundStyle(.secondary)
    }
  }
}
struct ExtraFX: View {
  @Binding var rack: Rack
  var body: some View {
    HStack {
      Dial(title: "ECHO", value: $rack.echo, range: 0...1)
      Dial(title: "TIME ms", value: $rack.time, range: 20...500)
      Dial(title: "ROOM", value: $rack.room, range: 0...1)
      Dial(title: "DE-ESS", value: $rack.ess, range: 0...1)
      Dial(title: "HP Hz", value: $rack.hp, range: 0...320)
    }
  }
}
extension Rack {
  var echo: Double {
    get { effects?[0] ?? 0 }
    set { setFX(0, newValue) }
  }
  var room: Double {
    get { effects?[1] ?? 0 }
    set { setFX(1, newValue) }
  }
  var ess: Double {
    get { effects?[2] ?? 0 }
    set { setFX(2, newValue) }
  }
  var hp: Double {
    get { effects?[3] ?? 0 }
    set { setFX(3, newValue) }
  }
  var time: Double {
    get { effects?[4] ?? 220 }
    set { setFX(4, max(20, newValue)) }
  }
  mutating func setFX(_ k: Int, _ value: Double) {
    var v = effects ?? [0, 0, 0, 0, 220]
    v[k] = value
    effects = v
  }
}

struct RoutingPanel: View {
  @ObservedObject var d: Desk
  @Environment(\.dismiss) var dismiss
  @State var layer = 0
  func cell(_ i: Int, _ k: Int) -> some View {
    let lock = d.config.blocked(i, k)
    let selected = d.config.channels[i].mask & (1 << k) != 0
    return Button {
      d.config.channels[i].mask ^= 1 << k
    } label: {
      Text(
        lock
          ? "Locked" : selected ? String(format: "%+.1f", d.config.channels[i].rack.sends[k]) : "–"
      )
      .font(.system(size: 12, weight: .medium, design: .monospaced))
      .frame(width: 74, height: 27)
      .foregroundStyle(!lock && selected ? Color.black : .secondary)
      .background(
        !lock && selected
          ? (hardwareBus(k) ? Brand.signal : Brand.paper) : Color.white.opacity(0.08),
        in: RoundedRectangle(cornerRadius: 5))
    }.buttonStyle(.plain).disabled(lock).help("Toggle " + labels[i] + " to " + d.mode.name(k))
  }
  var body: some View {
    VStack(alignment: .leading, spacing: 10) {
      HStack {
        Text(d.mode.title + "   /   Routing").font(.title2.bold())
        Spacer()
        Button("Done") { dismiss() }.keyboardShortcut(.defaultAction)
      }
      Text(
        "Choose a bus below. Pre bypasses channel EQ, dynamics, pan and fader. Ø flips polarity."
      )
      .foregroundStyle(.secondary)
      Grid(horizontalSpacing: 6, verticalSpacing: 5) {
        GridRow {
          Text("INPUT").frame(width: 125, alignment: .leading)
          ForEach(d.mode.bits, id: \.self) { k in
            Button(d.mode.name(k)) { layer = k }.foregroundStyle(layer == k ? blue : .secondary)
              .buttonStyle(.plain)
          }
        }
        ForEach(d.mode.inputs, id: \.self) { i in
          GridRow {
            Text(d.config.channels[i].title(i)).lineLimit(1).frame(width: 125, alignment: .leading)
              .foregroundStyle(d.config.channels[i].color(i))
            ForEach(d.mode.bits, id: \.self) { k in cell(i, k) }
          }
        }
      }
      Divider()
      Picker("Mix layer", selection: $layer) {
        ForEach(d.mode.bits, id: \.self) { k in Text(d.mode.name(k)).tag(k) }
      }.pickerStyle(.segmented)
      HStack {
        ForEach(d.mode.inputs, id: \.self) { i in
          VStack {
            Text(d.config.channels[i].title(i)).lineLimit(1).font(.caption)
            Fader(
              db: $d.config.channels[i].rack.sends[layer],
              color: hardwareBus(layer) ? Brand.signal : Brand.paper
            ).frame(height: 112)
            Button(String(format: "%+.1f", d.config.channels[i].rack.sends[layer])) {
              d.config.channels[i].rack.sends[layer] = 0
            }.buttonStyle(.plain).monospacedDigit()
            SendEditor(mode: $d.config.channels[i].rack[send: layer])
          }.frame(maxWidth: .infinity).disabled(d.config.blocked(i, layer))
        }
      }
    }.padding(22).frame(width: 820)
  }
}
struct Voice: Codable, Equatable {
  var threshold = -15.0, attack = 6.0, release = 80.0, noise = 0.0, pitch = 0.0
}
extension Rack {
  var voice: Voice {
    get { detail ?? Voice() }
    set { detail = newValue }
  }
}
struct VoicePad: View {
  @Binding var ch: Channel
  @Environment(\.dismiss) var dismiss
  var body: some View {
    VStack(alignment: .leading, spacing: 16) {
      HStack {
        Text("Voice shaping").font(.title2.bold())
        Spacer()
        Button("Done") { dismiss() }.keyboardShortcut(.defaultAction)
      }
      Text(
        "Drag left for warmth, right for brightness, and up for presence. The pad changes the three tone controls."
      ).foregroundStyle(.secondary)
      HStack(spacing: 24) {
        ZStack {
          RoundedRectangle(cornerRadius: 12).fill(
            LinearGradient(
              colors: [gold.opacity(0.3), blue.opacity(0.3)], startPoint: .leading,
              endPoint: .trailing))
          Rectangle().frame(width: 1).opacity(0.2)
          Rectangle().frame(height: 1).opacity(0.2)
          Circle().fill(.white).frame(width: 14).offset(x: ch.high * 7, y: -ch.mid * 7)
        }.frame(width: 184, height: 184).gesture(
          DragGesture(minimumDistance: 0).onChanged { g in
            let x = min(12, max(-12, (Double(g.location.x) - 92) / 7))
            ch.low = -x
            ch.high = x
            ch.mid = min(12, max(-12, (92 - Double(g.location.y)) / 7))
          })
        VStack {
          row("Comp", $ch.comp, 0...10)
          row("Threshold dB", $ch.rack.voice.threshold, -48 ... -3)
          row("Attack ms", $ch.rack.voice.attack, 0.5...80)
          row("Release ms", $ch.rack.voice.release, 10...500)
          row("Noise floor", $ch.rack.voice.noise, 0...10)
          row("Pitch • st", $ch.rack.voice.pitch, -12...12)
        }
      }
      HStack {
        Button("Reset voice") {
          ch.rack.voice = Voice()
          ch.comp = 0
          ch.low = 0
          ch.mid = 0
          ch.high = 0
        }
        Spacer()
        Text("Pitch processing adds a short delay.").font(.caption)
      }
    }.padding(24).frame(width: 630)
  }
  func row(_ name: String, _ v: Binding<Double>, _ range: ClosedRange<Double>) -> some View {
    HStack {
      Text(name).frame(width: 100, alignment: .leading)
      Slider(value: v, in: range, step: 0.5)
      Text(String(format: "%.1f", v.wrappedValue)).monospacedDigit().frame(width: 45)
    }
  }
}

struct PortableMix: Codable {
  let version: Int
  let mode: Int
  let channels: [Channel]
  func valid(_ current: Mode) -> Bool {
    guard version == 1, mode == current.rawValue, channels.count == 16 else { return false }
    for c in channels {
      let r = c.rack
      guard (0...255).contains(c.mask), (-60...12).contains(c.db), (-1...1).contains(c.pan),
        [c.low, c.mid, c.high].allSatisfy({ (-12...12).contains($0) }),
        [c.comp, c.gate].allSatisfy({ (0...10).contains($0) }),
        r.name.count < 128, (-1...6).contains(r.tint), (0...5).contains(r.mode),
        r.routeValid, r.bands.valid, (0...1).contains(r.sendFX.delay),
        (0...1).contains(r.sendFX.room),
        r.eq.count == 6, r.sends.count == 8, r.sends.allSatisfy({ (-60...12).contains($0) }),
        r.rightBands.count == 6,
        (r.eq + r.rightBands).allSatisfy({
          (0...6).contains($0.typeIndex) && (20...20000).contains($0.hz)
            && (-18...18).contains($0.db) && (0.2...12).contains($0.q)
        }),
        (0...200).contains(r.width), (-24...12).contains(r.trim), (-24...0).contains(r.ceiling),
        (0...250).contains(r.left), (0...250).contains(r.right),
        r.effects == nil || r.effects?.count == 5,
        [r.echo, r.room, r.ess].allSatisfy({ (0...1).contains($0) }),
        (0...320).contains(r.hp), (20...500).contains(r.time),
        (-48 ... -3).contains(r.voice.threshold), (0.5...80).contains(r.voice.attack),
        (10...500).contains(r.voice.release), (0...10).contains(r.voice.noise),
        (-12...12).contains(r.voice.pitch)
      else { return false }
    }
    return true
  }
}
extension Scenes {
  func exportMix() {
    let save = NSSavePanel()
    save.allowedContentTypes = [.json]
    save.nameFieldStringValue = d.mode.title + " Mix.json"
    guard save.runModal() == .OK, let url = save.url else { return }
    do {
      let encoder = JSONEncoder()
      encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
      try encoder.encode(PortableMix(version: 1, mode: d.mode.id, channels: d.config.channels))
        .write(to: url, options: .atomic)
      info = "Saved mix settings only."
    } catch { info = error.localizedDescription }
  }
  func importMix() {
    let p = NSOpenPanel()
    p.allowedContentTypes = [.json]
    p.allowsMultipleSelection = false
    guard p.runModal() == .OK, let url = p.url else { return }
    do {
      guard let n = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize, n < 512000 else {
        info = "File too large."
        return
      }
      let mix = try JSONDecoder().decode(PortableMix.self, from: Data(contentsOf: url))
      guard mix.valid(d.mode) else {
        info = "Choose a valid " + d.mode.title + " mix."
        return
      }
      let base = url.deletingPathExtension().lastPathComponent
      var name = base
      var i = 2
      while d.scenes[name] != nil {
        name = base + " " + String(i)
        i += 1
      }
      d.scenes[name] = mix.channels
      save()
      info = "Imported " + name + ". Recall to apply."
    } catch { info = "Unable to read this mix file." }
  }
}
