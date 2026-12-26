import AVFoundation
import Foundation

@main struct Smoke {
  static func main() throws {
    layout(1)
    var pro = Mode.pro.initial()
    let isolated = try MixScript.run("Strip[0].Solo = on\nStrip[2].Solo = exclusive", pro, .pro)
    precondition(isolated.channels.filter { $0.solo }.count == 1 && isolated.channels[2].solo)
    let cleared = try MixScript.run("Mixer.ClearSolos = on", isolated, .pro)
    precondition(!cleared.channels.contains { $0.solo })
    var timing = pro
    var fast = timing
    precondition(!fast.wantsNetworkDeadline)
    fast.selectLowLatency()
    precondition(fast.wantsNetworkDeadline && fast.startupFrames == 0 && fast.adaptive == false)
    fast.buffer = 512
    precondition(!fast.wantsNetworkDeadline)
    fast.buffer = 256
    fast.softenNetworkGaps = false
    let saveFast = try JSONDecoder().decode(SceneData.self, from: JSONEncoder().encode(fast))
    precondition(saveFast == fast && saveFast.wantsNetworkDeadline)
    timing.buffer = 256
    precondition(timing.startupFrames == 256)
    timing.measuredRate = 48000
    timing.measured256 = 5
    precondition(timing.startupFrames == 256)
    timing.coverMeasuredGaps = true
    precondition(timing.startupFrames == 1280)
    timing.measured256 = 19
    precondition(timing.startupFrames == 2048)
    timing.measuredRate = 44100
    precondition(timing.startupFrames == 256)
    timing.coverMeasuredGaps = false
    timing.learnReserve(256)
    precondition(timing.startupFrames == 512)
    timing.learnReserve(512)
    precondition(timing.startupFrames == 768)
    var livePatch = LiveOutput()
    livePatch.width = 8
    livePatch.lanes = [15, 14, 1, 0, 0, 0, -1, -1]
    precondition(livePatch.valid(.pro) && !livePatch.valid(.plus))
    livePatch.lanes[0] = 16
    precondition(!livePatch.valid(.pro))
    timing.patch.insert = true
    precondition(timing.startupFrames == 0)
    timing.patch.insert = false
    timing.reserveBlocks = 1
    precondition(timing.recoveryFrames == 256)
    timing.reserveBlocks = 0
    precondition(timing.recoveryFrames == 0)
    timing.learnReserve(256)
    precondition(timing.startupFrames == 0)
    timing.reserveBlocks = nil
    timing.buffer = 512
    precondition(timing.startupFrames == 0)
    pro.field.pairs = 4
    pro.channels[3].mask = 8
    let spatial = try MixScript.run("Strip[5].Upmix = on", pro, .pro)
    let routed = spatial.channels[3]
    precondition(
      routed.mask == 47 && routed.rack[send: 1].byte == 34 && routed.rack[send: 2].byte == 32
        && routed.rack.sends[5] == -9)
    var lockedMix = pro
    lockedMix[link: 6].on = true
    lockedMix[link: 6].ip = lockedMix.peer
    let savedMix = lockedMix
    precondition(!lockedMix.upmix(0, .pro) && lockedMix == savedMix)
    print("PASS • stereo upmix, preserved B route and protected return")
    precondition(pro.place(3, 7, .pro))
    precondition(pro.channels[3].mask == 40 && pro.channels[3].rack[send: 5].map == 6)
    let edited = try MixScript.run(
      """
      Bus[0].TruePeak = on
      Bus[0].Ceiling -= 2
      Bus[0].EQ1 += 3
      Bus[0].Wet = 0.5
      Surround.Gain -= 6
      Strip[0].Pan += 0.5
      """, pro, .pro)
    for mode in [Mode.core, .plus, .pro] {
      var original = mode.initial()
      original.devices[0] = "VBAN"
      let wet = try MixScript.run(
        """
        FX.Enabled = on
        FX.Time = 300
        FX.Feedback = 0.4
        FX.Decay = 0.7
        Strip[1].FX.Pre = on
        Strip[1].FX.Room = 0.3
        Bus[0].FX.Delay += 0.2
        """, original, mode)
      let send = wet.channels[mode.inputs[1]].rack.sendFX
      precondition(
        wet.tools.enabled && wet.tools.ms == 300 && wet.tools.feedback == 0.4
          && wet.tools.decay == 0.7)
      precondition(send.pre && send.room == 0.3 && wet.channels[5].rack.sendFX.delay == 0.2)
      for line in [
        "Strip[0].FX.Room = 0.4", "Bus[0].FX.Pre = on", "FX.Feedback = 0.89", "FX.Decay += 1",
        "FX.Enabled += 1",
      ] {
        precondition((try? MixScript.run(line, original, mode)) == nil)
      }
      let voiceMix = try MixScript.run(
        """
        Strip[0].Voice.Pitch -= 2
        Strip[0].Voice.HighPass = 90
        Strip[0].Voice.DeEss = 0.25
        Strip[0].Voice.Attack = 0.5
        Strip[0].Voice.Release = 120
        Strip[0].Voice.Threshold = -18
        Strip[0].Voice.Noise = 3
        Strip[0].Voice.Room = 0.2
        Strip[0].Voice.Time = 250
        Strip[0].Voice.Echo = 0.3
        """, pro, mode)
      let v = voiceMix.channels[0].rack
      precondition(
        v.voice.pitch == -2 && v.hp == 90 && v.ess == 0.25 && v.voice.attack == 0.5
          && v.voice.release == 120 && v.voice.threshold == -18 && v.voice.noise == 3
          && v.room == 0.2 && v.time == 250 && v.echo == 0.3)
      for line in [
        "Bus[0].Voice.Noise = 1", "Strip[0].Voice.Pitch = 13", "Strip[0].Voice.Echo = nan",
      ] {
        precondition((try? MixScript.run(line, pro, mode)) == nil)
      }
      let split = try MixScript.run(
        """
        Bus[0].EQ1.Hz = 120
        Bus[0].REQ1.Shape = notch
        Bus[0].REQ1.Q += 2
        Bus[0].EQ1.Hz += 40
        Strip[0].EQBypass = toggle
        """, pro, mode)
      let r = split.channels[mode.outputs[0]].rack
      precondition(
        r.eq[0].hz == 160 && r.rightBands[0].hz == 120 && r.rightBands[0].q == 3
          && r.rightBands[0].typeIndex == 5)
      let linked = try MixScript.run("Bus[0].EQLink = on", split, mode)
      precondition(
        linked.channels[mode.outputs[0]].rack.rightEQ == nil && linked.channels[0].rack.bypass)
      for command in [
        "EQ7.Q = 1", "REQ1.Hz = 0", "EQ1.Q = nan", "EQ1.Shape = bad", "EQ1.Gain += 30",
      ] {
        precondition((try? MixScript.run("Bus[0]." + command, pro, mode)) == nil)
      }
    }
    print(
      "PASS • shared FX, VBAN protection, voice automation, EQ frequency, Q, shape, independent right bank, relink and bounds"
    )
    let rack = edited.channels[5].rack
    precondition(
      rack.safe && rack.ceiling == -2 && rack.eq[0].db == 3 && edited.field.db == -6
        && edited[au: 5].wet == 0.5)
    precondition((try? MixScript.run("Bus[0].Mute += 1", pro, .pro)) == nil)
    precondition((try? MixScript.run("Bus[0].Ceiling += 1", pro, .pro)) == nil)
    precondition(Remote.response(MacroStep(action: 4), edited, .pro) == 96)
    precondition(Remote.response(MacroStep(target: 3, action: 12), pro, .pro) == 127)
    let patchEdit = try MixScript.run(
      "Strip[0].Wet = 0.3\nStrip[0].Bypass = on\nStrip[0].Speaker = sr", pro, .pro)
    precondition(
      patchEdit[au: 0].dry && patchEdit[au: 0].wet == 0.3
        && patchEdit.channels[0].rack[send: 2].map == 6)
    let catalog = EffectID.scan()
    print("AUv3 effects found", catalog.filter { $0.v3 == true }.count)
    guard
      let item = catalog.first(where: {
        $0.v3 != true && $0.maker == kAudioUnitManufacturer_Apple
          && $0.subtype == kAudioUnitSubType_LowPassFilter
      })
    else { fatalError("AUv2 discovery failed") }
    var loadedAU = pro
    loadedAU[au: 3] = InsertAU(effect: item)
    loadedAU = try JSONDecoder().decode(SceneData.self, from: JSONEncoder().encode(loadedAU))
    loadedAU.updatePro(.pro)
    precondition(loadedAU[au: 3].effect == item && loadedAU.prepareUnits(.pro) == nil)
    precondition(unit_recall(3, kLowPassParam_CutoffFrequency, 900) == 0)
    precondition(loadedAU[au: 3].capture(3))
    let controls = loadedAU[au: 3].parameters!
    var full = loadedAU[au: 3]
    precondition(full.captureFull(3) && full.parameters == nil)
    let file = FileManager.default.temporaryDirectory.appendingPathComponent(
      UUID().uuidString + ".aupreset")
    defer { try? FileManager.default.removeItem(at: file) }
    try full.writePreset(file)
    var imported = InsertAU(kind: 1)
    var wrong = InsertAU(kind: 2)
    precondition(imported.readPreset(file) && !wrong.readPreset(file))
    precondition(unit_recall(3, kLowPassParam_CutoffFrequency, 700) == 0)
    set_host(nil, 0)
    unit_close()
    let savedAU = try JSONDecoder().decode(SceneData.self, from: JSONEncoder().encode(loadedAU))
    precondition(savedAU.prepareUnits(.pro) == nil)
    var recalled = savedAU[au: 3]
    precondition(recalled.capture(3) && recalled.parameters == controls)
    set_host(nil, 0)
    unit_close()
    var presetMix = pro
    presetMix[au: 3] = imported
    let roundTrip = try JSONDecoder().decode(SceneData.self, from: JSONEncoder().encode(presetMix))
    precondition(roundTrip.prepareUnits(.pro) == nil)
    var check = roundTrip[au: 3]
    precondition(check.capture(3) && check.parameters == controls)
    set_host(nil, 0)
    unit_close()
    print("PASS • full preset export, import, matching and render setup")
    print("PASS • AU discovery, strip insert warmup and recall, scripted bypass and speaker")
    for kind in 1...4 {
      pro[au: 5] = InsertAU(kind: kind, wet: 1)
      pro.updatePro(.pro)
      if let e = pro.prepareUnits(.pro) { fatalError(e) }
      var signal = [Float](repeating: 0, count: 1024)
      signal[0] = 1
      unit_render(5, &signal, 512)
      precondition(unit_error(5) == 0 && signal.allSatisfy { $0.isFinite })
      if kind == 1 { precondition(signal[0] != 1 && signal[2] != 0) }
      unit_mix(5, 0)
      let dry = signal
      unit_render(5, &signal, 512)
      let delay = Int((unit_latency(5) * Double(pro.rate)).rounded())
      let source: [Float] = [1] + Array(repeating: 0, count: 1023) + dry
      for k in signal.indices {
        let j = 1024 + k - 2 * delay
        precondition(signal[k] == (j < 0 ? 0 : source[j]))
      }
      set_host(nil, 0)
      unit_close()
    }
    for m in Mode.allCases {
      var session = m.initial()
      precondition(session.alignmentMode == 0)
      session.alignmentMode = -1
      precondition(session.compensate == false && session.followFrames == nil)
      session.alignmentMode = 8192
      session[au: 3] = InsertAU(kind: 1, wet: 1)
      session[au: 5] = InsertAU(kind: 4, wet: 1)
      let clone = try JSONDecoder().decode(SceneData.self, from: JSONEncoder().encode(session))
      precondition(clone.alignmentMode == 8192)
      clone.updatePro(m)
      precondition(clone.prepareUnits(m) == nil)
      precondition(unit_refresh(0) == 0 && unit_refresh(1) == 0)
      var audio = [Float](repeating: 0, count: 512)
      for i in m.active {
        audio[0] = 0.5
        unit_render(UInt(i), &audio, 256)
        precondition(unit_error(UInt(i)) == 0 && audio.allSatisfy { $0.isFinite })
      }
      let metrics = SessionReport(clone, m)
      precondition(metrics.liveStripFrames != nil && metrics.busUpdates == 0)
      set_host(nil, 0)
      unit_close()
    }
    print("PASS • Apple Audio Unit live alignment and saved settings across all layouts")
    surround(0, 1)
    print("Surround, scripts, MIDI values and four native effects passed")
    for m in Mode.allCases {
      let c = m.initial()
      precondition(c.channels.count == 16 && Set(m.ports).count == m.ports.count)
      precondition(m.inputs.count == [3, 5, 8][m.id])
      precondition(m.outputs.count == [2, 5, 8][m.id])
    }
    var snapshot = Mode.pro.initial()
    precondition(PortableMix(version: 1, mode: 2, channels: snapshot.channels).valid(.pro))
    let legacy = try JSONDecoder().decode(SceneData.self, from: JSONEncoder().encode(snapshot))
    precondition(!legacy.tools.enabled && !legacy.tools.direct && legacy[wire: 8].quality == -1)
    for code in 0..<4 {
      let json = Data("{\"format\":\(code),\"quality\":-1}".utf8)
      let old = try JSONDecoder().decode(Wire.self, from: json)
      precondition(old.format == code && old.width == code / 2 && old.encoding == code % 2)
    }
    for m in Mode.allCases {
      layout(UInt32(m.rawValue))
      clear_links()
      var cfg = m.initial()
      cfg.peer = "127.0.0.1"
      cfg.send = true
      var wire = Wire()
      wire.setWidth(8, owner: 3)
      precondition(wire.txLanes == [6, 7, -1, -1, -1, -1, -1, -1])
      for enc in Wire.formats.indices {
        wire.encoding = enc
        precondition(wire.encoding == enc && wire.width == 8 && wire.apply(8, m))
      }
      precondition(wire.packetFrames(2) == 22)
      precondition(wire.filterMS(48000, receive: false) == 0)
      for rate in Wire.rates {
        wire.sampleRate = rate
        precondition(wire.apply(8, m))
      }
      wire.sampleRate = -1
      precondition(!wire.apply(8, m))
      wire.sampleRate = 16000
      precondition(abs(wire.filterMS(48000, receive: false) - 2) < 0.000001)
      wire.txLanes = [0, 1, 6, 7]
      cfg[wire: 8] = wire
      precondition(cfg.blocked(0, 0) && cfg.blocked(0, 3))
      if m != .core { precondition(!cfg.blocked(0, 4)) }
      cfg[wire: 0].rxSides = Sides(left: 4, right: 5)
      precondition(cfg[wire: 0].apply(0, m))
      cfg.output = "Private stream"
      let report = SessionReport(cfg, m)
      precondition(report.streams.map(\.id) == [8] && report.layout == m.title)
      precondition(report.streams[0].sampleRateHz == 16000 && report.streams[0].filterDelayMS == 2)
      let exported = try report.json()
      let decodedReport = try JSONDecoder().decode(SessionReport.self, from: exported)
      let text = String(decoding: exported, as: UTF8.self)
      precondition(
        decodedReport == report && !text.contains(cfg.peer) && !text.contains(cfg.output))
      cfg.receive = true
      cfg[link: 1].on = true
      precondition(SessionReport(cfg, m).streams.map(\.id) == [0, 8])
      cfg.devices[1] = "VBAN"
      precondition(SessionReport(cfg, m).streams.map(\.id) == [0, 1, 8])
      let decoded = try JSONDecoder().decode(SceneData.self, from: JSONEncoder().encode(cfg))
      precondition(decoded == cfg)
      precondition((try? MixScript.run("Strip[0]." + m.name(0) + " = on", cfg, m)) == nil)
      wire.setWidth(1, owner: 3)
      precondition(wire.encoding == 5 && wire.width == 1 && wire.txLanes == nil)
      wire.setWidth(0, owner: 3)
      precondition(wire.encoding == 5 && wire.width == 0)
      wire.txLanes = [0, 16]
      precondition(!wire.apply(8, m))
      cfg[wire: 0].rxSides = Sides(left: 8, right: 9)
      precondition(!cfg[wire: 0].apply(0, m))
    }
    layout(1)
    clear_links()
    print(
      "PASS • per-stream rates, filter latency, anonymized report export and active stream selection"
    )
    print("PASS • legacy wire settings, packet sizing, channel patch, UI and macro lockouts")
    snapshot[wire: 8].format = 3
    snapshot.channels[5].rack.bands.values[2] = 0.9
    snapshot.tools.enabled = true
    let restored = try JSONDecoder().decode(SceneData.self, from: JSONEncoder().encode(snapshot))
    precondition(restored == snapshot)
    snapshot.channels[5].rack.bands.amounts = []
    precondition(!PortableMix(version: 1, mode: 2, channels: snapshot.channels).valid(.pro))
    snapshot.channels[5].rack.compression = nil
    snapshot.channels[0].rack.sends = []
    precondition(!PortableMix(version: 1, mode: 2, channels: snapshot.channels).valid(.pro))
    let d = Desk()
    d.config = SceneData()
    d.config.channels[3].rack.name = "Music"
    d.config.channels[3].rack.sends[3] = -6
    d.config.channels[8].rack.right = 1
    for (i, c) in d.config.channels.enumerated() { c.apply(i, false) }
    let data = try JSONEncoder().encode(d.config)
    let loaded = try JSONDecoder().decode(SceneData.self, from: data)
    precondition(loaded == d.config)
    d.remote.desk = d
    d.remote.connected = true
    d.remote.slots[0] = BindingSlot(target: 3, action: 3, midi: 0xb001)
    d.remote.handle(0x20b0_017f)
    precondition(d.config.channels[3].db == 12)
    for action in [3, 4] {
      let step = MacroStep(target: 3, action: action)
      d.remote.slots[0] = BindingSlot(target: 3, action: action, midi: 0xe500)
      d.remote.slots[0].steps.append(MacroStep(target: 3, action: 0))
      let before = d.config.channels[3].mute
      for v in [0, 1, 127, 128, 8191, 8192, 8193, 16382, 16383] {
        let word = UInt32(0x20e5_0000) | UInt32((v & 127) << 8) | UInt32(v >> 7)
        d.remote.handle(word)
        precondition(Remote.feedbackWord(0xe500, step, d.config, d.mode) == word)
        precondition(before == d.config.channels[3].mute)
      }
    }
    d.remote.handle(0x20e5_0040)
    precondition(d.config.channels[3].pan == 0)
    d.remote.slots[0] = BindingSlot(target: 3, action: 3, midi: 0xb001)
    print("PASS • 14-bit fader and pan, exact round trips, no toggle spill")
    let old = Data(#"[{"target":3,"action":10,"scene":"Call","midi":45057}]"#.utf8)
    let migrated = BindingSlot.load(old, .plus)
    precondition(
      migrated.count == 32 && migrated[0].steps[0].scene == "Call" && migrated[0].midi == 0xb001)
    precondition(migrated[8...].allSatisfy { $0.steps[0].action == 15 })
    precondition(Set((0..<32).map(BindingSlot.key)).count == 32)
    let savedConfig = d.config
    let previousMode = d.mode
    d.mode = .plus
    d.remote.slots = BindingSlot.load(nil, .plus)
    var scene = d.config.channels
    scene[3].db = -18
    scene[0].mask = 8
    d.scenes["Test"] = scene
    var macro = BindingSlot(midi: 0x903c)
    macro.name = "Call"
    macro.steps = [
      MacroStep(target: 3, action: 16), MacroStep(action: 10, scene: "Test"),
      MacroStep(target: 3, action: 19, value: 3), MacroStep(target: 0, action: 8),
      MacroStep(target: 3, action: 16), MacroStep(target: 5, action: 23),
    ]
    d.remote.slots[31] = macro
    let encoded = try JSONEncoder().encode(d.remote.slots)
    precondition(BindingSlot.load(encoded, .plus) == d.remote.slots)
    d.remote.handle(0x2090_3c7f)
    precondition(
      d.config.channels[3].db == -15 && d.config.channels[3].mute
        && d.config.channels[5].rack.bands.on)
    precondition(d.config.channels[0].mask & 8 == 0)
    let after = d.config
    d.remote.handle(0x2090_3c00)
    precondition(d.config == after)
    d.remote.slots[8].steps = [
      MacroStep(target: 3, action: 17), MacroStep(target: 3, action: 18, value: 10),
      MacroStep(target: 3, action: 19, value: 6),
    ]
    d.remote.execute(8, keyboard: true)
    precondition(!d.config.channels[3].mute && d.config.channels[3].db == 12)
    d.mode = .core
    d.remote.slots[16].steps = [MacroStep(target: 3, action: 6), MacroStep(target: 15, action: 16)]
    let before = d.config
    d.remote.execute(16, keyboard: true)
    precondition(before == d.config)
    for m in Mode.allCases {
      d.mode = m
      d.config = m.initial()
      d.remote.slots = BindingSlot.load(nil, m)
      d.config.channels[0].solo = true
      d.remote.slots[0].steps = [
        MacroStep(target: 3, action: 25), MacroStep(target: 3, action: 27),
        MacroStep(target: 5, action: 28),
      ]
      d.remote.execute(0, keyboard: true)
      precondition(
        !d.config.channels[0].solo && d.config.channels[3].solo && d.config[au: 3].dry
          && d.config.channels[5].rack.safe)
      d.remote.slots[0].steps = [MacroStep(action: 26)]
      d.remote.execute(0, keyboard: true)
      precondition(!d.config.channels[3].solo)
      d.config = m.initial()
      for j in 0..<32 {
        d.remote.slots[j].steps = [MacroStep(target: 3, action: 18, value: Double(j - 32))]
        d.remote.slots[j].midi = 0xb000 + j
      }
      for j in 0..<32 {
        d.remote.execute(j, keyboard: true)
        precondition(d.config.channels[3].db == Double(j - 32))
        d.config.channels[3].db = 0
        d.remote.handle(0x20b0_007f | UInt32(j << 8))
        precondition(d.config.channels[3].db == Double(j - 32))
      }
      let main = m.inputs.firstIndex(of: 3)!
      let source = """
        # monitor preset
        Strip[\(main)].Duck = 0
        Strip[\(main)].Depth = 16
        Strip[\(main)].A1 = on
        Strip[\(main)].A1.Level = -6
        Strip[\(main)].A1.Map = mono-l
        Strip[\(main)].A1.Pre = on
        Strip[\(main)].A1.Flip = on
        Bus[0].Multiband = on
        """
      d.remote.slots[31].steps = [MacroStep(action: 24, script: source)]
      d.remote.execute(31, keyboard: true)
      let rack = d.config.channels[3].rack
      precondition(
        rack.duck.key == 0 && rack.duck.depth == 16 && rack[send: 0].byte == 29
          && rack.sends[0] == -6 && d.config.channels[5].rack.bands.on)
      let clean = d.config
      for command in [
        "Strip[0].B1 = on", "Strip[99].Mute = on", "Bus[0].Gain = nan", "Bus[0].Gain = 13",
        "Strip[0].Duck = 0", "exec = test", String(repeating: "Bus[0].Mute = toggle\n", count: 65),
      ] {
        d.remote.slots[31].steps = [
          MacroStep(target: 3, action: 16),
          MacroStep(action: 24, script: "Bus[0].Gain = -50\n" + command),
        ]
        d.remote.execute(31, keyboard: true)
        precondition(clean == d.config)
      }
      var bad = clean.channels
      bad[3].rack[send: 0].map = SendMode.names.count
      precondition(!PortableMix(version: 1, mode: m.rawValue, channels: bad).valid(m))
      let restored = try JSONDecoder().decode(SceneData.self, from: JSONEncoder().encode(clean))
      precondition(restored == clean)
      print("PASS • \(m.title) script, rollback, sidechain, send map and return protection")
      d.config.channels[5].rack.bands.shape.cuts[2] = 2400
      let copy = try JSONDecoder().decode(SceneData.self, from: JSONEncoder().encode(d.config))
      precondition(copy.channels[5].rack.bands.shape.cuts[2] == 2400)
      d.config.channels[5].rack.bands.custom = Shape(cuts: [20])
      precondition(!PortableMix(version: 1, mode: m.rawValue, channels: d.config.channels).valid(m))
    }
    print("PASS • 96 keyboard and 96 MIDI dispatches, compressor persistence and validation")
    d.mode = previousMode
    d.config = savedConfig
    let ports = [
      AudioPort(id: 0, name: "USB", uid: "one"), AudioPort(id: 1, name: "USB", uid: "two"),
    ]
    precondition(
      AudioPort.match(ports, "USB", nil) == nil
        && AudioPort.match(ports, "Old name", "two") == ports[1])
    precondition(AudioPort.match(ports, "USB", "lost") == nil)
    for key in ["scene", "scenes", "macros", "composite"] {
      precondition(Mode.allCases.map { $0.key(key) } == [key + ".Standard", key, key + ".Potato"])
    }
    precondition(Mode.allCases.map { $0.title } == ["Core", "Plus", "Pro"])
    print("PASS • Layout names preserve DP1 scene, shortcut and mapping keys")
    let browser = BrowserOwner(id: "com.google.Chrome", name: "Chrome", root: "/Apps/Chrome.app")
    let helper = browser.root + "/Contents/Frameworks/Helper.app/Contents/MacOS/Helper"
    precondition(BrowserOwner.match(helper, in: [browser])?.id == browser.id)
    for other in ["/System/Library/WebKit", "/Apps/Chrome.app.backup/Contents/Helper",
                  "/Apps/Chrome.app/Contents/../Unrelated"] {
      precondition(BrowserOwner.match(other, in: [browser]) == nil)
    }
    let safari = BrowserOwner(id: "com.apple.Safari", name: "Safari", root: "/Applications/Safari.app")
    let gpu = "/WebKit.framework/Versions/A/XPCServices/com.apple.WebKit.GPU.xpc/Contents/MacOS/com.apple.WebKit.GPU"
    let service = "/System/Library/StagedFrameworks/Safari" + gpu
    precondition(BrowserOwner.match(service, in: [browser, safari])?.id == safari.id)
    precondition(BrowserOwner.match("/System/Volumes/Preboot/Cryptexes/App" + service, in: [safari])?.id == safari.id)
    precondition(BrowserOwner.match("/System/Library/Frameworks" + gpu, in: [safari]) == nil)
    precondition(BrowserOwner.match(service, in: [browser]) == nil)
    let nested = BrowserOwner(id: "other", name: "Other",
      root: browser.root + "/Contents/Frameworks/Helper.app")
    precondition(BrowserOwner.match(helper, in: [browser, nested]) == nil)
    precondition(Meter.next(0, peak: 0) == 0)
    precondition(Meter.next(0, peak: 2) == 1)
    precondition(abs(Meter.next(0, peak: 0.1) - 2.0 / 3) < 0.00001)
    var decaying = 1.0
    for _ in 0..<50 { decaying = Meter.next(decaying, peak: 0) }
    precondition(decaying == 0)
    print("PASS • Meter floor, ceiling, logarithmic level and idle settling")
    var progress = StreamProgress()
    precondition(progress.check(10, canRestart: true, now: 0) == .none)
    for t in [0.25, 0.5, 0.75, 0.99] {
      precondition(progress.check(10, canRestart: true, now: t) == .none)
    }
    precondition(progress.check(10, canRestart: false, now: 1) == .warn)
    precondition(progress.check(10, canRestart: true, now: 1.25) == .restart)
    precondition(progress.check(0, canRestart: true, now: 2) == .none)
    precondition(progress.check(0, canRestart: true, now: 3) == .warn)
    progress.resetObservation()
    for n in 1...41 {
      precondition(progress.check(UInt64(n), canRestart: true, now: 4 + Double(n)/4) == .none)
    }
    precondition(progress.check(41, canRestart: true, now: 15.25) == .restart)
    print("PASS • Browser helper ownership, ambiguous paths and bounded clock recovery")
    let watch = CaptureWatch()
    precondition(watch.needsScan() && watch.needsScan())
    watch.start()
    precondition(watch.needsScan())
    if watch.observing {
      for _ in 1...29 { precondition(!watch.needsScan()) }
      precondition(watch.needsScan())
      watch.invalidate()
      watch.invalidate()
      precondition(watch.needsScan() && !watch.needsScan())
    }
    watch.stop()
    precondition(!watch.observing && watch.needsScan())
    print("PASS • Capture watch fallback, coalescing and teardown")
    let appSource = AudioPort(id: -100, name: "App · Test", uid: CaptureSource.prefix + "org.example.player")
    precondition(!Desk.needsMicrophone([3: appSource, 5: ports[0]]))
    precondition(Desk.needsMicrophone([3: appSource, 0: ports[1]]))
    precondition(Desk.needsMicrophone([3: ports[0]]))
    let priorPorts = d.ports
    for layout in Mode.allCases {
      d.mode = layout
      var scene = layout.initial()
      scene.devices[3] = appSource.name
      scene.pins = [3: appSource.uid]
      d.ports = [appSource] + [4, 8, 9, 12, 15].map {
        AudioPort(id: Int32($0), name: scene.devices[$0], uid: "loop-\($0)")
      }
      d.config = scene
      precondition(d.otherStrip(appSource.uid, excluding: 0) == 3)
      precondition(d.otherStrip(appSource.uid, excluding: 3) == nil)
      let baseline = d.resolve(binding: true)!
      precondition(Desk.needsMicrophone(baseline) == (layout != .core))
      scene.skipAppLoopbacks = true
      d.config = try JSONDecoder().decode(SceneData.self, from: JSONEncoder().encode(scene))
      let reduced = d.resolve(binding: true)!
      precondition(!Desk.needsMicrophone(reduced) && reduced[8] != nil)
      precondition(reduced == baseline.filter { $0.key != 4 && $0.key != 12 })
      d.config.skipAppLoopbacks = false
      precondition(d.resolve(binding: true) == baseline)
      scene.pins = nil
      precondition(!scene.skipsInput(4) && !scene.skipsInput(12))
    }
    d.mode = previousMode
    d.config = savedConfig
    d.ports = priorPorts
    print("PASS • App Main preserves virtual outputs and restores optional inputs in all layouts")
    let oldPort = AudioPort(id: 1, name: "Bridge2Main 2ch", uid: "Bridge2Main2ch_UID")
    let newPort = AudioPort(id: 1, name: "Bridge Main 2ch", uid: oldPort.uid)
    precondition(AudioPort.match([oldPort], newPort.name, nil) == oldPort)
    precondition(AudioPort.match([newPort], oldPort.name, nil) == newPort)
    precondition(AudioPort.match([newPort], oldPort.name, "missing") == nil)
    print(
      "PASS • shortcut migration, four banks, macro order, MIDI release, route protection, device identity"
    )
    d.remote.connected = false
    d.remote.beginNetwork(Patch(rx: true))
    d.remote.slots = BindingSlot.load(nil, d.mode)
    d.remote.slots[0] = BindingSlot(target: 3, action: 0, midi: 0x903c)
    d.remote.slots[0].edge = true
    d.remote.slots[0].releaseSlot = 31
    d.remote.slots[31] = BindingSlot(target: 3, action: 17)
    d.config.channels[3].mute = false
    d.remote.handle(0x2090_3c7f, network: true)
    d.remote.handle(0x2090_3c60, network: true)
    precondition(d.config.channels[3].mute)
    d.remote.handle(0x2080_3c40, network: true)
    precondition(!d.config.channels[3].mute)
    d.remote.slots[1] = BindingSlot(target: 3, action: 4, midi: 0xe500)
    d.remote.handle(0x20e5_0140, network: true)
    precondition(d.config.channels[3].pan == 1.0 / 8191.0)
    d.remote.endNetwork()
    d.remote.handle(0x2090_3c7f, network: true)
    precondition(!d.config.channels[3].mute)
    var patch = Patch()
    precondition(patch.conflict(0, 1) && !patch.conflict(1, 5))
    patch[pair: 1] = 1
    precondition(!patch.conflict(0, 1))
    patch.select(1, Sides(left: 5, right: 0))
    precondition(patch.conflict(0, 1))
    patch.select(1, Sides(left: 5, right: -1))
    precondition(!patch.conflict(0, 1))
    let patchCopy = try JSONDecoder().decode(Patch.self, from: JSONEncoder().encode(patch))
    precondition(patchCopy.sides(1, 8) == Sides(left: 5, right: -1))
    print("PASS • VBAN macro press and release, network disable and patch conflicts")
    let url = FileManager.default.temporaryDirectory.appendingPathComponent(
      UUID().uuidString + ".wav")
    defer { try? FileManager.default.removeItem(at: url) }
    let rec = Recorder()
    rec.begin(8, 48000, url)
    precondition(rec.active)
    let samples = Array(repeating: Float(0.5), count: 512)
    process(3, samples, nil, 2, nil, nil, 0, 256)
    rec.stop()
    let f = try AVAudioFile(forReading: url)
    let buf = AVAudioPCMBuffer(pcmFormat: f.processingFormat, frameCapacity: 256)!
    try f.read(into: buf)
    let p = buf.floatChannelData!
    precondition(
      buf.frameLength == 256 && p[0][255] > 0.24 && p[0][255] < 0.26 && p[1][47] == 0
        && p[1][48] > 0)
    finish()
    let deck = Player()
    deck.load(url, 48000)
    precondition(deck.playing && deck_space() == 16384 - 256)
    deck.togglePause()
    process(3, Array(repeating: Float(0), count: 512), nil, 2, nil, nil, 0, 256)
    precondition(deck_space() == 16384 - 256)
    deck.togglePause()
    deck.seek(0)
    deck.fill()
    process(3, Array(repeating: Float(0), count: 512), nil, 2, nil, nil, 0, 256)
    precondition(meter(4, 0) > 0.22)
    deck.tracks = [url, url]
    deck.fill()
    precondition(deck.current == 1 && deck.playing)
    deck.command(29, 48000)
    precondition(deck.current == 0)
    deck.command(32, 48000)
    deck.command(29, 48000)
    precondition(deck.current == 1)
    deck.command(30, 48000)
    deck.command(21, 48000)
    precondition(deck.paused && deck.current == 0)
    deck.command(33, 48000)
    precondition(deck.playing && !deck.paused)
    deck.command(22, 48000)
    precondition(!deck.playing)
    print("PASS • transport commands and playlist wrapping")
    finish()
    layout(2)
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: false)
    defer { try? FileManager.default.removeItem(at: dir) }
    rec.beginFiles(Mode.pro.active, 48000) { dir.appendingPathComponent(labels[$0] + ".wav") }
    control(3, 0, 0, 1, 8, 1, 1, 1, 0, 0)
    for _ in 0..<10 { process(3, samples, nil, 2, nil, nil, 0, 256) }
    rec.stop()
    for i in Mode.pro.active {
      let track = try AVAudioFile(forReading: dir.appendingPathComponent(labels[i] + ".wav"))
      precondition(track.length == 2560)
      try track.read(into: buf, frameCount: 256)
      if i == 3 { precondition(buf.floatChannelData![0][255] == 0.5) }
      if i == 8 { precondition(buf.floatChannelData![0][255] == 0) }

    }
    for width in [2, 4, 6, 8] {
      let wav = dir.appendingPathComponent("composite-\(width).wav")
      let map = CompositeMap(width: width, lanes: [7, 6, -1, 16, 6, 7, 17, -1])
      rec.composite(map, .pro, 48000, wav)
      precondition(rec.active, rec.message)
      let input = (0..<512).map { Float($0 % 2 == 0 ? 0.25 : -0.5) }
      for _ in 0..<12 { process(3, input, nil, 2, nil, nil, 0, 256) }
      rec.stop()
      let file = try AVAudioFile(forReading: wav)
      precondition(file.length == 3072 && file.processingFormat.channelCount == width)
      let channels = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: 3072)!
      try file.read(into: channels)
      let expected: [Float] = [-0.5, 0.25, 0, 0, 0.25, -0.5, 0, 0]
      for k in 0..<width {
        for frame in [0, 255, 256, 3071] {
          precondition(channels.floatChannelData![k][frame] == expected[k])
        }
      }
    }
    print(
      "PASS • 2/4/6/8-channel composite WAV round trips with source order, silence and duplicate lanes"
    )
    print("PASS • three layouts and 16 aligned WAV files, dry input retained while muted")
    finish()
    print(
      "PASS • scene serialization, MIDI mapping, send level, delay, WAV capture and Aux playback")
  }
}
