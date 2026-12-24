import AVFoundation
import SwiftUI
import UniformTypeIdentifiers

let labels =
  ["Stereo 1", "Stereo 2", "Stereo 3", "Virtual Main", "Virtual Aux"] + Array(bus.prefix(5)) + [
    "Stereo 4", "Stereo 5", "Virtual Extra", "A4", "A5", "B3",
  ]
let palette: [Color] = [mint, gold, blue, .pink, .purple, Brand.signal, .white]
struct Bell: Codable, Equatable {
  var shape: Int?
  var typeIndex: Int {
    get { shape ?? 0 }
    set { shape = newValue }
  }
  var hz: Double
  var db = 0.0, q = 1.0
}
struct Rack: Codable, Equatable {
  var name = "", tint = -1, mode = 0
  var eq = [60, 160, 500, 1500, 4500, 12000].map { Bell(hz: Double($0)) }
  var rightEQ: [Bell]?
  var rightBands: [Bell] {
    get { rightEQ ?? eq }
    set { rightEQ = newValue }
  }
  var truePeak: Bool?
  var safe: Bool {
    get { truePeak ?? false }
    set { truePeak = newValue }
  }
  var bypass = false
  var sends = Array(repeating: 0.0, count: 8)
  var effects: [Double]?
  var detail: Voice?
  var left = 0.0, right = 0.0
  var width = 100.0, trim = 0.0, ceiling = 0.0
  var mapping: [Int: SendMode]?
  var ducking: Duck?
  var wet: Wet?
  var sendFX: Wet {
    get { wet ?? Wet() }
    set { wet = newValue }
  }
  var compression: Bands?
  var bands: Bands {
    get { compression ?? Bands() }
    set { compression = newValue }
  }
  func apply(_ i: Int) {
    applyRoute(i)
    wet_level(UInt(i), Float(sendFX.delay), Float(sendFX.room), sendFX.pre ? 1 : 0)
    if !isInput(i) {
      protect_bus(UInt(i), safe ? 1 : 0)
      bands.shape.apply(UInt(i))
      dynamics(UInt(i), bands.on ? 1 : 0, bands.values.map { Float($0) })
    }
    for (k, v)
      in (Array(sends.prefix(5)) + [width / 100 - 1, trim, Double(mode), ceiling, left, right]
      + Array(sends.dropFirst(5)) + [0, echo, room, ess, hp, time]).enumerated()
    {
      option_value(UInt(i), UInt(k), Float(v))
    }
    for (j, v) in [voice.threshold, voice.attack, voice.release, voice.noise, voice.pitch]
      .enumerated()
    { option_value(UInt(i), UInt(20 + j), Float(v)) }
    for (k, b) in (eq + rightBands).enumerated() {
      set_filter(
        UInt(i), UInt(k), UInt32(b.hz), bypass ? 0 : Float(b.db), Float(b.q),
        bypass ? 0 : UInt32(b.typeIndex))
    }
  }
}
extension Channel {
  var rack: Rack {
    get { extra ?? Rack() }
    set { extra = newValue }
  }
  func title(_ i: Int) -> String { rack.name.isEmpty ? labels[i] : rack.name }
  func color(_ i: Int) -> Color {
    palette.indices.contains(rack.tint)
      ? palette[rack.tint]
      : (physical(i) || [5, 6, 7, 13, 14].contains(i) ? Brand.signal : Brand.paper)
  }
}
struct Inspector: View {
  @ObservedObject var d: Desk
  @State var index: Int
  @State var showPad = false
  @State var editingRight = false
  var bank: Binding<[Bell]> { editingRight && r.wrappedValue.rightEQ != nil ? r.rightBands : r.eq }
  let shapes = ["Bell", "Low shelf", "High shelf", "High pass", "Low pass", "Notch", "Band pass"]
  @Environment(\.dismiss) var dismiss
  var ch: Binding<Channel> { $d.config.channels[index] }
  var r: Binding<Rack> { ch.rack }
  func slider(
    _ title: String, _ b: Binding<Double>, _ range: ClosedRange<Double>, _ unit: String = "dB"
  ) -> some View {
    HStack {
      Text(title).frame(width: 90, alignment: .leading)
      Slider(value: b, in: range, step: title == "Balance" ? 0.01 : 0.5)
      Text(String(format: "%.1f ", b.wrappedValue) + unit).monospacedDigit().frame(
        width: 84, alignment: .trailing)
    }.controlSize(.small)
  }
  func row(_ k: Int) -> some View {
    let e = bank[k]
    return HStack {
      Picker("", selection: e.typeIndex) {
        ForEach(shapes.indices, id: \.self) { j in Text(shapes[j]).tag(j) }
      }.labelsHidden().frame(width: 102)
      Slider(
        value: Binding(
          get: { log10(e.hz.wrappedValue) }, set: { e.hz.wrappedValue = pow(10, $0).rounded() }),
        in: log10(20.0)...log10(20000.0))
      Text("\(Int(e.hz.wrappedValue)) Hz").frame(width: 74, alignment: .trailing)
      Slider(value: e.db, in: -18...18, step: 0.25).disabled(e.wrappedValue.typeIndex > 2)
      Text(e.wrappedValue.typeIndex > 2 ? "—" : String(format: "%+.2f dB", e.db.wrappedValue))
        .frame(width: 80)
      Slider(value: e.q, in: 0.2...12, step: 0.1).frame(width: 80)
      Text(String(format: "Q %.1f", e.q.wrappedValue)).frame(width: 56)
      Button("Reset") { e.wrappedValue = Rack().eq[k] }
    }.font(.system(size: 12, design: .monospaced)).controlSize(.small)
  }
  var body: some View {
    VStack(alignment: .leading, spacing: 13) {
      HStack {
        Text("Channel studio").font(.title2.bold())
        Picker("", selection: $index) {
          ForEach(d.mode.active, id: \.self) { i in Text(labels[i]).tag(i) }
        }.frame(width: 165)
        Spacer()
        Button("Copy FX") { d.copyFX = ch.wrappedValue }
        Button("Paste FX") {
          if let saved = d.copyFX {
            var c = ch.wrappedValue
            let old = c.rack
            c.extra = saved.extra
            c.rack.name = old.name
            c.rack.tint = old.tint
            c.rack.sends = old.sends
            c.rack.wet = old.wet
            c.rack.mapping = old.mapping
            c.rack.ducking = old.ducking
            c.low = saved.low
            c.mid = saved.mid
            c.high = saved.high
            c.gate = saved.gate
            c.comp = saved.comp
            ch.wrappedValue = c
          }
        }.disabled(d.copyFX == nil)
        Button("Done") { dismiss() }.keyboardShortcut(.defaultAction)
      }
      HStack {
        TextField("Custom label", text: r.name).textFieldStyle(.roundedBorder).frame(width: 190)
        ForEach(palette.indices, id: \.self) { k in
          Button {
            r.tint.wrappedValue = k
          } label: {
            Circle().fill(palette[k]).frame(width: 17, height: 17).overlay {
              if r.tint.wrappedValue == k { Circle().fill(.black).frame(width: 7) }
            }
          }.buttonStyle(.plain)
        }
        Spacer()
        Picker("", selection: r.mode) {
          ForEach(
            Array(
              ["Stereo", "Swap L/R", "Left only", "Right only", "Mid / Side", "Invert right"]
                .enumerated()), id: \.offset
          ) { k, name in Text(name).tag(k) }
        }.frame(width: 150)
      }
      Divider()
      HStack {
        Text("PARAMETRIC EQ").bold()
        Spacer()
        if r.wrappedValue.rightEQ != nil {
          Picker("Side", selection: $editingRight) {
            Text("Left").tag(false)
            Text("Right").tag(true)
          }.pickerStyle(.segmented).frame(width: 170)
          Button("Link sides") {
            let keep = bank.wrappedValue
            r.eq.wrappedValue = keep
            r.rightEQ.wrappedValue = nil
            editingRight = false
          }.help("Use the selected side for both channels")
        } else {
          Button("Split L/R") {
            r.rightEQ.wrappedValue = r.eq.wrappedValue
            editingRight = false
          }
        }
        Button("Flat") { bank.wrappedValue = Rack().eq }
        Toggle("Bypass", isOn: r.bypass)
      }
      ForEach(0..<6, id: \.self) { k in row(k) }
      Divider()
      HStack(spacing: 22) {
        VStack {
          slider("Input trim", r.trim, -24...12)
          slider("Width", r.width, 0...200, "%")
          slider("Ceiling", r.ceiling, -24...0)
        }
        VStack {
          slider("Balance", ch.pan, -1...1, "")
          slider("Fader", ch.db, -60...12)
          Button("Reset channel") { ch.wrappedValue = d.mode.initial().channels[index] }
        }
      }
      if isInput(index) {
        HStack {
          ExtraFX(rack: r)
          Button("Voice pad") { showPad = true }
        }
        Divider()
        Text("SEND LEVELS   •   Post-fader").font(.caption.bold())
        HStack {
          ForEach(d.mode.bits, id: \.self) { k in
            VStack {
              Key(
                d.mode.name(k), !d.config.blocked(index, k) && ch.wrappedValue.mask & (1 << k) != 0,
                hardwareBus(k) ? Brand.signal : Brand.paper
              ) {
                ch.wrappedValue.mask ^= 1 << k
              }
              Slider(value: r.sends[k], in: -60...6, step: 0.5)
              Text(String(format: "%+.1f dB", r.sends[k].wrappedValue)).monospacedDigit()
            }.disabled(d.config.blocked(index, k))
          }
        }
      } else {
        slider("L delay", r.left, 0...250, "ms")
        slider("R delay", r.right, 0...250, "ms")
        Text("Bus processing applies before device output, recording and network transmission.")
          .foregroundStyle(.secondary)
      }
      Spacer()
    }.onChange(of: index) { editingRight = false }.sheet(isPresented: $showPad) { VoicePad(ch: ch) }
      .padding(22).frame(width: 755, height: 655)
      .tint(ch.wrappedValue.color(index))
  }
}
struct Scenes: View {
  @ObservedObject var d: Desk
  @State var title = ""
  @State var info = ""
  @Environment(\.dismiss) var dismiss
  func save() {
    UserDefaults.standard.set(try? JSONEncoder().encode(d.scenes), forKey: d.mode.key("scenes"))
  }
  var body: some View {
    VStack(alignment: .leading) {
      HStack {
        Text("Mix scenes").font(.title2.bold())
        Spacer()
        Button("Import…") { importMix() }
        Button("Export current…") { exportMix() }
      }
      if !info.isEmpty { Text(info).font(.caption).lineLimit(2) }
      Text(
        "Recall faders, processing, labels and routes. Devices and VBAN settings stay connected. Check active sends before recalling."
      ).foregroundStyle(.secondary)
      HStack {
        TextField("New scene", text: $title).textFieldStyle(.roundedBorder)
        Button("Save current mix") {
          d.scenes[title] = d.config.channels
          save()
          title = ""
        }.disabled(title.trimmingCharacters(in: .whitespaces).isEmpty || d.scenes[title] != nil)
      }
      List(d.scenes.keys.sorted(), id: \.self) { key in
        HStack {
          Text(key)
          Spacer()
          Button("Recall") {
            if let c = d.scenes[key], [10, 16].contains(c.count) {
              d.recall(c)
              dismiss()
            }
          }
          Button("Delete", role: .destructive) {
            d.scenes.removeValue(forKey: key)
            save()
          }
        }.buttonStyle(.bordered)
      }
      HStack {
        Button("Default mix") {
          d.recall(d.mode.initial().channels)
          dismiss()
        }
        Spacer()
        Button("Done") { dismiss() }.keyboardShortcut(.defaultAction)
      }
    }.padding(20).frame(width: 485, height: 360)
  }
}
final class Recorder: ObservableObject {
  @Published var active = false
  @Published var message = ""
  private var timer: DispatchSourceTimer?
  private let queue = DispatchQueue(label: "Bridge.WAV")
  private var lanes = [Int32]()
  private var files = [Int: AVAudioFile]()
  private var buf: AVAudioPCMBuffer?
  private var failure = ""
  private var destination: URL?
  private var count = 0
  func start(_ i: Int, _ rate: Int) {
    let panel = NSSavePanel()
    panel.allowedContentTypes = [.wav]
    panel.nameFieldStringValue = "Bridge-" + busName(i) + ".wav"
    guard panel.runModal() == .OK, let url = panel.url else { return }
    begin(i, rate, url)
  }
  func all(_ ids: [Int], _ rate: Int) {
    let panel = NSOpenPanel()
    panel.canChooseDirectories = true
    panel.canCreateDirectories = true
    panel.canChooseFiles = false
    panel.allowsMultipleSelection = false
    panel.prompt = "Record here"
    guard panel.runModal() == .OK, let root = panel.url else { return }
    let dir = root.appendingPathComponent("Bridge Tracks " + UUID().uuidString.prefix(8))
    do {
      try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: false)
      beginFiles(ids, rate) { dir.appendingPathComponent(labels[$0] + ".wav") }
    } catch { message = error.localizedDescription }
  }
  func begin(_ i: Int, _ rate: Int, _ url: URL) { beginFiles([i], rate) { _ in url } }
  func composite(_ map: CompositeMap, _ mode: Mode, _ rate: Int, _ url: URL) {
    guard map.valid(mode) else { return }
    let selection = map.selection
    let ids = Set(selection.filter { $0 >= 0 }.map { Int($0) / 2 }).sorted()
    beginFiles(ids, rate, selection: selection) { _ in url }
  }
  func beginFiles(_ ids: [Int], _ rate: Int, selection: [Int32] = [], _ url: (Int) -> URL) {
    guard !active, let first = ids.first else { return }
    lanes = selection
    do {
      let tag =
        lanes.count > 2
        ? kAudioChannelLayoutTag_DiscreteInOrder | UInt32(lanes.count)
        : kAudioChannelLayoutTag_Stereo
      guard let layout = AVAudioChannelLayout(layoutTag: tag) else {
        message = "Unsupported channel layout"
        return
      }
      let format = AVAudioFormat(
        commonFormat: .pcmFormatFloat32, sampleRate: Double(rate), interleaved: true,
        channelLayout: layout)
      destination = url(first).deletingLastPathComponent()
      failure = ""
      count = 0
      if lowSpace() {
        message = "Less than 1 GB free"
        return
      }
      buf = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 16384)
      guard let ptr = buf?.floatChannelData?[0] else {
        message = "Unsupported file format"
        return
      }
      for i in ids {
        if lanes.isEmpty || i == first {
          files[i] = try AVAudioFile(
            forWriting: url(i), settings: format.settings, commonFormat: .pcmFormatFloat32,
            interleaved: true)
        }
        _ = drain_track(UInt(i), ptr, 16384)
      }
      let t = DispatchSource.makeTimerSource(queue: queue)
      t.schedule(deadline: .now(), repeating: .milliseconds(40))
      t.setEventHandler { [weak self] in self?.writeBlock() }
      timer = t
      active = true
      message =
        !lanes.isEmpty
        ? "WAV " + String(lanes.count) + "ch" : ids.count > 1 ? "Tracks" : "REC " + busName(first)
      arm_tracks(ids.reduce(UInt32(0)) { $0 | (1 << $1) })
      t.resume()
    } catch {
      files.removeAll()
      message = error.localizedDescription
    }
  }
  private func lowSpace() -> Bool {
    guard let folder = destination,
      let v = try? folder.resourceValues(forKeys: [.volumeAvailableCapacityKey])
        .volumeAvailableCapacity
    else { return false }
    return v < 1_000_000_000
  }
  private func writeBlock() {
    guard failure.isEmpty, let buf, let ptr = buf.floatChannelData?[0] else { return }
    count += 1
    if count % 25 == 0 && lowSpace() { failure = "Low disk space" }
    for (i, file) in files {
      let n =
        lanes.isEmpty
        ? drain_track(UInt(i), ptr, 16384) : drain_composite(lanes, UInt(lanes.count), ptr, 16384)
      if n > 0 {
        buf.frameLength = AVAudioFrameCount(n)
        do { try file.write(from: buf) } catch { failure = error.localizedDescription }
      }
      if file.length * Int64(4 * max(2, lanes.count)) > 4_200_000_000 {
        failure = "WAV size limit reached"
      }
    }
    if !failure.isEmpty {
      arm(0)
      DispatchQueue.main.async { [weak self] in self?.stop() }
    }
  }
  func stop() {
    guard active else { return }
    arm(0)
    timer?.cancel()
    queue.sync {
      writeBlock()
      files.removeAll()
      buf = nil
    }
    timer = nil
    active = false
    message = !failure.isEmpty ? failure : dropped() > 0 ? "WAV saved with gaps" : "WAV saved"
  }
}
struct Tape: View {
  @State private var showComposite = false
  let mode: Mode
  @ObservedObject var rec: Recorder
  var live: Bool, rate: Int
  var body: some View {
    Group {
      if rec.active {
        Button("■ " + rec.message) { rec.stop() }.tint(.red).buttonStyle(.borderedProminent)
      } else {
        Menu("● REC") {
          Button("Composite WAV…") { showComposite = true }
          Divider()
          Group {
            Button("Record raw inputs (includes muted)…") { rec.all(mode.inputs, rate) }
            Button("Record raw inputs (includes muted) and buses…") { rec.all(mode.active, rate) }
            Divider()
            Button("Record all buses as separate WAVs…") { rec.all(mode.outputs, rate) }
            Divider()
            ForEach(mode.outputs, id: \.self) { i in
              Button("Record " + busName(i) + " to WAV…") { rec.start(i, rate) }
            }
          }.disabled(!live)
        }.frame(width: 94)
      }
    }.sheet(isPresented: $showComposite) {
      CompositeEditor(mode: mode, rec: rec, live: live, rate: rate)
    }.help(rec.message.isEmpty ? "Record a stereo output bus" : rec.message)
  }
}

