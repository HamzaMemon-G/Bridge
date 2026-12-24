import AVFoundation
import CoreMIDI
import SwiftUI

struct MacroStep: Codable, Equatable, Identifiable {
  var id = UUID()
  var target = 0, action = 15, scene = ""
  var value = 0.0
  var script: String?
  static let actions = [
    "Toggle mute", "Toggle solo", "Toggle mono", "Fader", "Pan", "A1", "A2", "A3", "B1", "B2",
    "Recall scene", "Mute all outputs", "A4", "A5", "B3", "No action", "Mute", "Unmute",
    "Set gain (dB)", "Adjust gain (dB)", "Toggle shared FX", "Player pause / resume", "Player stop",
    "Toggle multiband", "Mixer script", "Exclusive solo", "Clear solos", "Toggle insert bypass",
    "Toggle true peak", "Player previous", "Player next", "Player restart", "Toggle playlist loop",
    "Player play",
  ]
  var route: Int? {
    switch action {
    case 5...9: return action - 5
    case 12...14: return action - 7
    default: return nil
    }
  }
  var global: Bool { [10, 11, 15, 20, 21, 22, 24, 26, 29, 30, 31, 32, 33].contains(action) }
  func targets(_ mode: Mode) -> [Int] {
    if route != nil || action == 1 || action == 25 { return mode.inputs }
    return action == 23 || action == 28 ? mode.outputs : mode.active
  }
}
struct BindingSlot: Codable, Equatable {
  static let modifiers: [EventModifiers] = [
    .command, [.command, .shift], [.command, .option], [.command, .option, .shift],
  ]
  static let prefixes = ["⌘", "⇧⌘", "⌥⌘", "⇧⌥⌘"]
  static func key(_ i: Int) -> String { prefixes[i / 8] + String(i % 8 + 1) }
  var name = ""
  var midi: Int?
  var releaseSlot: Int?
  var edge: Bool?
  var steps: [MacroStep]
  init(target: Int = 0, action: Int = 15, midi: Int? = nil) {
    self.midi = midi
    steps = [MacroStep(target: target, action: action)]
  }
  private struct Legacy: Decodable { let target: Int, action: Int, midi: Int?, scene: String }
  static func load(_ data: Data?, _ mode: Mode) -> [BindingSlot] {
    var result = (0..<32).map {
      BindingSlot(target: mode.active[$0 % mode.active.count], action: $0 < 8 ? 0 : 15)
    }
    guard let data else { return result }
    let decoder = JSONDecoder()
    if let saved = try? decoder.decode([BindingSlot].self, from: data) {
      for (i, s) in saved.prefix(32).enumerated() where (1...16).contains(s.steps.count) {
        result[i] = s
      }
    } else if let old = try? decoder.decode([Legacy].self, from: data) {
      for (i, s) in old.prefix(8).enumerated() {
        result[i] = BindingSlot(target: s.target, action: s.action, midi: s.midi)
        result[i].steps[0].scene = s.scene
      }
    }
    return result
  }
}
final class Remote: ObservableObject {
  @Published var slots = BindingSlot.load(nil, Mode.last)
  @Published var learning: Int?
  @Published var connected = false
  @Published var message = "MIDI off"
  private var client = MIDIClientRef(), port = MIDIPortRef()
  @Published var destination: MIDIEndpointRef = 0
  @Published var destinations: [MIDIEndpointRef: String] = [:]
  private var output = MIDIPortRef()
  private var sent: [Int: (UInt32, Double)] = [:]
  static func response(_ s: MacroStep, _ mix: SceneData, _ mode: Mode) -> UInt8? {
    guard s.targets(mode).contains(s.target) else { return nil }
    let c = mix.channels[s.target]
    switch s.action {
    case 0, 16, 17: return c.mute ? 127 : 0
    case 27: return mix[au: s.target].dry ? 127 : 0
    case 28: return c.rack.safe ? 127 : 0
    case 1, 25: return c.solo ? 127 : 0
    case 2: return c.mono ? 127 : 0
    case 3, 18, 19: return UInt8(clamping: Int(((c.db + 60) * 127 / 72).rounded()))
    case 4: return UInt8(clamping: Int((64 + c.pan * (c.pan > 0 ? 63 : 64)).rounded()))
    case 23: return c.rack.bands.on ? 127 : 0
    default:
      guard let b = s.route, mode.bits.contains(b) else { return nil }
      return c.mask & (1 << b) != 0 ? 127 : 0
    }
  }
  static func feedbackWord(_ key: Int, _ step: MacroStep, _ mix: SceneData, _ mode: Mode) -> UInt32?
  {
    guard (0...65535).contains(key), step.targets(mode).contains(step.target) else { return nil }
    let header = UInt32(0x2000_0000) | (UInt32(key) << 8)
    if key >> 12 == 14 && key & 255 == 0 {
      let channel = mix.channels[step.target]
      let value: Double
      switch step.action {
      case 3: value = (channel.db + 60) * 16383 / 72
      case 4: value = 8192 + channel.pan * (channel.pan > 0 ? 8191 : 8192)
      default: return nil
      }
      guard value.isFinite else { return nil }
      let v = UInt32(min(16383, max(0, value.rounded())))
      return header | ((v & 127) << 8) | (v >> 7)
    }
    guard [9, 11].contains(key >> 12), key & 255 < 128, let v = response(step, mix, mode), v <= 127
    else { return nil }
    return header | UInt32(v)
  }
  func feedback(_ mix: SceneData) {
    guard connected, destination != 0, output != 0, let mode = desk?.mode else { return }
    var used = Set<Int>()
    for slot in slots {
      guard let key = slot.midi, let step = slot.steps.first,
        let v = Self.feedbackWord(key, step, mix, mode),
        used.insert(key).inserted, sent[key]?.0 != v
      else { continue }
      var list = MIDIEventList()
      var word = v
      let ok = withUnsafeMutablePointer(to: &list) { ptr in
        let start = MIDIEventListInit(ptr, ._1_0)
        _ = MIDIEventListAdd(ptr, MemoryLayout<MIDIEventList>.size, start, 0, 1, &word)
        return MIDISendEventList(output, destination, ptr) == 0
      }
      if !ok {
        destination = 0
        message = "Feedback unavailable"
        return
      }
      sent[key] = (v, ProcessInfo.processInfo.systemUptime)
    }
  }
  func refreshFeedback() {
    sent.removeAll()
    if let d = desk { feedback(d.config) }
  }
  weak var desk: Desk?
  func load(_ mode: Mode) {
    learning = nil
    slots = BindingSlot.load(UserDefaults.standard.data(forKey: mode.key("macros")), mode)
  }
  func save() {
    UserDefaults.standard.set(
      try? JSONEncoder().encode(slots), forKey: (desk?.mode ?? Mode.last).key("macros"))
  }
  func execute(_ k: Int, _ v: Int = 127, keyboard: Bool = false, bend: Bool = false) {
    guard let d = desk, slots.indices.contains(k) else { return }
    var mix = d.config
    var transport = [Int]()
    for s in slots[k].steps {
      let i = s.target
      guard s.global || s.targets(d.mode).contains(i) else { continue }
      if bend && s.action != 3 && s.action != 4 { continue }
      if !keyboard && v == 0 && s.action != 3 && s.action != 4 { continue }
      switch s.action {
      case 0: mix.channels[i].mute.toggle()
      case 1: mix.channels[i].solo.toggle()
      case 2: mix.channels[i].mono.toggle()
      case 3: mix.channels[i].db = keyboard ? 0 : Double(v) * 72 / (bend ? 16383 : 127) - 60
      case 4:
        let middle = bend ? 8192 : 64
        mix.channels[i].pan =
          keyboard ? 0 : Double(v - middle) / Double(v > middle ? middle - 1 : middle)
      case 5...9, 12...14:
        if let bit = s.route, d.mode.bits.contains(bit), !mix.blocked(i, bit) {
          mix.channels[i].mask ^= 1 << bit
        }
      case 10:
        if let channels = d.scenes[s.scene], let next = d.normalizedScene(channels) {
          mix.channels = next
        }
      case 11: for j in d.mode.outputs { mix.channels[j].mute = true }
      case 16, 17: mix.channels[i].mute = s.action == 16
      case 18, 19:
        mix.channels[i].db = min(12, max(-60, s.value + (s.action == 19 ? mix.channels[i].db : 0)))
      case 20: mix.tools.enabled.toggle()
      case 21, 22, 29...33: transport.append(s.action)
      case 24:
        do { mix = try MixScript.run(s.script ?? "", mix, d.mode) } catch {
          message = error.localizedDescription
          d.status = "Macro " + BindingSlot.key(k) + " • " + error.localizedDescription
          return
        }
      case 25: for j in d.mode.inputs { mix.channels[j].solo = j == i }
      case 26: for j in d.mode.inputs { mix.channels[j].solo = false }
      case 27: mix[au: i].dry.toggle()
      case 28: mix.channels[i].rack.safe.toggle()
      case 23: mix.channels[i].rack.bands.on.toggle()
      default: break
      }
    }
    if mix != d.config { d.config = mix }
    for action in transport {
      d.player.command(action, d.config.rate)
    }
  }
  @Published var networkRX = false
  private var networkTX = false
  private static weak var receiver: Remote?
  private var held = Set<Int>()
  func beginNetwork(_ patch: Patch) {
    endNetwork()
    networkTX = patch.tx
    networkRX = patch.rx
    guard networkRX else { return }
    Remote.receiver = self
    midi_notify {
      DispatchQueue.main.async { Remote.receiver?.drainNetwork() }
    }
    drainNetwork()
  }
  private func drainNetwork() {
    guard networkRX else { return }
    for _ in 0..<64 {
      let word = midi_next()
      if word == 0 { return }
      handle(word, network: true)
    }
    DispatchQueue.main.async { [weak self] in self?.drainNetwork() }
  }
  func endNetwork() {
    midi_notify(nil)
    Remote.receiver = nil
    networkTX = false
    networkRX = false
    held.removeAll()
    learning = nil
  }
  func handle(_ word: UInt32, network: Bool = false) {
    guard network ? networkRX : connected, word >> 28 == 2 else { return }
    let type = (word >> 20) & 15
    let bend = type == 14
    let k = Int((word >> 8) & (bend ? 0xff00 : 0xffff))
    if !network {
      if destination != 0, let (v, t) = sent[k], v & 0xffffff == word & 0xffffff,
        ProcessInfo.processInfo.systemUptime - t < 0.05
      {
        return
      }
      if networkTX { _ = midi_send(word) }
    }
    if bend {
      guard word & 0x8080 == 0 else { return }
      if let slot = learning {
        guard let action = slots[slot].steps.first?.action, [3, 4].contains(action) else {
          message = "Select Fader or Pan first for pitch bend"
          return
        }
        slots[slot].midi = k
        learning = nil
        save()
        return
      }
      let value = Int((word >> 8) & 127) + Int(word & 127) * 128
      for j in slots.indices where slots[j].midi == k { execute(j, value, bend: true) }
      return
    }
    guard type == 8 || type == 9 || type == 11 else { return }
    let key = Int((word >> 8) & 65535) | (type == 8 ? 0x1000 : 0)
    let value = type == 8 ? 0 : Int(word & 127)
    if let k = learning {
      guard value > 0 else { return }
      slots[k].midi = key
      learning = nil
      save()
      return
    }
    let token = network ? key + 65536 : key
    let prior = held.contains(token)
    if value == 0 { held.remove(token) } else { held.insert(token) }
    for k in slots.indices where slots[k].midi == key {
      let s = slots[k]
      if value == 0, prior, let release = s.releaseSlot, release != k,
        slots.indices.contains(release)
      {
        execute(release, keyboard: true)
      }
      if s.edge == true && (prior || value == 0) { continue }
      if type != 8 { execute(k, value) }
    }
  }
  func disconnect() {
    destination = 0
    destinations.removeAll()
    sent.removeAll()
    if output != 0 {
      MIDIPortDispose(output)
      output = 0
    }
    held.removeAll()
    connected = false
    learning = nil
    if port != 0 {
      MIDIPortDispose(port)
      port = 0
    }
    if client != 0 {
      MIDIClientDispose(client)
      client = 0
    }
    message = "MIDI off"
  }
  func connect() {
    disconnect()
    guard MIDIClientCreateWithBlock("Bridge" as CFString, &client, nil) == 0 else {
      message = "MIDI unavailable"
      return
    }
    let result = MIDIInputPortCreateWithProtocol(client, "Control" as CFString, ._1_0, &port) {
      [weak self] events, _ in
      var packet = UnsafeRawPointer(events).advanced(
        by: MemoryLayout<MIDIEventList>.offset(of: \.packet)!
      ).assumingMemoryBound(to: MIDIEventPacket.self)
      for _ in 0..<events.pointee.numPackets {
        let words = UnsafeRawPointer(packet).advanced(
          by: MemoryLayout<MIDIEventPacket>.offset(of: \.words)!
        ).assumingMemoryBound(to: UInt32.self)
        var j = 0
        while j < Int(packet.pointee.wordCount) {
          let word = words[j]
          if word >> 28 == 2 { DispatchQueue.main.async { [weak self] in self?.handle(word) } }
          j += [1, 1, 1, 2, 2, 4, 1, 1, 2, 2, 2, 3, 3, 4, 4, 4][Int(word >> 28)]
        }
        packet = UnsafePointer(MIDIEventPacketNext(packet))
      }
    }
    guard result == 0 else {
      disconnect()
      message = "MIDI port unavailable"
      return
    }
    var n = 0
    for i in 0..<MIDIGetNumberOfSources() {
      if MIDIPortConnectSource(port, MIDIGetSource(i), nil) == 0 { n += 1 }
    }
    if MIDIOutputPortCreate(client, "Feedback" as CFString, &output) == 0 {
      for j in 0..<MIDIGetNumberOfDestinations() {
        let id = MIDIGetDestination(j)
        var name: Unmanaged<CFString>?
        if MIDIObjectGetStringProperty(id, kMIDIPropertyDisplayName, &name) == 0, let name = name {
          destinations[id] = name.takeRetainedValue() as String
        }
      }
    }
    connected = true
    message = "MIDI sources  " + String(n)
  }
}
struct StepEditor: View {
  @ObservedObject var desk: Desk
  @State private var editing = false
  @Binding var step: MacroStep
  let mode: Mode
  let scenes: [String]
  var body: some View {
    VStack(alignment: .leading) {
      HStack {
        Picker("Action", selection: $step.action) {
          ForEach(MacroStep.actions.indices, id: \.self) { j in
            if let bit = MacroStep(action: j).route {
              if mode.bits.contains(bit) { Text("Toggle " + mode.name(bit)).tag(j) }
            } else {
              Text(MacroStep.actions[j]).tag(j)
            }
          }
        }.labelsHidden().frame(width: 172).onChange(of: step.action) {
          let options = step.targets(mode)
          if !options.contains(step.target) { step.target = options[0] }
        }
        if step.action == 24 {
          Button(step.script == nil ? "Write script" : "Edit script") { editing = true }
            .sheet(isPresented: $editing) { ScriptEditor(step: $step, d: desk) }
        } else if step.action == 10 {
          Picker("Scene", selection: $step.scene) {
            Text("Select scene").tag("")
            ForEach(scenes, id: \.self) { Text($0).tag($0) }
          }.labelsHidden()
        } else if !step.global {
          Picker("Channel", selection: $step.target) {
            ForEach(step.targets(mode), id: \.self) { i in Text(labels[i]).tag(i) }
          }.labelsHidden()
        }
      }
      if step.action == 18 || step.action == 19 {
        HStack {
          Slider(value: $step.value, in: -60...12, step: 0.5)
          Text(String(format: "%+.1f dB", step.value)).monospacedDigit()
        }
      }
    }
  }
}
struct Macros: View {
  @ObservedObject var remote: Remote
  @ObservedObject var desk: Desk
  @Environment(\.dismiss) var dismiss
  @State private var index = 0
  var slot: Binding<BindingSlot> { $remote.slots[index] }
  var body: some View {
    VStack(alignment: .leading, spacing: 12) {
      HStack {
        Text("Shortcuts & MIDI").font(.title2.bold())
        Spacer()
        Text(remote.message)
        Button(remote.connected ? "Disconnect" : "Connect MIDI") {
          if remote.connected { remote.disconnect() } else { remote.connect() }
        }
      }
      if remote.connected {
        Picker("MIDI feedback", selection: $remote.destination) {
          Text("Off").tag(MIDIEndpointRef(0))
          ForEach(remote.destinations.keys.sorted(), id: \.self) { id in
            Text(remote.destinations[id] ?? "").tag(id)
          }
        }.onChange(of: remote.destination) { remote.refreshFeedback() }
      }
      Picker("Bank", selection: Binding(get: { index / 8 }, set: { index = $0 * 8 + index % 8 })) {
        ForEach(0..<4, id: \.self) { i in
          Text("Bank \(i+1)   " + BindingSlot.prefixes[i] + "1–8").tag(i)
        }
      }.pickerStyle(.segmented).labelsHidden()
      HStack(alignment: .top, spacing: 16) {
        VStack(spacing: 4) {
          ForEach(0..<8, id: \.self) { n in
            let i = index / 8 * 8 + n
            let item = remote.slots[i]
            Button {
              index = i
            } label: {
              HStack {
                Text(BindingSlot.key(i)).monospaced().frame(width: 54, alignment: .leading)
                Text(item.name.isEmpty ? "Macro \(i+1)" : item.name).lineLimit(1)
                Spacer()
                if item.midi != nil { Image(systemName: "pianokeys") }
              }.padding(9).background(
                index == i ? Brand.signal.opacity(0.32) : Color.secondary.opacity(0.08),
                in: RoundedRectangle(cornerRadius: 6))
            }.buttonStyle(.plain)
          }
        }.frame(width: 190)
        Divider()
        VStack(alignment: .leading) {
          HStack {
            TextField("Macro name", text: slot.name)
            Button("Run " + BindingSlot.key(index)) { remote.execute(index, keyboard: true) }
          }
          HStack {
            Text(
              slot.wrappedValue.midi.map {
                ($0 >> 12 == 14
                  ? "14-bit • Ch " + String((($0 >> 8) & 15) + 1) : String(format: "MIDI %04X", $0))
              } ?? "No MIDI assignment"
            ).monospaced()
            Spacer()
            Button(remote.learning == index ? "Cancel" : "Learn") {
              remote.learning = remote.learning == index ? nil : index
            }.disabled(!remote.connected && !remote.networkRX).help(
              "Learn Note, CC or 14-bit pitch bend. Choose Fader or Pan first for pitch bend.")
            Button("Clear MIDI") {
              remote.learning = nil
              slot.wrappedValue.midi = nil
            }
          }
          HStack {
            Toggle(
              "Press once",
              isOn: Binding(
                get: { slot.wrappedValue.edge ?? false }, set: { slot.wrappedValue.edge = $0 }))
            Picker(
              "On release",
              selection: Binding(
                get: { slot.wrappedValue.releaseSlot ?? -1 },
                set: { slot.wrappedValue.releaseSlot = $0 < 0 ? nil : $0 })
            ) {
              Text("None").tag(-1)
              ForEach(remote.slots.indices.filter { $0 != index }, id: \.self) { k in
                Text(BindingSlot.key(k) + " " + remote.slots[k].name).tag(k)
              }
            }
          }.help("MIDI only. Press once ignores repeats until note-off or controller zero.")
          Divider()
          ScrollView {
            VStack(spacing: 12) {
              ForEach(slot.steps) { $step in
                HStack {
                  StepEditor(
                    desk: desk, step: $step, mode: desk.mode, scenes: desk.scenes.keys.sorted())
                  Button {
                    move(step.id, -1)
                  } label: {
                    Image(systemName: "chevron.up")
                  }.disabled(step.id == slot.wrappedValue.steps.first?.id)
                  Button {
                    move(step.id, 1)
                  } label: {
                    Image(systemName: "chevron.down")
                  }.disabled(step.id == slot.wrappedValue.steps.last?.id)
                  Button {
                    let id = step.id
                    slot.wrappedValue.steps.removeAll { $0.id == id }
                  } label: {
                    Image(systemName: "minus.circle")
                  }.disabled(slot.wrappedValue.steps.count == 1)
                }.buttonStyle(.borderless)
                Divider()
              }
            }
          }.id(index)
          Button("Add action") { slot.wrappedValue.steps.append(MacroStep()) }.disabled(
            slot.wrappedValue.steps.count >= 16)
        }.id(index)
      }.frame(height: 340)
      HStack {
        Text(
          "Actions run top to bottom. Shortcuts work with the mixer focused. Fader and Pan follow MIDI or reset to neutral from the keyboard."
        ).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        Spacer()
        Button("Done") { dismiss() }.keyboardShortcut(.defaultAction)
      }
    }.padding(20).frame(width: 760).onChange(of: index) { remote.learning = nil }.onChange(
      of: remote.slots
    ) {
      remote.save()
      remote.refreshFeedback()
    }.onDisappear {
      remote.learning = nil
      remote.save()
    }
  }
  func move(_ id: UUID, _ delta: Int) {
    var items = slot.wrappedValue.steps
    guard let i = items.firstIndex(where: { $0.id == id }), items.indices.contains(i + delta) else {
      return
    }
    items.swapAt(i, i + delta)
    slot.wrappedValue.steps = items
  }
}
final class Player: ObservableObject {
  @Published var playing = false
  @Published var paused = false
  @Published var error = ""
  @Published var tracks: [URL] = []
  @Published var current = 0
  @Published var loop = false
  @Published var position = 0.0
  var rate = 48000
  var timer: Timer?, file: AVAudioFile?, buffer: AVAudioPCMBuffer?
  var interleaved = [Float](repeating: 0, count: 8192)
  var duration: Double { Double(file?.length ?? 0) / Double(rate) }
  func stop() {
    timer?.invalidate()
    timer = nil
    deck_play(0)
    pause_player(0)
    file = nil
    buffer = nil
    playing = false
    paused = false
    position = 0
  }
  func command(_ action: Int, _ hz: Int) {
    switch action {
    case 21: if playing { togglePause() }
    case 22: stop()
    case 32: loop.toggle()
    case 29, 30, 31, 33:
      guard !tracks.isEmpty else { return }
      if action == 33 && playing {
        if paused { togglePause() }
        return
      }
      let index = current + (action == 29 ? -1 : action == 30 ? 1 : 0)
      if !tracks.indices.contains(index) && !loop { return }
      rate = hz
      select((index + tracks.count) % tracks.count)
    default: break
    }
  }
  func togglePause() {
    paused.toggle()
    pause_player(paused ? 1 : 0)
  }
  func open(_ hz: Int) {
    let p = NSOpenPanel()
    p.allowedContentTypes = [.audio]
    p.allowsMultipleSelection = true
    guard p.runModal() == .OK, !p.urls.isEmpty else { return }
    tracks = p.urls
    rate = hz
    select(0)
  }
  func load(_ url: URL, _ hz: Int) {
    tracks = [url]
    rate = hz
    select(0)
  }
  func select(_ i: Int) {
    guard tracks.indices.contains(i) else { return }
    stop()
    current = i
    do {
      let f = try AVAudioFile(forReading: tracks[i])
      guard f.length > 0, f.processingFormat.sampleRate == Double(rate),
        f.processingFormat.channelCount <= 2
      else {
        error = "Choose a mono or stereo file at " + String(rate) + " Hz."
        return
      }
      file = f
      buffer = AVAudioPCMBuffer(pcmFormat: f.processingFormat, frameCapacity: 4096)
      seek_player()
      deck_play(1)
      playing = true
      fill()
      if playing {
        let t = Timer(timeInterval: 0.025, repeats: true) { [weak self] _ in self?.fill() }
        timer = t
        RunLoop.main.add(t, forMode: .common)
      }
    } catch { self.error = error.localizedDescription }
  }
  func seek(_ seconds: Double) {
    guard let f = file else { return }
    let index = Int64(max(0, min(duration, seconds)) * Double(rate))
    seek_player()
    f.framePosition = min(f.length - 1, index)
    position = seconds
  }
  func fill() {
    guard let f = file, let b = buffer, !paused else { return }
    let playhead = Double(max(0, f.framePosition - Int64(16384 - deck_space()))) / Double(rate)
    if abs(playhead - position) > 0.2 { position = playhead }
    do {
      for _ in 0..<3 where deck_space() >= 4096 {
        if f.framePosition >= f.length {
          if deck_space() == 16384 {
            if current + 1 < tracks.count {
              select(current + 1)
            } else if loop {
              select(0)
            } else {
              stop()
            }
          }
          break
        }
        try f.read(into: b, frameCount: AVAudioFrameCount(min(4096, f.length - f.framePosition)))
        let n = Int(b.frameLength)
        guard n > 0, let data = b.floatChannelData else {
          stop()
          return
        }
        let right = f.processingFormat.channelCount == 1 ? 0 : 1
        for j in 0..<n {
          interleaved[j * 2] = data[0][j]
          interleaved[j * 2 + 1] = data[right][j]
        }
        deck_fill(interleaved, UInt(n))
      }
    } catch {
      stop()
      self.error = error.localizedDescription
    }
  }
}
struct PlayButton: View {
  @ObservedObject var player: Player
  var live: Bool, rate: Int
  @State private var show = false
  @State private var scrub: Double?
  var body: some View {
    Button {
      show.toggle()
    } label: {
      Image(
        systemName: player.playing
          ? (player.paused ? "pause.circle.fill" : "waveform.circle.fill") : "play.fill")
    }
    .disabled(!live).help("Play through Aux or Standard Main")
    .popover(isPresented: $show) {
      VStack(alignment: .leading, spacing: 12) {
        HStack {
          Text("Player").font(.headline)
          Spacer()
          Toggle("Repeat list", isOn: $player.loop)
          Button("Open files…") { player.open(rate) }
        }
        Text("Plays into Aux, or Main in Standard. Check your sends before playback.").font(
          .caption
        ).foregroundStyle(.secondary)
        if !player.tracks.isEmpty {
          List(player.tracks.indices, id: \.self) { k in
            Button {
              player.rate = rate
              player.select(k)
            } label: {
              HStack {
                Image(systemName: player.current == k && player.playing ? "waveform" : "music.note")
                Text(player.tracks[k].lastPathComponent).lineLimit(1)
              }.foregroundStyle(player.current == k ? Brand.signal : Color.primary)
            }.buttonStyle(.plain)
          }.frame(height: 122)
          if player.playing {
            Slider(
              value: Binding(get: { scrub ?? player.position }, set: { scrub = $0 }),
              in: 0...max(player.duration, 0.001),
              onEditingChanged: { editing in
                if !editing, let x = scrub {
                  player.seek(x)
                  scrub = nil
                }
              })
          }
          HStack {
            Button(player.playing ? (player.paused ? "Resume" : "Pause") : "Play") {
              if player.playing {
                player.togglePause()
              } else {
                player.rate = rate
                player.select(player.current)
              }
            }
            Button("Stop") { player.stop() }.disabled(!player.playing)
            Button("Next") {
              player.rate = rate
              player.select(player.current + 1)
            }.disabled(player.current + 1 >= player.tracks.count)
            Spacer()
            Text(String(format: "%.1f / %.1f s", scrub ?? player.position, player.duration))
              .monospacedDigit()
          }
        }
      }.padding(16).frame(width: 390).controlSize(.regular)
    }
    .alert(
      "Playback",
      isPresented: Binding(get: { !player.error.isEmpty }, set: { _ in player.error = "" })
    ) {
      Button("OK") {}
    } message: {
      Text(player.error)
    }
  }
}
