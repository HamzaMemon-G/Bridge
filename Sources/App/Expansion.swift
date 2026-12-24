import Darwin
import SwiftUI

struct Wet: Codable, Equatable {
  var delay = 0.0, room = 0.0, pre = false
}
struct Shape: Codable, Equatable {
  static let ranges: [ClosedRange<Double>] = [40...250, 260...1000, 1010...4000, 4010...16000]
  var cuts = [120.0, 450, 1800, 6000]
  var attack = 2.5, release = 100.0
  var valid: Bool {
    cuts.count == 4 && cuts.indices.allSatisfy { Self.ranges[$0].contains(cuts[$0]) }
      && (0.1...100).contains(attack) && (10...1500).contains(release)
  }
  func apply(_ i: UInt) {
    compressor_shape(
      i, UInt32(cuts[0]), UInt32(cuts[1]), UInt32(cuts[2]), UInt32(cuts[3]),
      UInt32((attack * 10).rounded()), UInt32(release))
  }
  func label(_ k: Int) -> String {
    if k == 0 { return "< " + String(Int(cuts[0])) + " Hz" }
    if k == 4 { return "> " + String(Int(cuts[3])) + " Hz" }
    return String(Int(cuts[k - 1])) + "–" + String(Int(cuts[k])) + " Hz"
  }
}
struct Bands: Codable, Equatable {
  var on = false
  var amounts = Array(repeating: 0.5, count: 5)
  var custom: Shape?
  var shape: Shape {
    get {
      if let custom, custom.valid { return custom }
      return Shape()
    }
    set { custom = newValue }
  }
  var valid: Bool {
    (custom?.valid ?? true) && amounts.count == 5 && amounts.allSatisfy { (0...1).contains($0) }
  }
  var values: [Double] {
    get { valid ? amounts : Bands().amounts }
    set { amounts = newValue }
  }
}
struct MixTools: Codable, Equatable {
  var enabled = false, ms = 250.0, feedback = 0.35, decay = 0.6
  var playerBands: [Double]?
  var bypassPlayer: Bool?
  var gains: [Double] {
    get {
      if let playerBands, playerBands.count == 6 { return playerBands }
      return Array(repeating: 0, count: 6)
    }
    set { playerBands = newValue }
  }
  var bypass: Bool {
    get { bypassPlayer ?? false }
    set { bypassPlayer = newValue }
  }
  var direct = false, routes = 0, gain = 1.0
  func apply() {
    wet_config(enabled ? 1 : 0, Float(ms), Float(feedback), Float(decay))
    for (k, v) in gains.enumerated() { player_eq(UInt(k), bypass ? 0 : Float(v)) }
    deck_route(direct ? UInt32(256 | (routes & 255)) : 0, Float(gain))
  }
}
extension SceneData {
  var tools: MixTools {
    get { expansion ?? MixTools() }
    set { expansion = newValue }
  }
  subscript(wire i: Int) -> Wire {
    get { wires?[i] ?? Wire() }
    set {
      if wires == nil { wires = [:] }
      wires?[i] = newValue
    }
  }
}
struct ToolPanel: View {
  @ObservedObject var d: Desk
  @Environment(\.dismiss) var dismiss
  @State private var tab = 0
  @State private var busID = 5
  var t: Binding<MixTools> { $d.config.tools }
  func level(_ name: String, _ v: Binding<Double>, _ max: Double = 1) -> some View {
    HStack {
      Text(name).frame(width: 124, alignment: .leading)
      Slider(value: v, in: 0...max)
      Text(v.wrappedValue, format: .percent.precision(.fractionLength(0))).monospacedDigit().frame(
        width: 52)
    }
  }
  func group(_ title: String, _ ids: [Int]) -> some View {
    Section(title) {
      HStack {
        Text("Channel").frame(width: 135, alignment: .leading)
        Text("Delay").frame(maxWidth: .infinity)
        Text("Room").frame(maxWidth: .infinity)
        Text("Pre").frame(width: 48)
      }.foregroundStyle(.secondary)
      ForEach(ids, id: \.self) { i in
        let v = $d.config.channels[i].rack.sendFX
        HStack {
          Text(d.config.channels[i].title(i)).lineLimit(1).frame(width: 135, alignment: .leading)
          if isInput(i) && d.config.devices[i] == "VBAN" {
            Text("VBAN return protected").foregroundStyle(.secondary)
            Spacer()
          } else {
            Slider(value: v.delay).accessibilityLabel("Delay")
            Slider(value: v.room).accessibilityLabel("Room")
            if isInput(i) {
              Toggle("Pre", isOn: v.pre).labelsHidden().frame(width: 48)
            } else {
              Spacer().frame(width: 48)
            }
          }
        }
      }
    }
  }
  var body: some View {
    VStack {
      Picker("Tools", selection: $tab) {
        Text("Sends & returns").tag(0)
        Text("Multiband").tag(1)
        Text("Player").tag(2)
        Text("Ducking").tag(4)
        Text("Packets").tag(3)
      }.pickerStyle(.segmented).labelsHidden()
      Form {
        switch tab {
        case 0:
          Section {
            Toggle("Shared effects", isOn: t.enabled)
            HStack {
              Text("Delay time")
              Slider(value: t.ms, in: 25...750, step: 1)
              Text("\(Int(d.config.tools.ms)) ms").monospacedDigit()
            }
            level("Delay feedback", t.feedback, 0.88)
            level("Room decay", t.decay, 0.93)
          }
          group("Input sends • Pre follows mute and solo", d.mode.inputs)
          group("Bus returns • Includes any VBAN transmissions on these buses", d.mode.outputs)
        case 1:
          Section("Stereo bus compressor") {
            Picker("Bus", selection: $busID) {
              ForEach(d.mode.bits, id: \.self) { k in Text(d.mode.name(k)).tag(masters[k]) }
            }.pickerStyle(.segmented)
            Toggle("Enable compression", isOn: $d.config.channels[busID].rack.bands.on)
            ForEach(0..<5, id: \.self) { k in
              level(
                d.config.channels[busID].rack.bands.shape.label(k),
                $d.config.channels[busID].rack.bands.values[k])
            }
          }
          ShapeControls(shape: $d.config.channels[busID].rack.bands.shape)
        case 2:
          Section("Playlist output") {
            Toggle("Send directly to buses", isOn: t.direct)
            if d.config.tools.direct {
              level("Player volume", t.gain, 2)
              ForEach(d.mode.bits, id: \.self) { k in
                let bit = 1 << k
                Toggle(
                  d.mode.name(k) + "   " + d.config.channels[masters[k]].title(masters[k]),
                  isOn: Binding(
                    get: { d.config.tools.routes & bit != 0 },
                    set: { on in
                      var r = d.config.tools.routes
                      if on { r |= bit } else { r &= ~bit }
                      d.config.tools.routes = r
                    }))
              }
              Text(
                "Direct playback bypasses input mute and solo. Selected buses can transmit over VBAN. With no buses selected playback advances silently."
              )
            } else {
              Text(d.mode == .standard ? "Playback follows Main." : "Playback follows Aux.")
            }
          }
          Section("Player EQ • before routing") {
            HStack {
              Toggle("Bypass", isOn: t.bypass)
              Spacer()
              Button("Flat") { d.config.tools.playerBands = nil }
            }
            ForEach(0..<6, id: \.self) { k in
              let v = t.gains[k]
              HStack {
                Text(["60 Hz", "160 Hz", "500 Hz", "1.5 kHz", "4.5 kHz", "12 kHz"][k]).frame(
                  width: 74)
                Slider(value: v, in: -18...18, step: 0.5)
                Text(String(format: "%+.1f dB", v.wrappedValue)).monospacedDigit().frame(width: 82)
              }
            }
          }
        case 4: DuckEditor(d: d)
        default:
          if d.running {
            TimelineView(.periodic(from: .now, by: 1)) { _ in
              MetricsView(report: SessionReport(d.config, d.mode), live: true)
            }
          } else if let last = d.lastReport {
            MetricsView(report: last, live: false)
          } else {
            Text(
              "Start the engine to measure audio timing. The last session stays here after Stop until you quit Bridge."
            )
          }
        }
      }.formStyle(.grouped)
      HStack {
        Spacer()
        Button("Done") { dismiss() }.keyboardShortcut(.defaultAction)
      }
    }.padding().frame(width: 630, height: 530)
  }
}

struct ShapeControls: View {
  @Binding var shape: Shape
  var body: some View {
    Section("Crossovers and timing") {
      ForEach(0..<4, id: \.self) { k in
        HStack {
          Text("Split " + String(k + 1))
          Slider(value: $shape.cuts[k], in: Shape.ranges[k], step: 10)
          Text(String(Int(shape.cuts[k])) + " Hz").monospacedDigit().frame(width: 86)
        }
      }
      HStack {
        Text("Attack")
        Slider(value: $shape.attack, in: 0.1...100, step: 0.1)
        Text(String(format: "%.1f ms", shape.attack)).monospacedDigit().frame(width: 86)
      }
      HStack {
        Text("Release")
        Slider(value: $shape.release, in: 10...1500, step: 1)
        Text(String(Int(shape.release)) + " ms").monospacedDigit().frame(width: 86)
      }
      Button("Reset crossovers and timing") { shape = Shape() }
    }
  }
}
