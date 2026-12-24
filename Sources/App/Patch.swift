import SwiftUI

struct Sides: Codable, Equatable {
  var left: Int
  var right: Int
  func overlaps(_ b: Sides) -> Bool {
    left == b.left || left == b.right || (right >= 0 && (right == b.left || right == b.right))
  }
}
struct Patch: Codable, Equatable {
  var custom: [Int: Sides]?
  func sides(_ i: Int, _ n: Int) -> Sides {
    if let v = custom?[i] { return v }
    let a = 2 * min(127, max(0, self[pair: i]))
    return Sides(left: a, right: a + 1 < n ? a + 1 : -1)
  }
  mutating func select(_ i: Int, _ s: Sides?) {
    var all = custom ?? [:]
    all[i] = s
    custom = all
  }
  var pairs = [Int: Int]()
  var insert = false, rx = false, tx = false
  var input = "MIDI1", output = "MIDI2"
  subscript(pair i: Int) -> Int {
    get { pairs[i] ?? 0 }
    set { pairs[i] = newValue }
  }
  func conflict(_ i: Int, _ j: Int) -> Bool {
    isInput(i) == isInput(j) && sides(i, 256).overlaps(sides(j, 256))
  }
}
extension SceneData {
  var patch: Patch {
    get { hardware ?? Patch() }
    set { hardware = newValue }
  }
}
struct PatchPanel: View {
  @ObservedObject var d: Desk
  var patch: Binding<Patch> { $d.config.patch }
  var body: some View {
    Section("Hardware patch • individual channels") {
      ForEach(d.mode.inputs.filter(physical) + d.mode.speakers, id: \.self) { i in
        if let p = AudioPort.match(d.ports, d.config.devices[i], d.config.pins?[i]) {
          let n = Int(channelCount(p.id, isInput(i) ? 1 : 0))
          HardwareSides(d: d, i: i, n: n, port: p)

        }
      }
      Text(
        "Select hardware on the mixer first. Assign unique channels per direction. Mono duplicates an input or averages both sides of an output. Changing a source clears its sends."
      )
      Toggle("External insert on Virtual Main", isOn: patch.insert).disabled(
        d.config.matrixOut.width > 0 && !d.config.patch.insert)
      if d.config.patch.insert {
        Text(
          "A2 sends Main at unity before its fader. Stereo 2 returns the processed signal in place of Main. Use dedicated hardware ports and start at low volume. A2 no longer plays its bus or mirrors A1. Missing return means silence."
        ).foregroundStyle(.orange)
      }
    }
  }
}
struct MIDIPanel: View {
  @ObservedObject var d: Desk
  var patch: Binding<Patch> { $d.config.patch }
  var body: some View {
    Section("VBAN-MIDI • uses the audio peer and UDP ports") {
      Toggle("Receive MIDI for macro control", isOn: patch.rx)
      TextField("Incoming MIDI stream", text: patch.input)
      Toggle("Forward connected Core MIDI sources", isOn: patch.tx)
      TextField("Outgoing MIDI stream", text: patch.output)
      Text(
        "Use only on a trusted LAN. A matching sender can trigger learned macros. Use Keys to learn notes or controllers and connect local sources. Network MIDI is never forwarded."
      )
    }
  }
}

struct HardwareSides: View {
  @ObservedObject var d: Desk
  let i: Int, n: Int, port: AudioPort
  var sides: Sides { d.config.patch.sides(i, n) }
  func choose(_ side: WritableKeyPath<Sides, Int>) -> Binding<Int> {
    Binding(
      get: { sides[keyPath: side] },
      set: { v in
        var s = sides
        let old = s[keyPath: side]
        if old == v { return }
        if side == \.left && s.right == v { s.right = old }
        if side == \.right && s.left == v {
          s.left = old >= 0 ? old : s.left
          if old < 0 { return }
        }
        s[keyPath: side] = v
        var cfg = d.config
        if isInput(i) {
          cfg.channels[i].mask = 0
          cfg.channels[i].rack.wet = nil
          cfg.channels[i].rack.mapping = nil
        }
        if i == 1 || i == 6 { cfg.patch.insert = false }
        cfg.patch.select(i, s)
        d.config = cfg
      })
  }
  var body: some View {
    VStack(alignment: .leading) {
      Text((isInput(i) ? labels[i] : busName(i)) + " • " + port.name).lineLimit(1)
      HStack {
        Picker("L", selection: choose(\.left)) {
          ForEach(0..<n, id: \.self) { Text(String($0 + 1)).tag($0) }
        }
        Picker("R", selection: choose(\.right)) {
          Text("Mono").tag(-1)
          ForEach(0..<n, id: \.self) { k in
            Text(String(k + 1)).tag(k).disabled(k == sides.left && sides.right < 0)
          }
        }
      }
    }
  }
}
