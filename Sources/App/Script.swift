import SwiftUI

// A bounded list of mixer assignments. No evaluation, file access or recursion.
struct MixError: LocalizedError {
  let line: Int
  let reason: String
  var errorDescription: String? { "Line \(line) • " + reason }
}
enum MixScript {
  static func run(_ text: String, _ original: SceneData, _ mode: Mode) throws -> SceneData {
    var mix = original
    guard text.utf8.count <= 4096 else { throw MixError(line: 1, reason: "Maximum 4096 bytes") }
    var count = 0
    for (offset, line) in text.components(separatedBy: "\n").enumerated() {
      func fail(_ message: String) -> MixError { MixError(line: offset + 1, reason: message) }
      let code = String(line.prefix { $0 != "#" }).trimmingCharacters(in: .whitespacesAndNewlines)
      if code.isEmpty { continue }
      count += 1
      guard count <= 64 else { throw fail("Maximum 64 commands") }
      let parts = code.lowercased().components(separatedBy: "=").map {
        $0.trimmingCharacters(in: .whitespaces)
      }
      guard parts.count == 2 else { throw fail("Expected target.property = value") }
      let op = parts[0].last
      let relative = op == "+" || op == "-"
      let target =
        relative ? String(parts[0].dropLast()).trimmingCharacters(in: .whitespaces) : parts[0]
      let path = target.components(separatedBy: ".")
      let value = parts[1]
      func number(_ range: ClosedRange<Double>, _ old: Double = 0) throws -> Double {
        guard let raw = Double(value), raw.isFinite else { throw fail("Expected a number") }
        let v = relative ? old + (op == "-" ? -raw : raw) : raw
        guard v.isFinite, range.contains(v) else {
          throw fail("Expected \(range.lowerBound) to \(range.upperBound)")
        }
        return v
      }
      func flag(_ old: Bool) throws -> Bool {
        switch value {
        case "1", "on": return true
        case "0", "off": return false
        case "toggle": return !old
        default: throw fail("Use on, off or toggle")
        }
      }
      guard (2...3).contains(path.count) else { throw fail("Expected a channel and property") }
      if relative
        && (![
          "gain", "pan", "width", "trim", "ceiling", "low", "mid", "high", "comp", "gate", "level",
          "depth", "threshold", "attack", "release", "wet", "eq1", "eq2", "eq3", "eq4", "eq5",
          "eq6", "hz", "q", "noise", "pitch", "echo", "room", "deess", "highpass", "time",
          "feedback", "decay", "delay",
        ].contains(path.last!))
      {
        throw fail("Relative changes need a numeric property")
      }
      if path == ["mixer", "clearsolos"] && value == "on" {
        for j in mode.inputs { mix.channels[j].solo = false }
        continue
      }
      if path[0] == "fx", path.count == 2 {
        switch path[1] {
        case "enabled": mix.tools.enabled = try flag(mix.tools.enabled)
        case "time": mix.tools.ms = try number(25...750, mix.tools.ms).rounded()
        case "feedback": mix.tools.feedback = try number(0...0.88, mix.tools.feedback)
        case "decay": mix.tools.decay = try number(0...0.93, mix.tools.decay)
        default: throw fail("Unknown shared effect setting")
        }
        continue
      }
      if path[0] == "surround", path.count == 2 {
        guard mix.field.pairs > 0, !mix.patch.insert, mode != .standard else {
          throw fail("No surround group")
        }
        switch path[1] {
        case "mute": mix.field.mute = try flag(mix.field.mute)
        case "gain": mix.field.db = try number(-60...0, mix.field.db)
        default: throw fail("Unknown surround property")
        }
        continue
      }
      let input = path[0].hasPrefix("strip[")
      let prefix = input ? "strip[" : "bus["
      let ids = input ? mode.inputs : mode.outputs
      guard path[0].hasPrefix(prefix), path[0].last == "]",
        let idx = Int(path[0].dropFirst(prefix.count).dropLast()), ids.indices.contains(idx)
      else { throw fail("Unknown strip or bus in " + mode.title) }
      let i = ids[idx]
      if mix.patch.insert && i == 1 { throw fail("Stereo 2 is reserved by the external insert") }
      if input && path.count == 2 && path[1] == "upmix" {
        guard value == "on", mix.upmix(i, mode) else {
          throw fail("Use on with an enabled, unprotected surround group")
        }
        continue
      }
      if input && path.count == 2 && path[1] == "speaker" {
        guard let speaker = ["fl", "fr", "c", "lfe", "sl", "sr", "rl", "rr"].firstIndex(of: value),
          mix.place(i, speaker, mode)
        else { throw fail("Select an available, unprotected surround speaker") }
        continue
      }
      var ch = mix.channels[i]
      if path.count == 3 && path[1] == "fx" {
        guard !input || mix.devices[i] != "VBAN" else { throw fail("Protected VBAN return") }
        switch path[2] {
        case "delay": ch.rack.sendFX.delay = try number(0...1, ch.rack.sendFX.delay)
        case "room": ch.rack.sendFX.room = try number(0...1, ch.rack.sendFX.room)
        case "pre" where input: ch.rack.sendFX.pre = try flag(ch.rack.sendFX.pre)
        default: throw fail("Use Delay or Room, or Pre on a strip")
        }
        mix.channels[i] = ch
        continue
      }
      if input && path.count == 3 && path[1] == "voice" {
        switch path[2] {
        case "threshold": ch.rack.voice.threshold = try number(-48 ... -3, ch.rack.voice.threshold)
        case "attack": ch.rack.voice.attack = try number(0.5...80, ch.rack.voice.attack)
        case "release": ch.rack.voice.release = try number(10...500, ch.rack.voice.release)
        case "noise": ch.rack.voice.noise = try number(0...10, ch.rack.voice.noise)
        case "pitch": ch.rack.voice.pitch = try number(-12...12, ch.rack.voice.pitch)
        case "echo": ch.rack.echo = try number(0...1, ch.rack.echo)
        case "room": ch.rack.room = try number(0...1, ch.rack.room)
        case "deess": ch.rack.ess = try number(0...1, ch.rack.ess)
        case "highpass": ch.rack.hp = try number(0...320, ch.rack.hp)
        case "time": ch.rack.time = try number(20...500, ch.rack.time)
        default: throw fail("Unknown voice control")
        }
        mix.channels[i] = ch
        continue
      }
      if path.count == 3, path[1].hasPrefix("eq") || path[1].hasPrefix("req") {
        let right = path[1].hasPrefix("req")
        let prefix = right ? "req" : "eq"
        guard let band = (0..<6).first(where: { prefix + String($0 + 1) == path[1] }) else {
          throw fail("Use EQ1 through EQ6 or REQ1 through REQ6")
        }
        var filter = right ? ch.rack.rightBands[band] : ch.rack.eq[band]
        switch path[2] {
        case "hz": filter.hz = try number(20...20000, filter.hz).rounded()
        case "q": filter.q = try number(0.2...12, filter.q)
        case "gain": filter.db = try number(-18...18, filter.db)
        case "shape":
          guard
            let shape = [
              "bell", "low-shelf", "high-shelf", "high-pass", "low-pass", "notch", "band-pass",
            ].firstIndex(of: value)
          else { throw fail("Unknown EQ shape") }
          filter.typeIndex = shape
        default: throw fail("Use Hz, Q, Gain or Shape")
        }
        if right { ch.rack.rightBands[band] = filter } else { ch.rack.eq[band] = filter }
        mix.channels[i] = ch
        continue
      }
      if input,
        let b = mode.bits.first(where: {
          mode.name($0).lowercased() == path[1] || bus[$0].lowercased() == path[1]
        })
      {
        let on = ch.mask & (1 << b) != 0
        let property = path.count == 2 ? "route" : path[2]
        if mix.blocked(i, b) && !(property == "route" && ["off", "0"].contains(value)) {
          throw fail("Protected VBAN return")
        }
        switch property {
        case "route": if try flag(on) { ch.mask |= 1 << b } else { ch.mask &= ~(1 << b) }
        case "level": ch.rack.sends[b] = try number(-60...12, ch.rack.sends[b])
        case "pre": ch.rack[send: b].pre = try flag(ch.rack[send: b].pre)
        case "flip": ch.rack[send: b].flip = try flag(ch.rack[send: b].flip)
        case "map":
          guard
            let k = [
              "stereo", "swap", "left", "right", "mono", "mono-l", "mono-r", "invert-r", "side",
              "mid-side", "center-sub",
            ]
            .firstIndex(of: value)
          else { throw fail("Unknown channel map") }
          ch.rack[send: b].map = k
        default: throw fail("Unknown send property")
        }
      } else {
        guard path.count == 2 else { throw fail("Unknown send") }
        switch path[1] {
        case "eqbypass": ch.rack.bypass = try flag(ch.rack.bypass)
        case "eqlink":
          if try flag(ch.rack.rightEQ == nil) {
            ch.rack.rightEQ = nil
          } else if ch.rack.rightEQ == nil {
            ch.rack.rightEQ = ch.rack.eq
          }
        case "truepeak" where !input: ch.rack.safe = try flag(ch.rack.safe)
        case "bypass": mix[au: i].dry = try flag(mix[au: i].dry)
        case "wet": mix[au: i].wet = try number(0...1, mix[au: i].wet)
        case "ceiling": ch.rack.ceiling = try number(-24...0, ch.rack.ceiling)
        case "width": ch.rack.width = try number(0...200, ch.rack.width)
        case "trim": ch.rack.trim = try number(-24...12, ch.rack.trim)
        case "low": ch.low = try number(-12...12, ch.low)
        case "mid": ch.mid = try number(-12...12, ch.mid)
        case "high": ch.high = try number(-12...12, ch.high)
        case "eq1", "eq2", "eq3", "eq4", "eq5", "eq6":
          let band = Int(path[1].suffix(1))! - 1
          ch.rack.eq[band].db = try number(-18...18, ch.rack.eq[band].db)
        case "mute": ch.mute = try flag(ch.mute)
        case "mono": ch.mono = try flag(ch.mono)
        case "solo" where input:
          if value == "exclusive" {
            for j in mode.inputs { mix.channels[j].solo = false }
            ch.solo = true
          } else {
            ch.solo = try flag(ch.solo)
          }
        case "gain": ch.db = try number(-60...12, ch.db)
        case "pan": ch.pan = try number(-1...1, ch.pan)
        case "comp": ch.comp = try number(0...10, ch.comp)
        case "gate": ch.gate = try number(0...10, ch.gate)
        case "multiband" where !input: ch.rack.bands.on = try flag(ch.rack.bands.on)
        case "duck":
          if value == "off" {
            ch.rack.duck.key = -1
          } else {
            guard let key = Int(value), mode.inputs.indices.contains(key), mode.inputs[key] != i,
              !(mix.patch.insert && mode.inputs[key] == 1)
            else { throw fail("Use a different active strip number or off") }
            ch.rack.duck.key = mode.inputs[key]
          }
        case "depth": ch.rack.duck.depth = try number(0...48, ch.rack.duck.depth).rounded()
        case "threshold":
          ch.rack.duck.threshold = try number(-80...0, ch.rack.duck.threshold).rounded()
        case "attack": ch.rack.duck.attack = try number(1...500, ch.rack.duck.attack).rounded()
        case "release": ch.rack.duck.release = try number(10...3000, ch.rack.duck.release).rounded()
        default: throw fail("Unknown channel property")
        }
      }
      mix.channels[i] = ch
    }
    guard count > 0 else { throw MixError(line: 1, reason: "Add a mixer command") }
    return mix
  }
}
struct ScriptEditor: View {
  @Binding var step: MacroStep
  @ObservedObject var d: Desk
  @State private var draft = ""
  @Environment(\.dismiss) var dismiss
  var issue: String? {
    do {
      _ = try MixScript.run(draft, d.config, d.mode)
      return nil
    } catch { return error.localizedDescription }
  }
  var body: some View {
    VStack(alignment: .leading, spacing: 12) {
      Text("Mixer script").font(.title2.bold())
      Text("One assignment per line • zero-based channel numbers • # begins a comment")
      Text(
        d.mode.inputs.enumerated().map { "\($0.offset) " + labels[$0.element] }.joined(
          separator: "   /   ")
      ).font(.caption)
      Text(
        "Buses   "
          + d.mode.bits.enumerated().map { "\($0.offset) " + d.mode.name($0.element) }.joined(
            separator: "   /   ")
      ).font(.caption)
      TextEditor(text: $draft).font(.system(.body, design: .monospaced)).frame(height: 172)
      Text("Strip[0].Mute = toggle     •     Bus[0].Gain = -6     •     Strip[0].A1.Pre = on").font(
        .system(.caption, design: .monospaced))
      Text(
        "Use += or -= for numeric changes. Try Bus[0].EQ1.Hz = 120 or Strip[0].REQ2.Shape = notch. REQ edits split the right channel. Sends accept level, pre, flip and map. Try FX.Enabled = on and Bus[0].FX.Room = 0.2. See README for ranges."
      )
      Text(issue ?? "Valid • Save stores the script without running it.").foregroundStyle(
        issue == nil ? Color.green : Color.orange)
      HStack {
        Button("Insert voice example") {
          draft =
            "Strip[0].Voice.HighPass = 80\nStrip[0].Voice.DeEss = 0.25\nStrip[0].Comp = 3\nStrip[0].Voice.Threshold = -18"
        }.disabled(!draft.isEmpty)
        Button("Insert ducking example") {
          draft =
            "Strip[\(d.mode.inputs.firstIndex(of:3) ?? 0)].Duck = 0\nStrip[\(d.mode.inputs.firstIndex(of:3) ?? 0)].Depth = 12"
        }.disabled(!draft.isEmpty)
        Spacer()
        Button("Cancel") { dismiss() }
        Button("Save") {
          step.script = draft
          dismiss()
        }.disabled(issue != nil)
      }
    }.padding(20).frame(width: 630).onAppear { draft = step.script ?? "" }
  }
}
