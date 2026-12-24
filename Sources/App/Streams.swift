import SwiftUI

struct Wire: Codable, Equatable {
  // Keep the original format codes 0–3 when reading older mixer settings.
  var format = 0, quality = -1
  var rxSides: Sides?
  var txLanes: [Int32]?
  var sampleRate: Int?
  static let rates = [
    8000, 11025, 12000, 16000, 22050, 24000, 32000, 44100, 48000, 64000, 88200, 96000,
  ]
  func hz(_ mix: Int) -> Int { sampleRate ?? mix }
  func filterMS(_ mix: Int, receive: Bool) -> Double {
    let rate = hz(mix)
    guard rate != mix, rate > 0, mix > 0 else { return 0 }
    let input = Double(receive ? rate : mix)
    let output = Double(receive ? mix : rate)
    return 4000 * ceil(8 * max(1, input / output)) / input
  }

  static let formats = [
    "16-bit integer", "24-bit integer", "32-bit integer", "32-bit float", "8-bit unsigned",
    "64-bit float",
  ]
  static let names = ["PCM16", "PCM24", "PCM32", "Float32", "PCM8", "Float64"]
  var encoding: Int {
    get { (0...11).contains(format) ? (format >> 2) * 2 + (format & 1) : 0 }
    set {
      guard Self.formats.indices.contains(newValue) else { return }
      format = (newValue / 2) * 4 + (newValue & 1) + (format & 2)
    }
  }
  var width: Int { txLanes?.count ?? ((format & 2) == 0 ? 0 : 1) }
  var numChannels: Int { width == 0 ? 2 : width }
  var txLabel: String {
    let mode = width == 0 ? "Stereo" : (width == 1 ? "Mono" : "\(width) ch")
    return mode + " · " + Self.names[encoding]
  }
  var rxLabel: String {
    guard let sides = rxSides else { return "Automatic" }
    func lane(_ i: Int) -> String { (0..<8).contains(i) ? String(i + 1) : "–" }
    return "L \(lane(sides.left)) · R \(lane(sides.right))"
  }
  func packetFrames(_ fallback: Int) -> Int {
    let bytes = [2, 3, 4, 4, 1, 8][encoding]
    let q = min(2, max(0, quality < 0 ? fallback : quality))
    return min(64 << q, 1436 / (bytes * max(1, numChannels)))
  }
  mutating func setWidth(_ width: Int, owner: Int) {
    guard (0...8).contains(width), masters.indices.contains(owner) else { return }
    format = (format & ~2) | (width == 1 ? 2 : 0)
    if width <= 1 {
      txLanes = nil
    } else {
      // Enabling a patch never silently exposes another bus.
      var lanes = txLanes ?? [Int32(2 * owner), Int32(2 * owner + 1)]
      if lanes.count < width { lanes += Array(repeating: -1, count: width - lanes.count) }
      txLanes = Array(lanes.prefix(width))
    }
  }
  func includes(_ bit: Int) -> Bool {
    txLanes?.contains { $0 >= 0 && Int($0) / 2 == bit } ?? false
  }
  func apply(_ i: Int, _ mode: Mode) -> Bool {
    guard mode.active.contains(i), (0...11).contains(format),
      (-1...(isInput(i) ? 4 : 2)).contains(quality)
    else { return false }
    if let rate = sampleRate, !Self.rates.contains(rate) { return false }
    guard stream_rate(UInt(i), UInt32(sampleRate ?? 0)) != 0 else { return false }
    stream_option(UInt(i), UInt32(format), Int32(quality))
    if isInput(i), let rxSides {
      guard (-1...7).contains(rxSides.left), (-1...7).contains(rxSides.right) else { return false }
      return stream_patch(UInt(i), 2, [Int32(rxSides.left), Int32(rxSides.right)]) != 0
    } else if !isInput(i), let txLanes {
      guard (2...8).contains(txLanes.count),
        txLanes.allSatisfy({ $0 == -1 || ($0 >= 0 && mode.bits.contains(Int($0) / 2)) })
      else { return false }
      return stream_patch(UInt(i), UInt(txLanes.count), txLanes) != 0
    }
    return stream_patch(UInt(i), 0, nil) != 0
  }
  static func received(_ i: Int) -> String {
    let code = Int(received_format(UInt(i)))
    let formats = ["PCM8", "PCM16", "PCM24", "PCM32", "Float32", "Float64"]
    let kind = code & 255
    return code > 0 && formats.indices.contains(kind)
      ? "\(code >> 8) ch · " + formats[kind] : "Waiting"
  }
}
struct StreamOptions: View {
  @ObservedObject var d: Desk
  var body: some View {
    Section("VBAN channel patch • format and quality") {
      ForEach(d.mode.active.filter { !isInput($0) || d.config.devices[$0] == "VBAN" }, id: \.self) {
        i in
        StreamEditor(
          w: $d.config[wire: i], i: i, mode: d.mode, mix: d.config.rate,
          defaultQuality: isInput(i) ? d.config.nq : d.config.quality)
      }
      Text(
        "To split one stream, select VBAN on each input, repeat the address and stream name, then choose different channel pairs with the same rate and receive quality."
      ).font(.caption)
    }
  }
}

