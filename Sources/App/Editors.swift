import AVFoundation
import AppKit
import CoreAudioKit

// AVAudioUnit owns extension instances. The C renderer borrows their handles
// only between preparation and device shutdown.
final class PlugIns {
  var extensions = [Int: AVAudioUnit]()
  private var panels = [Int: NSPanel]()
  private var generation = 0
  func close() {
    generation += 1
    for panel in panels.values {
      panel.orderOut(nil)
      panel.contentViewController = nil
      panel.close()
    }
    panels.removeAll()
    set_host(nil, 0)
    unit_close()
    extensions.removeAll()
  }
  func load(_ mix: SceneData, _ mode: Mode, done: @escaping (String?) -> Void) {
    let token = generation
    let ids = mode.active.filter {
      mix[au: $0].effect?.v3 == true && !(mix.patch.insert && ($0 == 1 || $0 == 6))
    }
    func next(_ offset: Int) {
      guard token == generation else { return }
      guard offset < ids.count, let e = mix[au: ids[offset]].effect else {
        done(nil)
        return
      }
      let desc = AudioComponentDescription(
        componentType: kAudioUnitType_Effect, componentSubType: e.subtype,
        componentManufacturer: e.maker, componentFlags: 4, componentFlagsMask: 4)
      AVAudioUnit.instantiate(with: desc, options: .loadOutOfProcess) { [weak self] unit, error in
        DispatchQueue.main.async {
          guard let self = self, self.generation == token else { return }
          guard let unit = unit else {
            done(error?.localizedDescription ?? "Cannot load " + e.name)
            return
          }
          self.extensions[ids[offset]] = unit
          next(offset + 1)
        }
      }
    }
    if !ids.isEmpty {
      DispatchQueue.main.asyncAfter(deadline: .now() + 30) { [weak self] in
        guard let self = self, self.generation == token, self.extensions.count < ids.count else {
          return
        }
        done("Audio Unit startup timed out")
      }
    }
    next(0)
  }
  func edit(_ i: Int, _ title: String) {
    if let panel = panels[i] {
      panel.makeKeyAndOrderFront(nil)
      return
    }
    let token = generation
    func show(_ custom: NSViewController?) {
      guard token == generation, let raw = unit_handle(UInt(i)), panels[i] == nil else { return }
      let vc = custom ?? NSViewController()
      if custom == nil {
        let generic = AUGenericView(audioUnit: AudioUnit(OpaquePointer(raw)))
        vc.view = generic
      }
      let frame = vc.view.frame.size
      let size = vc.preferredContentSize
      let panel = NSPanel(
        contentRect: NSRect(
          x: 0, y: 0, width: max(320, size.width > 0 ? size.width : frame.width),
          height: max(120, size.height > 0 ? size.height : frame.height)),
        styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
      panel.title = title
      panel.isReleasedWhenClosed = false
      panel.worksWhenModal = true
      panel.contentViewController = vc
      panel.center()
      panels[i] = panel
      panel.makeKeyAndOrderFront(nil)
    }
    if let ext = extensions[i] {
      ext.auAudioUnit.requestViewController { vc in DispatchQueue.main.async { show(vc) } }
    } else {
      show(nil)
    }
  }
}
