import AVFoundation
import AppKit
import CoreAudioKit

@main struct Check {
  static func main() {
    _ = NSApplication.shared
    let au = AVAudioUnitEQ(numberOfBands: 2)
    let code = unit_attach(3, UnsafeMutableRawPointer(au.audioUnit), 48000)
    print("Attach", code)
    if code != 0 { exit(1) }
    unit_mix(3, 1)
    precondition(unit_warm(3, 256) == 0)
    var signal = [Float](repeating: 0, count: 512)
    signal[0] = 0.25
    unit_render(3, &signal, 256)
    precondition(signal[0] == 0.25 && unit_error(3) == 0)
    unit_close()
    withExtendedLifetime(au) {}
    precondition(unit_open(5, 1, 48000) == 0)
    autoreleasepool {
      let view = AUGenericView(audioUnit: AudioUnit(OpaquePointer(unit_handle(5)!)))
      print("Generic editor size", view.frame.size)
      precondition(view.frame.height > 0)
    }
    unit_close()
    print("PASS • borrowed AVAudioUnit, silent warm-up, rendering, generic editor")
  }
}
