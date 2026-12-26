import AppKit
import AVFoundation
struct AudioPort { let id: Int32; let name,uid:String }
func bindTap(_ id: UInt32) -> Int32 { Int32(id) }
@main struct TapCheck {
 static func main() throws {
  _ = NSApplication.shared
  if CommandLine.arguments.count > 1 {
    let engine = AVAudioEngine()
    _ = engine.mainMixerNode
    try engine.start()
    RunLoop.main.run(until:Date(timeIntervalSinceNow:14))
    engine.stop()
    return
  }
  func spawn() throws -> Process {
    let p = Process()
    p.executableURL = URL(fileURLWithPath:FileManager.default.currentDirectoryPath + "/target/HelperFixture.app/Contents/MacOS/HelperFixture")
    p.arguments = ["silent"]
    try p.run()
    RunLoop.main.run(until:Date(timeIntervalSinceNow:1))
    return p
  }
  func fixture() -> CaptureSource? {
    CaptureSource.discover().first { $0.port.uid == CaptureSource.prefix + "local.bridge.fixture.helper" }
  }
  let first = try spawn()
  defer { if first.isRunning { first.terminate() } }
  guard let source = fixture() else { print("Missing fixture");exit(2) }
  let capture = AppCapture()
  defer { capture.close() }
  if let failure = capture.prepare([source]) { print(failure);exit(3) }
  var ports = [AudioPort]()
  capture.bind(&ports)
  let second = try spawn()
  defer { if second.isRunning { second.terminate() } }
  print("Process count",source.processes.count,fixture()?.processes.count ?? 0)
  precondition(fixture()?.processes.count == 2)
  precondition(!capture.changed)
  first.terminate()
  RunLoop.main.run(until:Date(timeIntervalSinceNow:1))
  precondition(fixture()?.processes.count == 1)
  precondition(!capture.changed)
  var after = [AudioPort]()
  capture.bind(&after)
  precondition(ports.first?.id == after.first?.id)
  print("PASS retained aggregate through process changes")
 }
}
