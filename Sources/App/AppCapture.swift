import AppKit
import CoreAudio

// Only group helpers physically inside a running browser bundle. Shared
// WebKit services cannot safely be attributed by process name alone.
struct BrowserOwner {
  let id: String, name: String, root: String
  static let supported: Set<String> = [
    "com.google.Chrome", "com.google.Chrome.beta", "com.google.Chrome.canary",
    "com.microsoft.edgemac", "com.brave.Browser", "com.vivaldi.Vivaldi",
    "org.mozilla.firefox", "org.mozilla.nightly", "company.thebrowser.Browser",
    "com.apple.Safari", "com.apple.SafariTechnologyPreview", "app.zen-browser.zen"
  ]
  static func running() -> [BrowserOwner] {
    NSWorkspace.shared.runningApplications.compactMap { app in
      guard app.activationPolicy == .regular, let id = app.bundleIdentifier,
            supported.contains(id), let url = app.bundleURL else { return nil }
      return BrowserOwner(id: id, name: app.localizedName ?? id, root: url.path)
    }
  }
  static func match(_ path: String, in owners: [BrowserOwner]) -> BrowserOwner? {
    guard !path.contains("/../") else { return nil }
    // Safari can run its audio service outside the .app in Apple's
    // Safari-specific staged framework. Never match the shared WebKit GPU.
    let service = "/System/Library/StagedFrameworks/Safari/WebKit.framework/Versions/A/XPCServices/com.apple.WebKit.GPU.xpc/Contents/MacOS/com.apple.WebKit.GPU"
    if path == service || path == "/System/Volumes/Preboot/Cryptexes/App" + service {
      return owners.first { $0.id == "com.apple.Safari" &&
        ($0.root == "/Applications/Safari.app" || $0.root == "/System/Applications/Safari.app" ||
         $0.root == "/System/Volumes/Preboot/Cryptexes/App/System/Applications/Safari.app") }
    }
    var result: BrowserOwner?
    for owner in owners where path.hasPrefix(owner.root + "/Contents/") {
      if let result, result.id != owner.id { return nil }
      result = owner
    }
    return result
  }
}

struct CaptureSource {
  static let prefix = "bridge-app:"
  let port: AudioPort
  let processes: [AudioObjectID]

  static func discover() -> [CaptureSource] { snapshot() ?? [] }

  // A failed HAL read must not look like every captured app quit.
  static func snapshot() -> [CaptureSource]? {
    guard #available(macOS 14.2, *) else { return [] }
    var address = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyProcessObjectList,
      mScope: kAudioObjectPropertyScopeGlobal, mElement: 0)
    let system = AudioObjectID(kAudioObjectSystemObject)
    var size: UInt32 = 0
    guard AudioObjectGetPropertyDataSize(system, &address, 0, nil, &size) == noErr,
          size % 4 == 0 else { return nil }
    if size == 0 { return [] }
    var objects = [AudioObjectID](repeating: 0, count: Int(size) / 4)
    guard AudioObjectGetPropertyData(system, &address, 0, nil, &size, &objects) == noErr else { return nil }
    let browsers = BrowserOwner.running()
    var path = [CChar](repeating: 0, count: 4096)
    var groups = [String: [AudioObjectID]]()
    var names = [String: String]()
    for object in objects.prefix(Int(size) / 4) {
      var pid: pid_t = 0
      var bytes: UInt32 = 4
      address.mSelector = kAudioProcessPropertyPID
      guard AudioObjectGetPropertyData(object, &address, 0, nil, &bytes, &pid) == noErr,
            pid > 0, pid != getpid() else { continue }
      if !browsers.isEmpty, proc_pidpath(pid, &path, 4096) > 0,
         let owner = BrowserOwner.match(String(cString: path), in: browsers) {
        groups[owner.id, default: []].append(object)
        names[owner.id] = owner.name
      } else if let app = NSRunningApplication(processIdentifier: pid),
                let key = app.bundleIdentifier, key != Bundle.main.bundleIdentifier,
                app.activationPolicy != .prohibited {
        groups[key, default: []].append(object)
        names[key] = app.localizedName ?? key
      }
    }
    return groups.keys.sorted().enumerated().map { index, key in
      CaptureSource(port: AudioPort(id: -100 - Int32(index), name: "App · " + names[key]!,
                                   uid: prefix + key), processes: groups[key]!.sorted())
    }
  }
}

// Main queue only. Collapse bursts into the existing one-second health
// check. A periodic rescan covers missed events and late app metadata.
final class CaptureWatch {
  private var listener: AudioObjectPropertyListenerBlock?
  private var dirty = true
  private var ticks = 0
  var observing: Bool { listener != nil }

