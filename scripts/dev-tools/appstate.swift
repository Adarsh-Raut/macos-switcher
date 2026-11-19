import AppKit
for name in CommandLine.arguments.dropFirst() {
    let apps = NSWorkspace.shared.runningApplications.filter { $0.localizedName == name }
    print("\(name): running=\(!apps.isEmpty) hidden=\(apps.first?.isHidden ?? false)")
}