struct CompositeMap: Codable, Equatable {
  var width = 4
  var lanes = Array(repeating: Int32(-1), count: 8)
  static func initial(_ mode: Mode) -> CompositeMap {
    var m = CompositeMap()
    for (j, i) in mode.outputs.prefix(4).enumerated() {
      m.lanes[2 * j] = Int32(2 * i)
      m.lanes[2 * j + 1] = Int32(2 * i + 1)
    }
    return m
  }
  func valid(_ mode: Mode) -> Bool {
    [2, 4, 6, 8].contains(width) && lanes.count == 8
      && lanes.allSatisfy { $0 == -1 || ($0 >= 0 && mode.active.contains(Int($0) / 2)) }
  }
  var selection: [Int32] { Array(lanes.prefix(width)) }
  var raw: Bool { selection.contains { $0 >= 0 && isInput(Int($0) / 2) } }
  static func load(_ mode: Mode) -> CompositeMap {
    if let data = UserDefaults.standard.data(forKey: mode.key("composite")),
      let m = try? JSONDecoder().decode(Self.self, from: data), m.valid(mode)
    {
      return m
    }
    return initial(mode)
  }
}
struct CompositeEditor: View {
  let mode: Mode
  @ObservedObject var rec: Recorder
  let live: Bool, rate: Int
  @Environment(\.dismiss) var dismiss
  @State private var map = CompositeMap()
  var body: some View {
    VStack(alignment: .leading, spacing: 12) {
      Text("Composite WAV").font(.title2.bold())
      Picker("Channels", selection: $map.width) {
        ForEach([2, 4, 6, 8], id: \.self) { n in Text(String(n)).tag(n) }
      }.pickerStyle(.segmented)
      Text("Choose a source for each channel in one interleaved recording.").foregroundStyle(
        .secondary)
      ForEach(0..<map.width, id: \.self) { j in
        Picker("Channel " + String(j + 1), selection: $map.lanes[j]) {
          Text("Silence").tag(Int32(-1))
          ForEach(mode.outputs + mode.inputs, id: \.self) { i in
            let name = (isInput(i) ? "RAW • " : "Bus • ") + labels[i]
            Text(name + "   L").tag(Int32(i * 2))
            Text(name + "   R").tag(Int32(i * 2 + 1))
          }
        }
      }
      if map.raw {
        Text("Raw inputs include muted microphones and bypass solo, faders and effects.")
          .foregroundStyle(.orange)
      } else {
        Text("Bus channels follow master mute and processing.").foregroundStyle(.secondary)
      }
      HStack {
        Button("Reset") { map = CompositeMap.initial(mode) }
        Spacer()
        Button("Done") { dismiss() }
        Button(map.raw ? "Record including raw inputs…" : "Record WAV…") {
          let panel = NSSavePanel()
          panel.allowedContentTypes = [.wav]
          panel.nameFieldStringValue = "Bridge-Composite.wav"
          guard panel.runModal() == .OK, let url = panel.url, live else { return }
          rec.composite(map, mode, rate, url)
          if rec.active { dismiss() }
        }.disabled(!live || rec.active || !map.selection.contains(where: { $0 >= 0 }))
      }
      if !live {
        Text("Start the mixer to record.").font(.caption)
      } else if !rec.message.isEmpty {
        Text(rec.message).font(.caption)
      }
    }.padding(22).frame(width: 480).onAppear { map = CompositeMap.load(mode) }
      .onDisappear {
        UserDefaults.standard.set(try? JSONEncoder().encode(map), forKey: mode.key("composite"))
      }
  }
}
