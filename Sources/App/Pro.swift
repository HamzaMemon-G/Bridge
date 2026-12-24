import AudioToolbox
import SwiftUI

struct EffectID: Codable, Equatable, Identifiable {
  let maker: UInt32
  let subtype: UInt32
  let name: String
  var v3: Bool?
  var id: String { "\(maker).\(subtype).\(v3==true ? 3:2)" }
  static func scan() -> [EffectID] {
    var query = AudioComponentDescription(
      componentType: kAudioUnitType_Effect, componentSubType: 0, componentManufacturer: 0,
      componentFlags: 0, componentFlagsMask: 0)
    var prev: AudioComponent?
    var list = [String: EffectID]()
    while let comp = AudioComponentFindNext(prev, &query) {
      prev = comp
      var d = AudioComponentDescription()
      var title: Unmanaged<CFString>?
      guard AudioComponentGetDescription(comp, &d) == 0,
        AudioComponentCopyName(comp, &title) == 0, let title = title
      else { continue }
      let item = EffectID(
        maker: d.componentManufacturer, subtype: d.componentSubType,
        name: title.takeRetainedValue() as String, v3: d.componentFlags & 4 != 0)
      list[item.id] = item
    }
    return list.values.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
  }
}

struct Field: Codable, Equatable {
  var pairs = 0, db = 0.0, mute = false
  func apply() { surround(UInt32(clamping: pairs), mute ? 0 : Float(pow(10, db / 20))) }
}
struct InsertAU: Codable, Equatable {
  var kind = 0, wet = 1.0
  var parameters: [UInt32: Float]?
  var preset: Data?
  mutating func capture(_ i: Int) -> Bool {
    var ids = [UInt32](repeating: 0, count: 1024)
    var values = [Float](repeating: 0, count: 1024)
    let count = Int(unit_snapshot(UInt(i), &ids, &values, 1024))
    guard count > 0 else { return false }
    var saved = [UInt32: Float]()
    for j in 0..<count { saved[ids[j]] = values[j] }
    preset = nil
    parameters = saved
    return true
  }
  var effect: EffectID?
  var bypass: Bool?
  var dry: Bool {
    get { bypass ?? false }
    set { bypass = newValue }
  }
  var title: String {
    effect?.name ?? (Self.names.indices.contains(kind) ? Self.names[kind] : "Unknown")
  }
  static let names = ["Off", "Low pass", "High pass", "Delay", "Dynamics"]
}
extension SceneData {
  var field: Field {
    get { spatial ?? Field() }
    set { spatial = newValue }
  }
  subscript(au i: Int) -> InsertAU {
    get { units?[i] ?? InsertAU() }
    set {
      var a = units ?? [:]
      a[i] = newValue
      units = a
    }
  }
  func updatePro(_ mode: Mode) {
    field.apply()
    for i in mode.active {
      let a = self[au: i]
      unit_mix(UInt(i), a.dry ? 0 : Float(a.wet))
    }
  }
  func prepareUnits(_ mode: Mode, _ host: PlugIns? = nil) -> String? {
    var mask: UInt32 = 0
    for i in mode.active {
      let a = self[au: i]
      if (a.kind == 0 && a.effect == nil) || (patch.insert && (i == 1 || i == 6)) { continue }
      var code: Int32
      if a.effect?.v3 == true {
        guard let ext = host?.extensions[i] else { return "Missing AUv3 • " + a.title }
        code = unit_attach(UInt(i), UnsafeMutableRawPointer(ext.audioUnit), Double(rate))
      } else if let e = a.effect {
        code = unit_external(UInt(i), e.maker, e.subtype, Double(rate))
      } else {
        code = unit_open(UInt(i), Int32(clamping: a.kind), Double(rate))
      }
      if code == 0, a.preset != nil, !a.restoreFull(i) {
        return "Cannot restore preset on " + labels[i] + " • clear saved settings in Buses"
      }
      if code == 0, let settings = a.parameters {
        for id in settings.keys.sorted() {
          guard unit_recall(UInt(i), id, settings[id]!) == 0 else {
            return "Cannot recall " + labels[i] + " • clear saved controls in Buses"
          }
        }
      }
      if code == 0 { code = unit_warm(UInt(i), UInt32(min(512, max(1, buffer)))) }
      if code != 0 {
        return a.title + " failed on " + labels[i] + " (" + String(code) + "). Select Off in Buses."
      }
      mask |= 1 << i
    }
    if compensate != false {
      for (index, stage) in [mode.inputs, mode.outputs].enumerated() {
        let group = stage.filter { !(patch.insert && ($0 == 1 || $0 == 6)) }
        let delay = group.map { unit_latency(UInt($0)) }.max() ?? 0
        guard delay <= 2 else { return "Plug-in latency exceeds two seconds" }
        let frames = UInt32((delay * Double(rate)).rounded())
        let groupMask = group.reduce(UInt32(0)) { $0 | (1 << $1) }
        if alignmentMode > 0 && groupMask & mask != 0 {
          guard unit_follow(UInt32(index), groupMask, UInt32(rate), UInt32(alignmentMode)) == 0
          else { return "Could not prepare live Audio Unit alignment" }
          mask |= groupMask
        } else if frames > 0 {
          for i in group {
            guard unit_align(UInt(i), frames) == 0 else { return "Latency compensation failed" }
            mask |= 1 << i
          }
        }
      }
    }
    set_host(unit_render, mask)
    return nil
  }
  mutating func upmix(_ i: Int, _ mode: Mode) -> Bool {
    let n = field.pairs
    guard !patch.insert, mode.inputs.contains(i), mode != .standard,
      n == 3 || (n == 4 && mode == .potato)
    else { return false }
    let bits = mode.bits.prefix(n)
    guard !bits.contains(where: { blocked(i, $0) }) else { return false }
    var c = channels[i]
    for (slot, bit) in bits.enumerated() {
      c.mask |= 1 << bit
      c.rack[send: bit] = SendMode(map: [0, 10, 8, 1][slot])
      c.rack.sends[bit] = [-3, -6, -6, -9][slot]
    }
    channels[i] = c
    return true
  }
  // Replace only the selected input's sends inside the group.
  mutating func place(_ i: Int, _ speaker: Int, _ mode: Mode) -> Bool {
    guard !patch.insert, mode.inputs.contains(i), field.pairs == 3 || field.pairs == 4,
      mode.bits.count >= field.pairs, speaker >= 0, speaker < field.pairs * 2
    else { return false }
    let bit = mode.bits[speaker / 2]
    guard !blocked(i, bit) else { return false }
    var c = channels[i]
    for k in mode.bits.prefix(field.pairs) { c.mask &= ~(1 << k) }
    c.mask |= 1 << bit
    c.rack[send: bit] = SendMode(map: 5 + speaker % 2)
    channels[i] = c
    return true
  }
}
struct ProPanel: View {
  @ObservedObject var d: Desk
  @Environment(\.dismiss) var dismiss
  @State var installed = [EffectID]()
  @State var strips = false
  @State var scanned = false
  @State var tab = 0
  @State var source = 3
  @State var speaker = 0
  @State var info = ""
  @State var savedInfo = ""
  let names = [
    "Front L", "Front R", "Center", "LFE", "Surround L", "Surround R", "Rear L", "Rear R",
  ]
  var body: some View {
    VStack(alignment: .leading, spacing: 16) {
      HStack {
        Text("Bus processing").font(.title2.bold())
        Spacer()
        Button("Done") { dismiss() }.keyboardShortcut(.defaultAction)
      }
      Picker("", selection: $tab) {
        Text("Surround").tag(0)
        Text("Audio Units").tag(1)
        Text("True peak").tag(2)
        Text("Composite").tag(3)
      }.pickerStyle(.segmented)
      if tab == 3 {
        LivePatch(d: d)
      } else if tab == 0 {
        if d.mode == .standard || d.config.patch.insert || d.config.matrixOut.width > 0 {
          Text("Use Banana or Potato with the external insert and Composite off.")
        } else {
          Picker("Hardware group", selection: $d.config.field.pairs) {
            Text("Off").tag(0)
            Text("5.1").tag(3)
            if d.mode == .potato { Text("7.1").tag(4) }
          }.disabled(d.locked)
          Text(
            "Patch consecutive stereo pairs on one interface. A1 carries fronts, A2 center and filtered LFE, A3 surrounds and A4 rears. Group changes also affect recording and VBAN sends."
          )
          let n = d.config.field.pairs
          if n == 3 || n == 4 {
            ForEach(0..<n, id: \.self) { j in
              let i = d.mode.speakers[j]
              let sides = d.config.patch.sides(i, 256)
              Text(
                "A\(j+1)    " + names[2 * j] + " / " + names[2 * j + 1] + "    •    "
                  + d.config.devices[i] + "    \(sides.left+1) / \(sides.right+1)")
            }
            HStack {
              Toggle("Mute group", isOn: $d.config.field.mute)
              Slider(value: $d.config.field.db, in: -60...0)
              Text(String(format: "%.1f dB", d.config.field.db))
            }
            Divider()
            Text(
              "Replace this strip’s group sends with one mono speaker send. Other buses stay unchanged."
            )
            HStack {
              Picker("Strip", selection: $source) {
                ForEach(d.mode.inputs, id: \.self) { i in Text(d.config.channels[i].title(i)).tag(i)
                }
              }
              Picker("Speaker", selection: $speaker) {
                ForEach(0..<(2 * n), id: \.self) { i in Text(names[i]).tag(i) }
              }
              Button("Route") {
                info =
                  d.config.place(source, speaker, d.mode)
                  ? "Route applied" : "Protected or unavailable route"
              }
            }
            HStack {
              Button("Upmix stereo") {
                info =
                  d.config.upmix(source, d.mode)
                  ? "Group sends replaced" : "Protected or unavailable route"
              }
              Text(
                "Replaces group sends with fronts, center, sub, side difference and optional swapped rears."
              ).font(.caption)
            }
            Text(info)
          }
        }
      } else {
        Text(
          tab == 1
            ? "Choose trusted stereo AUv2 or AUv3 effects while stopped. AUv2 runs inside Bridge. Dry keeps the effect running. Off unloads it."
            : "4× intersample detection adds 12 frames on enabled buses. Match settings across surround pairs."
        )
        if tab == 1 {
          if !savedInfo.isEmpty { Text(savedInfo).font(.caption) }
          Picker("Align insert delays", selection: $d.config.alignmentMode) {
            Text("Off").tag(-1)
            Text("At startup").tag(0)
            Text("Live · 8,192 frames").tag(8192)
            Text("Live · 2 seconds").tag(192000)
          }.disabled(d.locked)
          if d.config.alignmentMode > 0 {
            if !d.alignmentWarning.isEmpty {
              Text(d.alignmentWarning).font(.caption).foregroundStyle(.orange)
            } else if d.running {
              Text(
                "Current delay   Strips \(unit_group_frames(0)) frames   ·   Buses \(unit_group_frames(1)) frames"
              )
              .font(.caption).monospacedDigit()
            } else {
              Text(
                "Checks once a second. Live keeps history in memory. Only the delay reported by effects is applied."
              )
              .font(.caption).foregroundStyle(.secondary)
            }
          }
          HStack {
            Picker("", selection: $strips) {
              Text("Buses").tag(false)
              Text("Strips").tag(true)
            }.pickerStyle(.segmented)
            Button(scanned ? "Rescan (\(installed.count))" : "Find installed effects") {
              installed = EffectID.scan()
              scanned = true
            }.disabled(d.locked)
          }
        }
        ForEach(tab == 1 && strips ? d.mode.inputs : d.mode.outputs, id: \.self) { i in row(i) }
      }
    }.padding(22).frame(width: 670).onChange(of: d.config.field.pairs) {
      speaker = 0
      info = ""
    }
  }
  @ViewBuilder func row(_ i: Int) -> some View {
    let r = $d.config.channels[i].rack
    let a = $d.config[au: i]
    HStack {
      Text(isInput(i) ? labels[i] : d.mode.name(masters.firstIndex(of: i)!)).bold().lineLimit(1)
        .frame(width: 95, alignment: .leading)
      if tab == 1 {
        if d.config.patch.insert && (i == 1 || i == 6) {
          Text("Reserved for external insert")
        } else {
          Menu {
            ForEach(InsertAU.names.indices, id: \.self) { j in
              Button(InsertAU.names[j]) {
                a.wrappedValue = InsertAU(kind: j, wet: a.wrappedValue.wet)
              }
            }
            if scanned {
              Divider()
              ForEach(installed) { item in
                Button((item.v3 == true ? "AUv3 • " : "AUv2 • ") + item.name) {
                  a.wrappedValue = InsertAU(wet: a.wrappedValue.wet, effect: item)
                }
              }
            }
          } label: {
            Text(a.wrappedValue.title).lineLimit(1)
          }.frame(width: 170).disabled(d.locked)
          Button("Edit") { d.plugins.edit(i, labels[i] + " • " + a.wrappedValue.title) }.disabled(
            !d.running || unit_handle(UInt(i)) == nil)
          Menu {
            Button("Save full AU preset") {
              var updated = a.wrappedValue
              if updated.captureFull(i) {
                a.wrappedValue = updated
                savedInfo = labels[i] + " • full preset saved for next start"
              } else {
                savedInfo = "Preset unavailable or larger than 256 KiB. Try Save controls."
              }
            }.disabled(!d.running || unit_handle(UInt(i)) == nil)
            Button("Import trusted .aupreset…") {
              let panel = NSOpenPanel()
              panel.allowsMultipleSelection = false
              guard panel.runModal() == .OK, let url = panel.url else { return }
              var updated = a.wrappedValue
              if updated.readPreset(url) {
                a.wrappedValue = updated
                savedInfo = "Preset loaded for next start"
              } else {
                savedInfo =
                  "Choose a compatible preset for this effect (256 KiB maximum binary size)."
              }
            }.disabled(d.locked || (a.wrappedValue.effect == nil && a.wrappedValue.kind == 0))
            Button("Export saved .aupreset…") {
              let panel = NSSavePanel()
              panel.nameFieldStringValue = "Bridge-" + labels[i] + ".aupreset"
              guard panel.runModal() == .OK, let url = panel.url else { return }
              do {
                try a.wrappedValue.writePreset(url)
                savedInfo = "Saved preset exported"
              } catch { savedInfo = error.localizedDescription }
            }.disabled(a.wrappedValue.preset == nil)
            Divider()
            Button("Save controls for next start") {
              var updated = a.wrappedValue
              if updated.capture(i) {
                a.wrappedValue = updated
                savedInfo =
                  labels[i] + " • saved " + String(updated.parameters?.count ?? 0) + " controls"
              } else {
                savedInfo = "No supported controls found • maximum 1024 parameters"
              }
            }.disabled(!d.running || unit_handle(UInt(i)) == nil)
            Button("Clear saved settings") {
              a.wrappedValue.preset = nil
              a.wrappedValue.parameters = nil
              savedInfo = labels[i] + " • cleared for next start"
            }.disabled(a.wrappedValue.parameters == nil && a.wrappedValue.preset == nil)
          } label: {
            Image(
              systemName: a.wrappedValue.parameters == nil && a.wrappedValue.preset == nil
                ? "bookmark" : "bookmark.fill")
          }.frame(width: 44).help("Saved plug-in controls")
          Toggle("Dry", isOn: a.dry)
          Slider(value: a.wet, in: 0...1).disabled(a.wrappedValue.dry)
          Text(unit_error(UInt(i)) == 0 ? "\(Int(a.wrappedValue.wet*100))% wet" : "Error • dry")
            .frame(width: 82)
            .help(String(format: "Reported latency %.2f ms", 1000 * unit_latency(UInt(i))))
        }
      } else {
        Toggle("Limit", isOn: r.safe)
        Slider(value: r.ceiling, in: -24...0)
        Text(String(format: "%.1f dB", r.wrappedValue.ceiling)).frame(width: 84)
      }
    }
  }
}