  @available(macOS 14.2, *)
  private var address: AudioObjectPropertyAddress {
    AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyProcessObjectList,
      mScope: kAudioObjectPropertyScopeGlobal, mElement: 0)
  }
  func start() {
    guard #available(macOS 14.2, *), listener == nil else { return }
    dirty = true
    let block: AudioObjectPropertyListenerBlock = { [weak self] _, _ in self?.invalidate() }
    var property = address
    if AudioObjectAddPropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject),
        &property, .main, block) == noErr { listener = block }
  }
  func invalidate() { dirty = true }
  func needsScan() -> Bool {
    ticks += 1
    guard dirty || !observing || ticks >= 30 else { return false }
    dirty = false
    ticks = 0
    return true
  }
  func stop() {
    guard #available(macOS 14.2, *), let block = listener else { return }
    var property = address
    AudioObjectRemovePropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject),
      &property, .main, block)
    listener = nil
  }
  deinit { stop() }
}

final class AppCapture {
  private var active = [String: (tap: AudioObjectID, device: AudioObjectID, processes: [AudioObjectID], name: String, uuid: UUID)]()
  private let watch = CaptureWatch()
  private var missing = Set<String>()
  var changed: Bool {
    guard !active.isEmpty, watch.needsScan() else { return false }
    guard let now = CaptureSource.snapshot() else {
      watch.invalidate()
      return false
    }
    guard #available(macOS 14.2, *) else { return true }
    for (key, item) in active {
      guard let source = now.first(where: { $0.port.uid == key }) else {
        // Allow one health interval for a browser to replace its only helper.
        if !missing.insert(key).inserted { return true }
        watch.invalidate()
        continue
      }
      missing.remove(key)
      if source.processes == item.processes { continue }
      // Keep the aggregate, clock and other routes alive across helper restarts.
      var description = CATapDescription(stereoMixdownOfProcesses: source.processes)
      description.uuid = item.uuid
      description.isPrivate = true
      description.name = "Bridge · " + item.name
      description.muteBehavior = .mutedWhenTapped
      var address = AudioObjectPropertyAddress(mSelector: kAudioTapPropertyDescription,
        mScope: kAudioObjectPropertyScopeGlobal, mElement: 0)
      let status = withUnsafePointer(to: &description) {
        AudioObjectSetPropertyData(item.tap, &address, 0, nil,
          UInt32(MemoryLayout<CATapDescription>.size), $0)
      }
      guard status == noErr else { return true }
      active[key]?.processes = source.processes
    }
    return false
  }
  func close() {
    watch.stop()
    missing.removeAll()
    if #available(macOS 14.2, *) {
      for item in active.values {
        AudioHardwareDestroyAggregateDevice(item.device)
        AudioHardwareDestroyProcessTap(item.tap)
      }
    }
    active.removeAll()
  }
  deinit { close() }

  func prepare(_ sources: [CaptureSource]) -> String? {
    guard !sources.isEmpty else { return nil }
    guard #available(macOS 14.2, *) else { return "App capture requires macOS 14.2" }
    watch.start()
    for source in sources {
      let key = source.port.uid
      guard active[key] == nil else { close(); return "Choose each app only once" }
      let description = CATapDescription(stereoMixdownOfProcesses: source.processes)
      description.isPrivate = true
      description.name = "Bridge · " + source.port.name
      description.muteBehavior = .mutedWhenTapped
      var tap = AudioObjectID(kAudioObjectUnknown)
      let result = AudioHardwareCreateProcessTap(description, &tap)
      guard result == noErr else {
        close()
        return "App capture failed (\(result)) • Check System Audio Recording access"
      }
      let spec: [String: Any] = [
        kAudioAggregateDeviceNameKey: description.name,
        kAudioAggregateDeviceUIDKey: "BridgeCapture-" + UUID().uuidString,
        kAudioAggregateDeviceIsPrivateKey: true,
        kAudioAggregateDeviceTapAutoStartKey: true,
        kAudioAggregateDeviceTapListKey: [[kAudioSubTapUIDKey: description.uuid.uuidString]]
      ]
      var device = AudioObjectID(kAudioObjectUnknown)
      let status = AudioHardwareCreateAggregateDevice(spec as CFDictionary, &device)
      guard status == noErr else {
        AudioHardwareDestroyProcessTap(tap)
        close()
        return "Cannot create app input (\(status))"
      }
      active[key] = (tap, device, source.processes, source.port.name, description.uuid)
    }
    return nil
  }

  func bind(_ ports: inout [AudioPort]) {
    for (key, item) in active {
      let index = bindTap(item.device)
      guard index >= 0 else { continue }
      ports.removeAll { $0.id == index }
      ports.append(AudioPort(id: index, name: item.name, uid: key))
    }
  }
}
