import AppKit
import SwiftUI
import UnpairCore

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate {
    let model = AppModel()
    private var statusMenu: StatusMenuController?
    private var settingsWindow: NSWindow?
    private let selection = SettingsSelection()

    func applicationDidFinishLaunching(_ notification: Notification) {
        statusMenu = StatusMenuController(model: model) { [weak self] address in
            self?.showSettings(device: address)
        }
        model.start()
        let args = CommandLine.arguments
        if args.contains("--settings") { showSettings(device: nil) }
        if let i = args.firstIndex(of: "--snapshot"), i + 1 < args.count, let statusMenu {
            let dir = URL(fileURLWithPath: args[i + 1])
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
                DebugSnapshot.run(into: dir, delegate: self, statusMenu: statusMenu)
            }
        }
    }

    func selectPane(_ pane: SettingsPane) {
        selection.pane = pane
    }

    var settingsWindowFrameView: NSView? {
        settingsWindow?.contentView?.superview ?? settingsWindow?.contentView
    }

    func showSettings(device address: String?) {
        if let address { selection.pane = .device(address) }
        if settingsWindow == nil {
            let host = NSHostingController(rootView: SettingsView(model: model, selection: selection))
            let window = NSWindow(contentViewController: host)
            window.title = "Unpair"
            window.styleMask = [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView]
            window.toolbarStyle = .unified
            window.setContentSize(NSSize(width: 800, height: 660))
            window.isReleasedWhenClosed = false
            window.delegate = self
            window.center()
            settingsWindow = window
        }
        NSApp.activate(ignoringOtherApps: true)
        settingsWindow?.makeKeyAndOrderFront(nil)
    }
}

/// `Unpair --status` prints devices and signals as seen by the app, then exits. Handy for debugging.
@MainActor
func printStatus() {
    let devices = BluetoothService().pairedDevices()
    let s = SignalProvider().current()
    let config = ConfigStore(directory: ConfigStore.defaultDirectory).loadConfig()
    print("Signals: idle=\(Int(s.userIdleSeconds))s audioPlaying=\(s.audioPlaying) lidClosed=\(s.lidClosed) screenLocked=\(s.screenLocked) minuteOfDay=\(s.minuteOfDay)")
    print("Paired devices (\(devices.count)):")
    for d in devices {
        let managed = config.device(d.address)?.managed == true ? "managed" : "-"
        let kind = d.kind.rawValue.padding(toLength: 5, withPad: " ", startingAt: 0)
        print("  \(d.address)  \(kind)  \(d.isConnected ? "connected    " : "not connected")  \(managed)  \(d.name)")
    }
}

if CommandLine.arguments.contains("--status") {
    MainActor.assumeIsolated { printStatus() }
    exit(0)
}

let app = NSApplication.shared
app.setActivationPolicy(.accessory)
let delegate = MainActor.assumeIsolated { AppDelegate() }
app.delegate = delegate
app.run()