struct LiveOutput: Codable, Equatable {
  var width = 0
  var lanes = (0..<8).map { Int32($0) }
  func valid(_ mode: Mode) -> Bool {
    width == 0
      || (mode != .standard && [2, 4, 6, 8].contains(width) && width <= mode.speakers.count * 2
        && lanes.count == 8
        && lanes.prefix(width).allSatisfy { $0 >= -1 && $0 < Int32(mode.outputs.count * 2) })
  }
  func apply(_ mode: Mode) {
    if width == 0 || !valid(mode) {
      _ = live_map(0, nil)
    } else {
      _ = live_map(UInt32(width), lanes)
    }
  }
}
struct LivePatch: View {
  @ObservedObject var d: Desk
  var body: some View {
    let map = $d.config.matrixOut
    let n = map.wrappedValue.width
    if d.mode == .standard || d.config.field.pairs > 0 || d.config.patch.insert {
      Text("Choose Banana or Potato and turn off Surround and the external insert first.")
    } else {
      Picker("Hardware channels", selection: map.width) {
        Text("Off").tag(0)
        ForEach([2, 4, 6, 8].filter { $0 <= d.mode.speakers.count * 2 }, id: \.self) { j in
          Text(String(j)).tag(j)
        }
      }.pickerStyle(.segmented).disabled(d.locked)
      Text(
        "Select A1 onward on one interface and patch distinct stereo pairs. Choose a final bus channel for each hardware output. Source processing and both source and destination mute apply. VBAN and recordings keep their original routes."
      )
      if n > 0 && map.wrappedValue.valid(d.mode) {
        ForEach(0..<n, id: \.self) { j in
          HStack {
            Text("A\(j/2+1)  " + (j % 2 == 0 ? "L" : "R")).monospaced().frame(width: 70)
            Picker("Source", selection: map.lanes[j]) {
              Text("Silence").tag(Int32(-1))
              ForEach(0..<(d.mode.outputs.count * 2), id: \.self) { k in
                Text(busName(d.mode.outputs[k / 2]) + (k % 2 == 0 ? "   L" : "   R")).tag(Int32(k))
              }
            }
          }
        }
        Button("Restore direct pairs") { d.config.matrixOut.lanes = LiveOutput().lanes }
      }
    }
  }
}

