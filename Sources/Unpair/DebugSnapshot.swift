import AppKit
import UnpairCore

/// `Unpair --snapshot <dir>` launches normally, then writes a text dump of the menu and PNG renders of the
/// menu bar button and the Settings panes into <dir>, and quits. Used for verification and README images
/// on machines where the shell has no Screen Recording permission (an app may always render its own views).
@MainActor
enum DebugSnapshot {
    static func run(into dir: URL, delegate: AppDelegate, statusMenu: StatusMenuController) {
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        var report: [String] = []
        let item = statusMenu.statusItem
        report.append("statusItem.isVisible=\(item.isVisible)")
        if let button = item.button {
            report.append("statusItem.button.image=\(button.image?.accessibilityDescription ?? "nil")")
            if let w = button.window {
                report.append("statusItem.window.frame=\(NSStringFromRect(w.frame)) onScreen=\(w.isVisible) screen=\(w.screen?.localizedName ?? "nil")")
            }
            write(render(button, scale: 4, background: NSColor(white: 0.18, alpha: 1)), to: dir.appendingPathComponent("menubar-button.png"))
        }
        let menu = statusMenu.buildMenu()
        report.append("menu:")
        for mi in menu.items { report.append(dump(mi, indent: "  ")) }
        try? report.joined(separator: "\n").appending("\n").write(to: dir.appendingPathComponent("status.txt"), atomically: true, encoding: .utf8)

        let model = delegate.model
        var panes: [(String, SettingsPane)] = [("settings-general", .general), ("settings-activity", .activity)]
        if let hero = model.devices.first(where: { $0.name.contains("WH-1000XM3") }) ?? model.devices.first {
            panes.insert(("settings-device", .device(hero.address)), at: 0)
        }
        if let input = model.devices.first(where: { $0.kind == .input }) {
            panes.append(("settings-input-device", .device(input.address)))
        }
        delegate.showSettings(device: nil)
        renderPanes(panes, delegate: delegate, dir: dir) {
            NSApp.terminate(nil)
        }
    }

    private static func renderPanes(_ panes: [(String, SettingsPane)], delegate: AppDelegate, dir: URL, done: @escaping () -> Void) {
        guard let (name, pane) = panes.first else { return done() }
        delegate.selectPane(pane)
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) {
            if let view = delegate.settingsWindowFrameView {
                write(render(view, scale: 2, background: nil), to: dir.appendingPathComponent("\(name).png"))
            }
            renderPanes(Array(panes.dropFirst()), delegate: delegate, dir: dir, done: done)
        }
    }

    private static func dump(_ mi: NSMenuItem, indent: String) -> String {
        if mi.isSeparatorItem { return "\(indent)---" }
        let title = mi.attributedTitle?.string ?? mi.title
        var line = "\(indent)\(mi.state == .on ? "[x] " : "")\(title)\(mi.isEnabled ? "" : " (disabled)")"
        if let sub = mi.submenu {
            line += "\n" + sub.items.map { dump($0, indent: indent + "    ") }.joined(separator: "\n")
        }
        return line
    }

    private static func render(_ view: NSView, scale: CGFloat, background: NSColor?) -> NSBitmapImageRep? {
        let bounds = view.bounds
        guard bounds.width > 0, bounds.height > 0,
              let rep = view.bitmapImageRepForCachingDisplay(in: bounds) else { return nil }
        view.cacheDisplay(in: bounds, to: rep)
        guard background != nil || scale != 2 else { return rep }
        // Upscale small views (the menu bar button) for readability, on an opaque background.
        let size = NSSize(width: bounds.width * scale, height: bounds.height * scale)
        guard let out = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size.width), pixelsHigh: Int(size.height),
                                         bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                         colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0) else { return rep }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: out)
        (background ?? .clear).setFill()
        NSRect(origin: .zero, size: size).fill()
        rep.draw(in: NSRect(origin: .zero, size: size))
        NSGraphicsContext.restoreGraphicsState()
        return out
    }

    private static func write(_ rep: NSBitmapImageRep?, to url: URL) {
        guard let data = rep?.representation(using: .png, properties: [:]) else { return }
        try? data.write(to: url)
    }
}
