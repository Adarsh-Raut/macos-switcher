import AppKit

let app = NSApplication.shared

if CommandLine.arguments.contains("--list") {
    // Debug: print the windows Option-Tab would show, then exit.
    let controller = SwitchController()
    if CommandLine.arguments.contains("--all-spaces") { WindowStore.shared.setAllSpaces(true) }
    controller.startTracking()
    controller.debugPrint()
    exit(0)
}

let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.accessory)
app.run()