private struct StreamEditor: View {
  @Binding var w: Wire
  let i: Int
  let mode: Mode
  let mix: Int
  let defaultQuality: Int
  var owner: Int { masters.firstIndex(of: i) ?? 0 }
  var title: String { isInput(i) ? "RX " + labels[i] : "TX " + mode.name(owner) }
  var body: some View {
    DisclosureGroup {
      if isInput(i) {
        ReceiveChannels(w: $w)
      } else {
        SendChannels(w: $w, mode: mode, owner: owner, quality: defaultQuality)
      }
      Picker(
        "Stream sample rate",
        selection: Binding(
          get: { w.sampleRate ?? 0 }, set: { w.sampleRate = $0 == 0 ? nil : $0 })
      ) {
        Text("Follow mixer · \(mix) Hz").tag(0)
        ForEach(Wire.rates, id: \.self) { rate in Text("\(rate) Hz").tag(rate) }
      }
      let ms = w.filterMS(mix, receive: isInput(i))
      if ms > 0 {
        let path = isInput(i) ? "\(w.hz(mix)) → \(mix)" : "\(mix) → \(w.hz(mix))"
        Text(
          path + " Hz · "
            + String(
              format: "%.2f ms filter delay. Conversion uses ordinary network scheduling.", ms)
        )
        .font(.caption).foregroundStyle(.secondary)
      }
      Picker("Network quality", selection: $w.quality) {
        Text("Follow Timing · NQ \(defaultQuality)").tag(-1)
        ForEach(0..<(isInput(i) ? 5 : 3), id: \.self) { Text("NQ \($0)").tag($0) }
      }
    } label: {
      HStack {
        Text(title)
        Spacer()
        Text(isInput(i) ? w.rxLabel : w.txLabel).foregroundStyle(.secondary)
        if w.sampleRate != nil { Text("\(w.hz(mix)) Hz").foregroundStyle(.secondary) }
        Text("NQ \(w.quality < 0 ? defaultQuality : w.quality)").monospacedDigit().foregroundStyle(
          .secondary)
      }
    }
  }
}
private struct ReceiveChannels: View {
  @Binding var w: Wire
  func side(_ label: String, _ key: WritableKeyPath<Sides, Int>) -> some View {
    let selection = Binding<Int>(
      get: { (w.rxSides ?? Sides(left: 0, right: 1))[keyPath: key] },
      set: { index in
        var s = w.rxSides ?? Sides(left: 0, right: 1)
        s[keyPath: key] = index
        w.rxSides = s
      })
    return Picker(label, selection: selection) {
      Text("Silence").tag(-1)
      ForEach(0..<8, id: \.self) { Text("Channel \($0+1)").tag($0) }
    }
  }
  var body: some View {
    Toggle(
      "Select source channels",
      isOn: Binding(
        get: { w.rxSides != nil },
        set: { w.rxSides = $0 ? Sides(left: 0, right: 1) : nil }))
    if w.rxSides != nil {
      HStack {
        side("Left", \.left)
        side("Right", \.right)
      }
      HStack {
        Text("Pairs")
        ForEach(0..<4, id: \.self) { j in
          Button("\(j*2+1)–\(j*2+2)") { w.rxSides = Sides(left: j * 2, right: j * 2 + 1) }
        }
      }
      Text("Unavailable channels play silence. Choose the same channel twice for dual mono.").font(
        .caption)
    } else {
      Text("Uses the first stereo pair or duplicates mono.").font(.caption)
    }
  }
}
private struct SendChannels: View {
  @Binding var w: Wire
  let mode: Mode
  let owner: Int
  let quality: Int
  func binding(_ index: Int) -> Binding<Int32> {
    Binding(
      get: {
        guard let lanes = w.txLanes, lanes.indices.contains(index) else { return -1 }
        return lanes[index]
      },
      set: { value in
        guard var lanes = w.txLanes, lanes.indices.contains(index) else { return }
        lanes[index] = value
        w.txLanes = lanes
      })
  }
  func lane(_ index: Int) -> some View {
    Picker("Ch \(index+1)", selection: binding(index)) {
      Text("Silence").tag(Int32(-1))
      ForEach(mode.bits, id: \.self) { bit in
        Text(mode.name(bit) + " L").tag(Int32(2 * bit))
        Text(mode.name(bit) + " R").tag(Int32(2 * bit + 1))
      }
    }
  }
  var body: some View {
    Picker("Format", selection: $w.encoding) {
      ForEach(Wire.formats.indices, id: \.self) { k in Text(Wire.formats[k]).tag(k) }
    }
    Picker("Channels", selection: Binding(get: { w.width }, set: { w.setWidth($0, owner: owner) }))
    {
      Text("Stereo · \(mode.name(owner))").tag(0)
      Text("Mono · \(mode.name(owner))").tag(1)
      ForEach(2...8, id: \.self) { Text("Custom · \($0) channels").tag($0) }
    }
    if (2...8).contains(w.width) {
      ForEach(0..<((w.width + 1) / 2), id: \.self) { j in
        HStack {
          lane(j * 2)
          if j * 2 + 1 < w.width { lane(j * 2 + 1) }
        }
      }
      Text(
        "Uses the selected buses after processing. Mute \(mode.name(owner)) to silence the entire stream. Each source bus is protected against same-peer returns."
      ).font(.caption)
    }
    Text("\(w.packetFrames(quality)) frames per packet").font(.caption).foregroundStyle(.secondary)
  }
}