// Use the AU class-info property on the control thread. The audio callback
// never serializes a preset or accesses a file.
extension InsertAU {
  static let limit = 256 * 1024
  func accepts(_ p: [String: Any]) -> Bool {
    let apple: [UInt32] = [
      0, kAudioUnitSubType_LowPassFilter, kAudioUnitSubType_HighPassFilter, kAudioUnitSubType_Delay,
      kAudioUnitSubType_DynamicsProcessor,
    ]
    guard effect != nil || (1...4).contains(kind) else { return false }
    let maker = effect?.maker ?? kAudioUnitManufacturer_Apple
    let subtype = effect?.subtype ?? apple[kind]
    return (p["type"] as? NSNumber)?.uint32Value == kAudioUnitType_Effect
      && (p["manufacturer"] as? NSNumber)?.uint32Value == maker
      && (p["subtype"] as? NSNumber)?.uint32Value == subtype
  }
  mutating func storePreset(_ value: Any) -> Bool {
    guard let dict = value as? [String: Any], accepts(dict),
      let data = try? PropertyListSerialization.data(
        fromPropertyList: dict, format: .binary, options: 0),
      data.count <= Self.limit
    else { return false }
    preset = data
    parameters = nil
    return true
  }
  mutating func captureFull(_ i: Int) -> Bool {
    guard let raw = unit_handle(UInt(i)) else { return false }
    var value: Unmanaged<CFPropertyList>?
    var size = UInt32(MemoryLayout.size(ofValue: value))
    let result = AudioUnitGetProperty(
      AudioUnit(OpaquePointer(raw)), kAudioUnitProperty_ClassInfo, kAudioUnitScope_Global, 0,
      &value, &size)
    guard result == noErr, let state = value?.takeRetainedValue() else { return false }
    return storePreset(state)
  }
  func restoreFull(_ i: Int) -> Bool {
    guard let raw = unit_handle(UInt(i)), let data = preset, data.count <= Self.limit,
      let dict = try? PropertyListSerialization.propertyList(from: data, options: [], format: nil)
        as? [String: Any], accepts(dict)
    else { return false }
    let state = dict as NSDictionary
    var ref = Unmanaged.passUnretained(state)
    return withExtendedLifetime(state) {
      AudioUnitSetProperty(
        AudioUnit(OpaquePointer(raw)), kAudioUnitProperty_ClassInfo, kAudioUnitScope_Global, 0,
        &ref, UInt32(MemoryLayout.size(ofValue: ref))) == noErr
    }
  }
  mutating func readPreset(_ url: URL) -> Bool {
    guard let f = try? FileHandle(forReadingFrom: url) else { return false }
    defer { try? f.close() }
    guard let data = try? f.read(upToCount: Self.limit * 2 + 1), data.count <= Self.limit * 2,
      let state = try? PropertyListSerialization.propertyList(from: data, options: [], format: nil)
    else { return false }
    return storePreset(state)
  }
  func writePreset(_ url: URL) throws {
    guard let data = preset else { throw CocoaError(.fileNoSuchFile) }
    let p = try PropertyListSerialization.propertyList(from: data, options: [], format: nil)
    let xml = try PropertyListSerialization.data(fromPropertyList: p, format: .xml, options: 0)
    try xml.write(to: url, options: .atomic)
  }
}
