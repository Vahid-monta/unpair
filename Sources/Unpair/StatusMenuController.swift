import AppKit
import Combine
import UnpairCore

/// The menu bar item and its menu. The menu is rebuilt each time it opens so it is always current.
@MainActor
final class StatusMenuController: NSObject, NSMenuDelegate {
    private let model: AppModel
    private let openSettings: (String?) -> Void
    let statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
    private var cancellables: Set<AnyCancellable> = []

    init(model: AppModel, openSettings: @escaping (String?) -> Void) {
        self.model = model
        self.openSettings = openSettings
        super.init()
        statusItem.button?.toolTip = "Unpair"
        let menu = NSMenu()
        menu.delegate = self
        menu.autoenablesItems = false
        statusItem.menu = menu
        updateIcon()
        model.$config.receive(on: RunLoop.main).sink { [weak self] _ in self?.updateIcon() }.store(in: &cancellables)
    }

    private func updateIcon() {
        let paused = model.config.pausedUntil.map { $0 > Date() } ?? false
        let name = paused ? "pause.circle" : "headphones"
        let image = NSImage(systemSymbolName: name, accessibilityDescription: paused ? "Unpair (paused)" : "Unpair")
        image?.isTemplate = true
        statusItem.button?.image = image
    }

    /// A freshly populated copy of the menu (used by --snapshot).
    func buildMenu() -> NSMenu {
        let menu = NSMenu()
        menu.autoenablesItems = false
        menuNeedsUpdate(menu)
        return menu
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        model.refreshDevices()
        menu.removeAllItems()

        let header = NSMenuItem(title: "", action: nil, keyEquivalent: "")
        header.attributedTitle = headerTitle()
        header.isEnabled = false
        menu.addItem(header)
        menu.addItem(.separator())

        let section = NSMenuItem(title: "", action: nil, keyEquivalent: "")
        section.attributedTitle = NSAttributedString(string: "DEVICES", attributes: [
            .font: NSFont.systemFont(ofSize: 10, weight: .semibold), .foregroundColor: NSColor.secondaryLabelColor,
        ])
        section.isEnabled = false
        menu.addItem(section)
        if model.devices.isEmpty {
            let empty = NSMenuItem(title: "No paired Bluetooth devices", action: nil, keyEquivalent: "")
            empty.isEnabled = false
            menu.addItem(empty)
        }
        for device in model.devices {
            menu.addItem(deviceItem(device))
        }

        menu.addItem(.separator())
        if model.isPaused {
            menu.addItem(item("Resume", #selector(resume), symbol: "play.circle"))
        } else {
            menu.addItem(item("Pause for 1 Hour", #selector(pauseHour), symbol: "pause.circle"))
        }
        menu.addItem(item("Check Now", #selector(checkNow), symbol: "arrow.clockwise"))
        menu.addItem(.separator())
        let settings = item("Settings…", #selector(showSettings), symbol: "gearshape")
        settings.keyEquivalent = ","
        menu.addItem(settings)
        menu.addItem(item("Quit Unpair", #selector(quit), symbol: nil, key: "q"))
    }

    private func headerTitle() -> NSAttributedString {
        let s = NSMutableAttributedString(string: "Unpair", attributes: [.font: NSFont.systemFont(ofSize: 13, weight: .semibold)])
        let status: String
        if let until = model.config.pausedUntil, until > Date() {
            status = "  Paused until \(AppModel.timeFormatter.string(from: until))"
        } else {
            status = "  \(model.managedCount) managed"
        }
        s.append(NSAttributedString(string: status, attributes: [
            .font: NSFont.systemFont(ofSize: 12), .foregroundColor: NSColor.secondaryLabelColor,
        ]))
        return s
    }

    private func deviceItem(_ device: DeviceSnapshot) -> NSMenuItem {
        let mi = NSMenuItem(title: device.name, action: #selector(toggleManaged(_:)), keyEquivalent: "")
        mi.target = self
        mi.representedObject = device.address
        mi.state = model.isManaged(device) ? .on : .off
        mi.image = DeviceIcon.image(for: device)
        let title = NSMutableAttributedString(string: device.name, attributes: [.font: NSFont.menuFont(ofSize: 0)])
        title.append(NSAttributedString(string: device.isConnected ? "  Connected" : "  Not connected", attributes: [
            .font: NSFont.systemFont(ofSize: 11),
            .foregroundColor: device.isConnected ? NSColor.systemGreen : NSColor.tertiaryLabelColor,
        ]))
        mi.attributedTitle = title
        mi.toolTip = "Click to \(model.isManaged(device) ? "stop managing" : "manage") \(device.name)"

        let sub = NSMenu()
        let manage = NSMenuItem(title: "Manage", action: #selector(toggleManaged(_:)), keyEquivalent: "")
        manage.target = self
        manage.representedObject = device.address
        manage.state = mi.state
        sub.addItem(manage)
        let disconnect = NSMenuItem(title: "Disconnect Now", action: #selector(disconnectNow(_:)), keyEquivalent: "")
        disconnect.target = self
        disconnect.representedObject = device.address
        disconnect.isEnabled = device.isConnected
        sub.autoenablesItems = false
        sub.addItem(disconnect)
        sub.addItem(.separator())
        let edit = NSMenuItem(title: "Edit Rule…", action: #selector(editRule(_:)), keyEquivalent: "")
        edit.target = self
        edit.representedObject = device.address
        sub.addItem(edit)
        mi.submenu = sub
        return mi
    }

    private func item(_ title: String, _ action: Selector, symbol: String?, key: String = "") -> NSMenuItem {
        let mi = NSMenuItem(title: title, action: action, keyEquivalent: key)
        mi.target = self
        if let symbol { mi.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil) }
        return mi
    }

    private func device(from sender: NSMenuItem) -> DeviceSnapshot? {
        guard let address = sender.representedObject as? String else { return nil }
        return model.devices.first { $0.address == address }
    }

    @objc private func toggleManaged(_ sender: NSMenuItem) {
        guard let d = device(from: sender) else { return }
        model.setManaged(d, !model.isManaged(d))
    }

    @objc private func disconnectNow(_ sender: NSMenuItem) {
        guard let d = device(from: sender) else { return }
        model.disconnectNow(d)
    }

    @objc private func editRule(_ sender: NSMenuItem) {
        openSettings(sender.representedObject as? String)
    }

    @objc private func pauseHour() { model.pause(for: 3600) }
    @objc private func resume() { model.resume() }
    @objc private func checkNow() { model.tick() }
    @objc private func showSettings() { openSettings(nil) }
    @objc private func quit() { NSApp.terminate(nil) }
}

enum DeviceIcon {
    static func symbolName(for device: DeviceSnapshot) -> String {
        let n = device.name.lowercased()
        switch device.kind {
        case .audio:
            if n.contains("airpods") { return "airpodspro" }
            if n.contains("speaker") || n.contains("boom") { return "hifispeaker" }
            if n.contains("mic") { return "mic" }
            return "headphones"
        case .input:
            if n.contains("keyboard") { return "keyboard" }
            if n.contains("trackpad") { return "rectangle.and.hand.point.up.left" }
            if n.contains("controller") || n.contains("dualsense") || n.contains("gamepad") { return "gamecontroller" }
            return "computermouse"
        case .other:
            return "dot.radiowaves.left.and.right"
        }
    }

    static func image(for device: DeviceSnapshot) -> NSImage? {
        NSImage(systemSymbolName: symbolName(for: device), accessibilityDescription: device.kind.displayName)
            ?? NSImage(systemSymbolName: "dot.radiowaves.left.and.right", accessibilityDescription: nil)
    }
}
