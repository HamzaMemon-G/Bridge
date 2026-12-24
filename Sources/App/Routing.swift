import SwiftUI

struct SendMode: Codable, Equatable {
  static let names = [
    "Stereo", "Swap", "Left", "Right", "Mono", "Mono → L", "Mono → R", "Invert R", "Side stereo",
    "Mid / Side", "Center / Sub",
  ]
  var pre = false, flip = false, map = 0
  var byte: UInt64 { UInt64(map & 7) | (map >= 8 ? 32 : 0) | (pre ? 8 : 0) | (flip ? 16 : 0) }
}
struct Duck: Codable, Equatable {
  var key = -1
  var threshold = -32.0, depth = 12.0, attack = 12.0, release = 350.0
  var valid: Bool {
    (key == -1 || Mode.potato.inputs.contains(key)) && (-80...0).contains(threshold)
      && (0...48).contains(depth) && (1...500).contains(attack) && (10...3000).contains(release)
  }
}
extension Rack {
  subscript(send k: Int) -> SendMode {
    get { mapping?[k] ?? SendMode() }
    set {
      var m = mapping ?? [:]
      m[k] = newValue
      mapping = m
    }
  }
  var duck: Duck {
    get { ducking ?? Duck() }
    set { ducking = newValue }
  }
  var routeValid: Bool {
    duck.valid
      && (mapping ?? [:]).allSatisfy {
        (0..<8).contains($0.key) && SendMode.names.indices.contains($0.value.map)
      }
  }
  func applyRoute(_ i: Int) {
    if isInput(i) {
      var word: UInt64 = 0
      for k in 0..<8 { word |= self[send: k].byte << (8 * k) }
      send_modes(UInt(i), word)
    }
    let d = duck.valid ? duck : Duck()
    duck_config(
      UInt(i), Int32(d.key), Float(d.threshold), Float(d.depth), UInt32(d.attack), UInt32(d.release)
    )
  }
}
struct SendEditor: View {
  @Binding var mode: SendMode
  var body: some View {
    HStack {
      Toggle("Pre", isOn: $mode.pre).toggleStyle(.button).help(
        "Tap before channel EQ, dynamics, pan and fader. Mute and solo still apply.")
      Toggle("Ø", isOn: $mode.flip).toggleStyle(.button).help("Reverse both polarities")
    }.controlSize(.small)
    Picker("Map", selection: $mode.map) {
      ForEach(SendMode.names.indices, id: \.self) { j in Text(SendMode.names[j]).tag(j) }
    }.labelsHidden().controlSize(.small)
  }
}
struct DuckEditor: View {
  @ObservedObject var d: Desk
  @State private var target = 3
  var duck: Binding<Duck> { $d.config.channels[target].rack.duck }
  func slider(
    _ name: String, _ value: Binding<Double>, _ limits: ClosedRange<Double>, _ unit: String
  ) -> some View {
    HStack {
      Text(name).frame(width: 90, alignment: .leading)
      Slider(value: value, in: limits, step: 1)
      Text("\(Int(value.wrappedValue)) " + unit).monospacedDigit().frame(width: 85)
    }
  }
  var body: some View {
    Section("Sidechain ducking") {
      Picker("Lower this channel", selection: $target) {
        ForEach(d.mode.active.filter { !d.config.patch.insert || $0 != 1 }, id: \.self) { i in
          Text(labels[i] + " • " + d.config.channels[i].title(i)).tag(i)
        }
      }
      Picker("When this input is active", selection: duck.key) {
        Text("Off").tag(-1)
        ForEach(
          d.mode.inputs.filter { $0 != target && (!d.config.patch.insert || $0 != 1) }, id: \.self
        ) { i in Text(d.config.channels[i].title(i)).tag(i) }
      }
      slider("Threshold", duck.threshold, -80...0, "dBFS")
      slider("Reduction", duck.depth, 0...48, "dB")
      slider("Attack", duck.attack, 1...500, "ms")
      slider("Release", duck.release, 10...3000, "ms")
      Button("Reset this channel") { duck.wrappedValue = Duck() }
    }
    Section {
      Text(
        "For calls, lower Virtual Main when Stereo 1 is active. The key follows its fader and mute. It controls gain only and adds no audio to the destination."
      )
      Text(
        "Input targets react one block later. A bus target lowers its entire mix, including any key audio already routed there."
      )
    }
  }
}
