import AVFoundation
import CoreAudioKit

final class TestGain: AUAudioUnit, @unchecked Sendable {
  private var ins: AUAudioUnitBusArray!
  private var outs: AUAudioUnitBusArray!
  override init(
    componentDescription d: AudioComponentDescription,
    options: AudioComponentInstantiationOptions = []
  ) throws {
    try super.init(componentDescription: d, options: options)
    let f = AVAudioFormat(standardFormatWithSampleRate: 48000, channels: 2)!
    ins = AUAudioUnitBusArray(
      audioUnit: self, busType: .input, busses: [try AUAudioUnitBus(format: f)])
    outs = AUAudioUnitBusArray(
      audioUnit: self, busType: .output, busses: [try AUAudioUnitBus(format: f)])
  }
  override var inputBusses: AUAudioUnitBusArray { ins }
  override var outputBusses: AUAudioUnitBusArray { outs }
  override var internalRenderBlock: AUInternalRenderBlock {
    { flags, time, n, bus, out, events, pull in
      guard let pull = pull else { return -50 }
      let code = pull(flags, time, n, 0, out)
      if code == 0 {
        for b in UnsafeMutableAudioBufferListPointer(out) {
          let data = b.mData!.assumingMemoryBound(to: Float.self)
          for i in 0..<Int(n) { data[i] *= 0.5 }
        }
      }
      return code
    }
  }
}
@main struct Trial {
  static func main() {
    var desc = AudioComponentDescription(
      componentType: kAudioUnitType_Effect, componentSubType: 0x5473_7447,
      componentManufacturer: 0x4272_6467, componentFlags: 0, componentFlagsMask: 0)
    AUAudioUnit.registerSubclass(TestGain.self, as: desc, name: "Bridge: TestGain", version: 1)
    guard let c = AudioComponentFindNext(nil, &desc) else { fatalError() }
    AudioComponentGetDescription(c, &desc)
    print("flags", desc.componentFlags)
    desc.componentFlags = 4
    desc.componentFlagsMask = 4
    var finished = false
    AVAudioUnit.instantiate(with: desc, options: .loadOutOfProcess) { au, err in
      DispatchQueue.main.async {
        guard let au = au else {
          print(err as Any)
          exit(2)
        }
        let code = unit_attach(3, UnsafeMutableRawPointer(au.audioUnit), 48000)
        print("attach", code)
        if code != 0 { exit(3) }
        unit_mix(3, 1)
        precondition(unit_warm(3, 256) == 0)
        var x = [Float](repeating: 0.25, count: 512)
        unit_render(3, &x, 256)
        precondition(unit_error(3) == 0)
        unit_close()
        withExtendedLifetime(au) {}
        if x[0] != 0.125 { exit(4) }
        print("PASS • local AUv3 gain fixture and borrowed render")
        finished = true
      }
    }
    let timeout = Date().addingTimeInterval(5)
    while !finished && Date() < timeout { RunLoop.main.run(until: Date().addingTimeInterval(0.01)) }
    if !finished { exit(5) }
  }
}
