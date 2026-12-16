import AppKit
import SwiftUI
import UnpairCore
import UserNotifications

/// Entry point: `--status` prints what Unpair sees and exits; otherwise the menu bar app starts.
@main
enum Main {
    static func main() {
        if CommandLine.arguments.contains("--status") {
            MainActor.assumeIsolated { printStatus() }
            exit(0)
        }
        UnpairApp.main()
    }
}

struct UnpairApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate

    var body: some Scene {
        MenuBarExtra {
            MenuPopover(model: appDelegate.model, openSettings: { appDelegate.showSettings(device: $0) })
        } label: {
            MenuBarLabel(state: appDelegate.model.icon)
        }
        .menuBarExtraStyle(.window)
    }
}

struct MenuBarLabel: View {
    @ObservedObject var state: MenuBarIconState

    var body: some View {
        Image(systemName: state.paused ? "pause.circle" : "headphones")
            .accessibilityLabel(state.paused ? "Unpair (paused)" : "Unpair")
    }
}

/// Owns the model and the AppKit rule-editing window (deliberately not a SwiftUI `Settings` scene,
/// which a MenuBarExtra-only app cannot open reliably).
@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate, UNUserNotificationCenterDelegate {
    let model = AppModel()
    private var settingsWindow: NSWindow?
    private let selection = SettingsSelection()

    func applicationDidFinishLaunching(_ notification: Notification) {
        UNUserNotificationCenter.current().delegate = self
        Notifier.registerCategory()
        model.start()
        let args = CommandLine.arguments
        if args.contains("--settings") { showSettings(device: nil) }
        if let i = args.firstIndex(of: "--snapshot"), i + 1 < args.count {
            let dir = URL(fileURLWithPath: args[i + 1])
            // Verification mode: press the onboarding button programmatically.
            if model.bluetoothAccess == .notDetermined { model.requestBluetoothAccess() }
            waitForAccess(deadline: Date().addingTimeInterval(30)) {
                DebugSnapshot.run(into: dir, delegate: self)
            }
        }
    }

    /// Show the banner even while Unpair's own window is in front.
    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification,
                                            withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void) {
        completionHandler([.banner])
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse,
                                            withCompletionHandler completionHandler: @escaping () -> Void) {
        let action = response.actionIdentifier
        let address = response.notification.request.content.userInfo["address"] as? String
        DispatchQueue.main.async {
            MainActor.assumeIsolated {
                switch action {
                case Notifier.reconnectAction: if let address { self.model.reconnectNow(address) }
                case Notifier.pauseAction: self.model.pause(for: 3600)
                default: self.showSettings(device: address)
                }
            }
            completionHandler()
        }
    }

    /// Snapshot mode: wait while the Bluetooth permission prompt is open (at most until `deadline`).
    private func waitForAccess(deadline: Date, then: @escaping () -> Void) {
        if model.bluetoothAccess != .requesting || Date() > deadline {
            DispatchQueue.main.asyncAfter(deadline: .now() + 2, execute: then)
            return
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { self.waitForAccess(deadline: deadline, then: then) }
    }

    func showSettings(device address: String?) {
        // Close the menu bar popover first.
        NSApp.windows.filter { $0.className.contains("MenuBarExtra") }.forEach { $0.orderOut(nil) }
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
        model.refreshLoginItem()
        NSApp.activate(ignoringOtherApps: true)
        settingsWindow?.makeKeyAndOrderFront(nil)
    }

    func selectPane(_ pane: SettingsPane) {
        selection.pane = pane
    }

    var settingsWindowFrameView: NSView? {
        settingsWindow?.contentView?.superview ?? settingsWindow?.contentView
    }
}

/// `Unpair --status` prints devices and signals as seen by the app. Handy for debugging.
@MainActor
func printStatus() {
    let devices = BluetoothService().pairedDevices()
    let provider = SignalProvider()
    let s = provider.current(devices: devices)
    let config = ConfigStore(directory: ConfigStore.defaultDirectory).loadConfig()
    print("Signals: idle=\(Int(s.userIdleSeconds))s fallbackAudio=\(s.audioPlaying) lidClosed=\(s.lidClosed) hasLid=\(provider.hasLid()) screenLocked=\(s.screenLocked) minuteOfDay=\(s.minuteOfDay)")
    print("Paired devices (\(devices.count)):")
    for d in devices {
        let managed = config.device(d.address)?.managed == true ? "managed" : "-"
        let kind = (d.isLowEnergyOnly ? "ble" : d.kind.rawValue).padding(toLength: 5, withPad: " ", startingAt: 0)
        let audio = s.deviceAudioRunning[d.address].map { $0 ? " audio-running" : " audio-idle" } ?? ""
        print("  \(d.address)  \(kind)  \(d.isConnected ? "connected    " : "not connected")  \(managed)  \(d.name)\(audio)")
    }
}
