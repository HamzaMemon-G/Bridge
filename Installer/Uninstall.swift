import AppKit

struct Component {
    let path: String
    let id: String
}
let mixer = Component(path: "/Applications/Bridge.app", id: "local.audio.BridgeTwo")
let devices = ["Main", "Aux", "Mix", "Voice", "Extra", "Stream"].map {
    Component(path: "/Library/Audio/Plug-Ins/HAL/Bridge2\($0).driver", id: "local.bridge2.\($0)")
}

func quote(_ value: String) -> String {
    "'" + value.replacingOccurrences(of: "'", with: "'\\''") + "'"
}

// Only compiled-in paths and IDs reach the administrator shell. Check the
// entire selection before changing anything, then recheck each deletion.
func plan(_ selection: [Component], receipts: [String]) -> String {
    let checks = selection.map { "check \(quote($0.path)) \(quote($0.id))" }
    var lines = [#"""
    set -eu
    refuse() { echo "Cannot verify $1. Check the installation before retrying." >&2; exit 1; }
    check() {
        parent=$1
        while [ "$parent" != / ]; do
            [ ! -L "$parent" ] || refuse "$parent"
            parent=${parent%/*}
            [ -n "$parent" ] || parent=/
        done
        info="$1/Contents/Info.plist"
        [ -d "$1" ] && [ ! -L "$1/Contents" ] && [ ! -L "$info" ] &&
          [ "$(/usr/bin/plutil -extract CFBundleIdentifier raw "$info")" = "$2" ] || refuse "$1"
    }
    """#] + checks
    for (item, check) in zip(selection, checks) {
        lines += [check, "/bin/rm -r \(quote(item.path))"]
    }
    for id in receipts {
        lines.append("if /usr/sbin/pkgutil --pkg-info \(quote(id)) >/dev/null 2>&1; then /usr/sbin/pkgutil --forget \(quote(id)); fi")
    }
    return lines.joined(separator: "\n")
}

func shellSource(_ commands: String) -> String {
    let escaped = commands.replacingOccurrences(of: "\\", with: "\\\\")
        .replacingOccurrences(of: "\"", with: "\\\"")
    return "do shell script \"\(escaped)\""
}

func authorization(_ commands: String) -> NSAppleScript {
    NSAppleScript(source: shellSource(commands) + " with administrator privileges")!
}

// Derive both the paths and receipts from the same confirmed selection.
func confirmedPlan(_ selection: [Component], confirmation: String) -> String? {
    guard !selection.isEmpty else { return nil }
    let removingDrivers = selection.contains { $0.id != mixer.id }
    guard !removingDrivers || confirmation == "REMOVE" else { return nil }
    var receipts = selection.contains { $0.id == mixer.id } ? ["local.audio.BridgeTwo.mixer"] : []
    if removingDrivers && devices.allSatisfy({ item in
        selection.contains { $0.id == item.id } || (try? FileManager.default.attributesOfItem(atPath: item.path)) == nil
    }) { receipts.append("local.bridge2.devices") }
    return plan(selection, receipts: receipts)
}

#if TEST_REMOVAL
// Run only inside a private temporary directory. Never request authorization.
let fs = FileManager.default
let physical = realpath(fs.temporaryDirectory.path, nil)!
let root = URL(fileURLWithPath: String(cString: physical)).appendingPathComponent(UUID().uuidString)
free(physical)
try fs.createDirectory(at: root, withIntermediateDirectories: false)
func exercise() throws {
    defer { try? fs.removeItem(at: root) }
    let mixerPlan = confirmedPlan([mixer], confirmation: "")!
    precondition(!mixerPlan.contains("/HAL/") && !mixerPlan.contains("local.bridge2.devices"))
    precondition(confirmedPlan([], confirmation: "REMOVE") == nil)
    for selection in [devices, [mixer] + devices, [devices[0]]] {
        for input in ["", "remove", "REMOVE "] {
            precondition(confirmedPlan(selection, confirmation: input) == nil)
        }
    }
    let driverPlan = confirmedPlan(devices, confirmation: "REMOVE")!
    precondition(driverPlan.contains("local.bridge2.devices") && !driverPlan.contains(mixer.path))
    precondition(confirmedPlan([mixer] + devices, confirmation: "REMOVE")!.contains(mixer.path))
    print("PASS • explicit driver confirmation and mixer-only receipt isolation")
    let items = ([mixer] + devices).map { Component(path: root.path + $0.path, id: $0.id) }
    func create(_ item: Component, _ id: String) throws {
        try fs.createDirectory(atPath: item.path + "/Contents", withIntermediateDirectories: true)
        try PropertyListSerialization.data(fromPropertyList: ["CFBundleIdentifier": id], format: .binary, options: 0)
            .write(to: URL(fileURLWithPath: item.path + "/Contents/Info.plist"))
    }
    func run(_ selected: [Component]) throws -> Bool {
        precondition(selected.allSatisfy { $0.path.hasPrefix(root.path + "/") })
        let source = shellSource(plan(selected, receipts: []))
        var error: NSDictionary?
        NSAppleScript(source: source)!.executeAndReturnError(&error)
        return error == nil
    }
    let legacy = Component(path: root.path + "/Library/Audio/Plug-Ins/HAL/BridgeMic.driver", id: "legacy")
    for item in items + [legacy] { try create(item, item.id) }
    let last = items.last!
    try create(last, "other")
    let wrong = try run(items)
    precondition(!wrong && items.allSatisfy { fs.fileExists(atPath: $0.path) })
    try fs.removeItem(atPath: last.path)
    try fs.createSymbolicLink(atPath: last.path, withDestinationPath: legacy.path)
    let link = try run(items)
    precondition(!link && fs.fileExists(atPath: items[0].path))
    try fs.removeItem(atPath: last.path)
    let appOnly = try run([items[0]])
    precondition(appOnly && !fs.fileExists(atPath: items[0].path) && fs.fileExists(atPath: items[1].path))
    let driversOnly = try run(Array(items.dropFirst().dropLast()))
    precondition(driversOnly && fs.fileExists(atPath: legacy.path))
    for item in items { try create(item, item.id) }
    let full = try run(items)
    precondition(full && items.allSatisfy { !fs.fileExists(atPath: $0.path) })
    // Replay the actual installer bundles in a separate directory. No HAL,
    // receipt database, administrator privileges or host paths are used.
    if CommandLine.arguments.count == 2 {
        let expanded = URL(fileURLWithPath: CommandLine.arguments[1])
        func stage(_ item: Component) throws {
            let component = item.id == mixer.id ? "Mixer.pkg" : "Devices.pkg"
            let destination = URL(fileURLWithPath: item.path)
            let source = expanded.appendingPathComponent(component + "/Payload")
                .appendingPathComponent(destination.lastPathComponent)
            try fs.copyItem(at: source, to: destination)
        }
        func exists(_ item: Component) -> Bool { fs.fileExists(atPath: item.path) }
        for item in items { try stage(item) }
        let removedMixer = try run([items[0]])
        precondition(removedMixer && !exists(items[0]) && items.dropFirst().allSatisfy(exists))
        try stage(items[0])
        let removedDevices = try run(Array(items.dropFirst()))
        precondition(removedDevices && exists(items[0]) && !items.dropFirst().contains(where: exists))
        for item in items.dropFirst() { try stage(item) }
        let removedAll = try run(items)
        precondition(removedAll && !items.contains(where: exists) && exists(legacy))
        print("PASS • extracted mixer and six drivers, selective removal, restaging and complete removal")
    }
    var error: NSDictionary?
    precondition(authorization(plan([mixer] + devices, receipts: ["local.audio.BridgeTwo.mixer", "local.bridge2.devices"])).compileAndReturnError(&error))
    print("PASS • app, partial devices, full removal, mismatched IDs, symlinks and authorization syntax")
}
try exercise()
#else
func alert(_ title: String, _ text: String, _ buttons: [String] = ["OK"]) -> Int {
    let dialog = NSAlert()
    dialog.messageText = title
    dialog.informativeText = text
    for label in buttons { dialog.addButton(withTitle: label) }
    return dialog.runModal().rawValue - NSApplication.ModalResponse.alertFirstButtonReturn.rawValue
}
func uninstall() {
    let installed = ([mixer] + devices).filter {
        FileManager.default.fileExists(atPath: $0.path) &&
        NSDictionary(contentsOfFile: $0.path + "/Contents/Info.plist")?["CFBundleIdentifier"] as? String == $0.id
    }
    let drivers = installed.filter { $0.id != mixer.id }
    let hasMixer = installed.contains { $0.id == mixer.id }
    guard !installed.isEmpty else {
        _ = alert("No matching installation found", "Only the current Bridge in Applications and its six virtual drivers are eligible. Earlier versions and copies elsewhere are left alone.")
        return
    }
    let dialog = NSAlert()
    dialog.messageText = "Uninstall Bridge"
    dialog.informativeText = "Choose what to remove for all users. Your settings and legacy devices will stay on this Mac. Switch apps to other audio devices before removing drivers."
    let app = NSButton(checkboxWithTitle: "Bridge in Applications", target: nil, action: nil)
    app.isEnabled = hasMixer
    app.state = hasMixer ? .on : .off
    let audio = NSButton(checkboxWithTitle: "Virtual audio drivers (\(drivers.count) found) · restart required", target: nil, action: nil)
    audio.state = .off
    audio.isEnabled = !drivers.isEmpty
    let stack = NSStackView(views: [app, audio])
    stack.orientation = .vertical
    stack.alignment = .leading
    stack.frame.size = stack.fittingSize
    dialog.accessoryView = stack
    dialog.addButton(withTitle: "Review")
    dialog.addButton(withTitle: "Cancel")
    guard dialog.runModal() == .alertFirstButtonReturn else { return }
    let removeAudio = audio.state == .on
    let selected = (app.state == .on ? [mixer] : []) + (removeAudio ? drivers : [])
    guard !selected.isEmpty else {
        _ = alert("Nothing selected", "No changes were made.")
        return
    }
    let paths = selected.map(\.path).joined(separator: "\n")
    let review = NSAlert()
    review.alertStyle = .warning
    review.messageText = removeAudio ? "Remove virtual drivers for all users?" : "Remove only the Bridge mixer?"
    review.informativeText = paths + (removeAudio
        ? "\n\nThese devices will stop working for all apps. A restart is required. Type REMOVE to confirm."
        : "\n\nAll audio drivers and settings will stay on this Mac.")
    let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 280, height: 24))
    if removeAudio {
        field.placeholderString = "REMOVE"
        review.accessoryView = field
        review.window.initialFirstResponder = field
    }
    review.addButton(withTitle: "Cancel")
    review.addButton(withTitle: removeAudio ? (selected.count > drivers.count ? "Remove Mixer and Drivers" : "Remove Drivers") : "Remove Mixer")
    guard review.runModal() == .alertSecondButtonReturn else { return }
    guard let commands = confirmedPlan(selected, confirmation: field.stringValue) else {
        _ = alert("Driver removal cancelled", "Confirmation did not match REMOVE. No changes were made.")
        return
    }
    guard NSRunningApplication.runningApplications(withBundleIdentifier: mixer.id).isEmpty else {
        _ = alert("Quit Bridge first", "Stop the mixer, quit Bridge and run the uninstaller again.")
        return
    }
    var error: NSDictionary?
    authorization(commands).executeAndReturnError(&error)
    if let error {
        if error[NSAppleScript.errorNumber] as? Int != -128 {
            _ = alert("Removal incomplete", (error[NSAppleScript.errorMessage] as? String ?? "Review the remaining items.") + (removeAudio ? "\nRestart if any drivers were removed." : ""))
        }
        return
    }
    _ = alert("Removal complete", removeAudio ? "Restart your Mac to unload the virtual audio drivers." : "Your audio devices are unchanged.")
}
let application = NSApplication.shared
application.setActivationPolicy(.regular)
application.activate(ignoringOtherApps: true)
uninstall()
#endif
