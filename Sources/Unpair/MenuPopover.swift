import AppKit
import SwiftUI
import UnpairCore

// Note: no @State anywhere in this target. In recent SDKs @State is a macro whose plugin
// (SwiftUIMacros) ships only with Xcode, and Unpair must build with the Command Line Tools alone.

/// The menu bar popover: status, devices with a manage switch, and a small footer.
struct MenuPopover: View {
    @ObservedObject var model: AppModel
    let openSettings: (String?) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            Divider().opacity(0.5)
            if model.bluetoothAccess == .allowed {
                deviceList
            } else {
                BluetoothOnboarding(model: model).padding(14)
            }
            if !model.recentDrops.isEmpty {
                Divider().opacity(0.5)
                RecentDrops(model: model)
            }
            if model.mutedByUnpair {
                Divider().opacity(0.5)
                HStack(spacing: 8) {
                    Image(systemName: "speaker.slash").foregroundStyle(.secondary)
                    Text("Unpair muted the Mac").font(.system(size: 12))
                    Spacer()
                    Button("Unmute") { model.unmute() }.controlSize(.small)
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 8)
            }
            Divider().opacity(0.5)
            footer
        }
        .frame(width: 320)
    }

    private var header: some View {
        HStack(spacing: 8) {
            Text("Unpair").font(.headline)
            StatusPill(model: model)
            Spacer()
            IconButton(symbol: "gearshape", help: "Settings") { openSettings(nil) }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
    }

    /// Managed and connected devices are what people act on; the rest (old headphones, cars, other Macs,
    /// Bluetooth LE devices) goes into a collapsed group so the list stays short.
    private var primaryDevices: [DeviceSnapshot] {
        model.devices.filter { model.isManaged($0) || ($0.isConnected && !$0.isLowEnergyOnly) }
            .sorted { model.isManaged($0) && !model.isManaged($1) }
    }

    private var otherDevices: [DeviceSnapshot] {
        let shown = Set(primaryDevices.map(\.address))
        return model.devices.filter { !shown.contains($0.address) }
    }

    private var deviceList: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 2) {
                sectionTitle("DEVICES")
                if model.devices.isEmpty {
                    Text("No paired Bluetooth devices")
                        .font(.callout).foregroundStyle(.secondary)
                        .padding(14)
                } else if primaryDevices.isEmpty {
                    Text("Nothing connected or managed. Turn a device on, or switch one on below.")
                        .font(.callout).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.horizontal, 14).padding(.vertical, 6)
                }
                ForEach(primaryDevices) { device in
                    PopoverDeviceRow(model: model, device: device) { openSettings(device.address) }
                }
                if !otherDevices.isEmpty {
                    Button {
                        model.showOtherDevices.toggle()
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: model.showOtherDevices ? "chevron.down" : "chevron.right")
                                .font(.system(size: 9, weight: .semibold))
                            Text("Other devices (\(otherDevices.count))")
                        }
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 14).padding(.vertical, 4)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(model.showOtherDevices ? "Hide other devices" : "Show \(otherDevices.count) other devices")
                    if model.showOtherDevices {
                        ForEach(otherDevices) { device in
                            PopoverDeviceRow(model: model, device: device) { openSettings(device.address) }
                        }
                    }
                }
            }
            .padding(.bottom, 6)
        }
        // Grow with the content, but never past roughly half a laptop screen: the footer stays visible.
        .frame(maxHeight: 420)
        .fixedSize(horizontal: false, vertical: true)
    }

    private func sectionTitle(_ text: String) -> some View {
        Text(text)
            .font(.caption.weight(.semibold))
            .foregroundStyle(.secondary)
            .accessibilityAddTraits(.isHeader)
            .padding(.horizontal, 14)
            .padding(.top, 8)
            .padding(.bottom, 2)
    }

    private var footer: some View {
        HStack(spacing: 4) {
            if model.isPaused {
                FooterButton(title: "Resume", symbol: "play.circle") { model.resume() }
            } else {
                Menu {
                    PauseMenuItems(model: model)
                } label: {
                    Label("Pause", systemImage: "pause.circle").font(.system(size: 12))
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize()
                .foregroundStyle(.secondary)
                .padding(.horizontal, 7)
            }
            FooterButton(title: "Check now", symbol: "arrow.clockwise") { model.tick() }
            Spacer()
            FooterButton(title: "Quit", symbol: "power") { NSApp.terminate(nil) }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
    }
}

struct StatusPill: View {
    @ObservedObject var model: AppModel

    var body: some View {
        let (text, color): (String, Color) = {
            if model.bluetoothAccess != .allowed { return ("Setup", .orange) }
            if let until = model.config.pausedUntil, until > Date() {
                return ("Paused \(AppModel.untilText(until))", .orange)
            }
            return ("\(model.pairedManagedCount) managed", .green)
        }()
        HStack(spacing: 4) {
            Circle().fill(color).frame(width: 6, height: 6).accessibilityHidden(true)
            Text(text).font(.subheadline).foregroundStyle(.secondary)
        }
        .padding(.horizontal, 7)
        .padding(.vertical, 2)
        .background(Color.primary.opacity(0.06), in: Capsule())
    }
}

struct PopoverDeviceRow: View {
    @ObservedObject var model: AppModel
    let device: DeviceSnapshot
    let edit: () -> Void

    var body: some View {
        let managed = model.isManaged(device)
        HStack(spacing: 10) {
            // A real button (not a tap gesture) so VoiceOver and Full Keyboard Access can open the editor.
            Button(action: edit) {
                HStack(spacing: 10) {
                    Image(systemName: DeviceIcon.symbolName(for: device))
                        .font(.body)
                        .frame(width: 22)
                        .foregroundStyle(.secondary)
                    VStack(alignment: .leading, spacing: 1) {
                        HStack(spacing: 5) {
                            Text(device.name).font(.body).lineLimit(1)
                            if device.isConnected {
                                Image(systemName: "circle.fill")
                                    .font(.system(size: 6))
                                    .foregroundStyle(.green)
                                    .help("Connected")
                            }
                        }
                        Text(subtitle(managed: managed))
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                    Spacer(minLength: 6)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(device.isLowEnergyOnly)
            .accessibilityLabel(accessibilityText(managed: managed))
            .accessibilityHint(device.isLowEnergyOnly ? "" : "Opens the rule for this device")
            Toggle("Manage \(device.name)", isOn: Binding(get: { managed }, set: { model.setManaged(device, $0) }))
                .toggleStyle(.switch)
                .controlSize(.mini)
                .labelsHidden()
                .disabled(device.isLowEnergyOnly)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 5)
        .opacity(device.isLowEnergyOnly ? 0.45 : 1)
        .help(device.isLowEnergyOnly ? DeviceIcon.lowEnergyHelp : "Click to edit the rule for \(device.name)")
    }

    private func subtitle(managed: Bool) -> String {
        if device.isLowEnergyOnly { return "Bluetooth LE, not supported" }
        guard managed else { return device.isConnected ? "Connected, not managed" : "Not managed" }
        if let until = model.pausedUntil(device) { return "Left alone \(AppModel.untilText(until))" }
        return model.managedDevice(for: device).rule.summary(for: device.kind, hasLid: model.hasLid)
    }

    /// Connection state is shown by a green dot; say it in words for VoiceOver.
    private func accessibilityText(managed: Bool) -> String {
        let state = device.isConnected ? "connected" : "not connected"
        return "\(device.name), \(state), \(subtitle(managed: managed))"
    }
}

/// Pause choices, shared by the popover and the settings window.
struct PauseMenuItems: View {
    @ObservedObject var model: AppModel

    var body: some View {
        Button("For 1 Hour") { model.pause(for: 3600) }
        Button("Until Tomorrow Morning") { model.pause(until: AppConfig.next(hour: 8, after: Date())) }
        Button("Until I Resume") { model.pause(until: AppConfig.indefinitely) }
    }
}

/// "Disconnected 4 min ago · Reconnect" for devices a rule just dropped: the undo for a surprise.
struct RecentDrops: View {
    @ObservedObject var model: AppModel

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            ForEach(model.recentDrops.sorted { $0.value.at > $1.value.at }, id: \.key) { address, drop in
                HStack(spacing: 8) {
                    Image(systemName: "bolt.horizontal.circle").foregroundStyle(.secondary)
                    VStack(alignment: .leading, spacing: 0) {
                        Text("Disconnected \(drop.name)").font(.callout).lineLimit(1)
                        Text(drop.at, style: .relative).font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button("Reconnect") { model.reconnectNow(address) }.controlSize(.small)
                }
                .accessibilityElement(children: .combine)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
    }
}

struct BluetoothOnboarding: View {
    @ObservedObject var model: AppModel

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Label("Bluetooth access", systemImage: "lock.shield")
                .font(.headline)
            Text(model.bluetoothAccess == .denied
                 ? "Unpair is not allowed to use Bluetooth. Turn it on for Unpair in Privacy & Security; Unpair picks it up when you come back."
                 : "Unpair needs Bluetooth access to see your paired devices and disconnect the ones you choose. It never turns Bluetooth off.")
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            if model.bluetoothAccess == .denied {
                Button("Open Privacy Settings") { model.openBluetoothPrivacySettings() }
            } else {
                Button {
                    model.requestBluetoothAccess()
                } label: {
                    if model.bluetoothAccess == .requesting {
                        ProgressView().controlSize(.small)
                    } else {
                        Text("Grant Bluetooth Access")
                    }
                }
                .buttonStyle(.borderedProminent)
                .disabled(model.bluetoothAccess == .requesting)
            }
        }
    }
}

struct IconButton: View {
    let symbol: String
    let help: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.body)
                .frame(width: 24, height: 22)
                .contentShape(Rectangle())
        }
        .buttonStyle(PressableStyle())
        .help(help)
        .accessibilityLabel(help)
    }
}

struct FooterButton: View {
    let title: String
    let symbol: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Label(title, systemImage: symbol)
                .font(.callout)
                .padding(.horizontal, 7)
                .padding(.vertical, 4)
                .contentShape(Rectangle())
        }
        .buttonStyle(PressableStyle())
        .foregroundStyle(.secondary)
    }
}

struct PressableStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .background(RoundedRectangle(cornerRadius: 5).fill(configuration.isPressed ? Color.primary.opacity(0.12) : .clear))
    }
}

enum DeviceIcon {
    static let lowEnergyHelp = "This looks like a Bluetooth Low Energy device. Disconnecting those is unreliable, so Unpair leaves it alone."

    static func symbolName(for device: DeviceSnapshot) -> String {
        let n = device.name.lowercased()
        if device.isLowEnergyOnly { return "dot.radiowaves.left.and.right" }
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
}
