import AppKit
import SwiftUI
import UnpairCore

/// `Unpair --snapshot <dir>` launches normally, then writes PNG renders of the menu bar popover and the
/// rule editor panes plus a short text report into <dir>, and quits. Used for verification and README images
/// on machines where the shell has no Screen Recording permission (an app may always render its own views).
@MainActor
enum DebugSnapshot {
    static func run(into dir: URL, delegate: AppDelegate) {
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let model = delegate.model
        var report: [String] = []
        let statusWindows = NSApp.windows.filter { $0.className.contains("StatusBar") }
        report.append("statusBarWindows=\(statusWindows.count)")
        for w in statusWindows where w.screen != nil {
            report.append("  \(w.className) frame=\(NSStringFromRect(w.frame)) visible=\(w.isVisible) screen=\(w.screen?.localizedName ?? "nil")")
        }
        report.append("bluetoothAccess=\(model.bluetoothAccess) hasLid=\(model.hasLid) inApplications=\(model.isInApplicationsFolder) loginItem=\(model.loginItemStatus.rawValue)")
        report.append("devices:")
        for d in model.devices {
            report.append("  \(d.name) kind=\(d.kind.rawValue) ble=\(d.isLowEnergyOnly) connected=\(d.isConnected) managed=\(model.isManaged(d))")
        }
        try? report.joined(separator: "\n").appending("\n").write(to: dir.appendingPathComponent("status.txt"), atomically: true, encoding: .utf8)

        // The popover, rendered offscreen with the same view the MenuBarExtra shows.
        let popover = NSHostingView(rootView: MenuPopover(model: model, openSettings: { _ in })
            .background(Color(nsColor: .windowBackgroundColor)))
        popover.frame = NSRect(origin: .zero, size: popover.fittingSize)
        let holder = NSWindow(contentRect: popover.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        holder.contentView = popover
        popover.layoutSubtreeIfNeeded()
        write(render(popover), to: dir.appendingPathComponent("menubar-popover.png"))

        var panes: [(String, SettingsPane)] = [("settings-general", .general), ("settings-activity", .activity)]
        if let hero = model.devices.first(where: { $0.kind == .audio && $0.isConnected })
            ?? model.devices.first(where: { $0.kind == .audio }) ?? model.devices.first {
            panes.insert(("settings-device", .device(hero.address)), at: 0)
        }
        if let input = model.devices.first(where: { $0.kind == .input && !$0.isLowEnergyOnly }) {
            panes.append(("settings-input-device", .device(input.address)))
        }
        if let ble = model.devices.first(where: { $0.isLowEnergyOnly }) {
            panes.append(("settings-ble-device", .device(ble.address)))
        }
        delegate.showSettings(device: nil)
        renderPanes(panes, delegate: delegate, dir: dir) {
            // Second count after several seconds and checks: the number of status windows must not grow.
            let later = NSApp.windows.filter { $0.className.contains("StatusBar") }.count
            let line = "statusBarWindowsAtEnd=\(later) onScreen=\(NSApp.windows.filter { $0.className.contains("StatusBar") && $0.screen != nil }.count)\n"
            if let h = try? FileHandle(forWritingTo: dir.appendingPathComponent("status.txt")) {
                h.seekToEndOfFile()
                h.write(Data(line.utf8))
                try? h.close()
            }
            NSApp.terminate(nil)
        }
    }

    private static func renderPanes(_ panes: [(String, SettingsPane)], delegate: AppDelegate, dir: URL, done: @escaping () -> Void) {
        guard let (name, pane) = panes.first else { return done() }
        delegate.selectPane(pane)
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) {
            if let view = delegate.settingsWindowFrameView {
                write(render(view), to: dir.appendingPathComponent("\(name).png"))
            }
            renderPanes(Array(panes.dropFirst()), delegate: delegate, dir: dir, done: done)
        }
    }

    private static func render(_ view: NSView) -> NSBitmapImageRep? {
        let bounds = view.bounds
        guard bounds.width > 0, bounds.height > 0,
              let rep = view.bitmapImageRepForCachingDisplay(in: bounds) else { return nil }
        view.cacheDisplay(in: bounds, to: rep)
        return rep
    }

    private static func write(_ rep: NSBitmapImageRep?, to url: URL) {
        guard let data = rep?.representation(using: .png, properties: [:]) else { return }
        try? data.write(to: url)
    }
}
