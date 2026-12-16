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
            Divider().opacity(0.5)
            footer
        }
        .frame(width: 320)
    }

    private var header: some View {
        HStack(spacing: 8) {
            Text("Unpair").font(.system(size: 13, weight: .semibold))
            StatusPill(model: model)
            Spacer()
            IconButton(symbol: "gearshape", help: "Settings") { openSettings(nil) }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
    }

    private var deviceList: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text("DEVICES")
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(.secondary)
                .padding(.horizontal, 14)
                .padding(.top, 8)
                .padding(.bottom, 2)
            if model.devices.isEmpty {
                Text("No paired Bluetooth devices")
                    .font(.callout).foregroundStyle(.secondary)
                    .padding(14)
            }
            ForEach(model.devices) { device in
                PopoverDeviceRow(model: model, device: device) { openSettings(device.address) }
            }
        }
        .padding(.bottom, 6)
    }

    private var footer: some View {
        HStack(spacing: 4) {
            if model.isPaused {
                FooterButton(title: "Resume", symbol: "play.circle") { model.resume() }
            } else {
                FooterButton(title: "Pause 1 h", symbol: "pause.circle") { model.pause(for: 3600) }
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
                return ("Paused until \(AppModel.timeFormatter.string(from: until))", .orange)
            }
            return ("\(model.managedCount) managed", .green)
        }()
        HStack(spacing: 4) {
            Circle().fill(color).frame(width: 6, height: 6)
            Text(text).font(.system(size: 11)).foregroundStyle(.secondary)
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
            Image(systemName: DeviceIcon.symbolName(for: device))
                .font(.system(size: 14))
                .frame(width: 22)
                .foregroundStyle(.secondary)
            VStack(alignment: .leading, spacing: 1) {
                HStack(spacing: 5) {
                    Text(device.name).font(.system(size: 13)).lineLimit(1)
                    if device.isConnected {
                        Circle().fill(Color.green).frame(width: 6, height: 6).help("Connected")
                    }
                }
                Text(subtitle(managed: managed))
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Spacer(minLength: 6)
            Toggle("", isOn: Binding(get: { managed }, set: { model.setManaged(device, $0) }))
                .toggleStyle(.switch)
                .controlSize(.mini)
                .labelsHidden()
                .disabled(device.isLowEnergyOnly)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 5)
        .padding(.horizontal, 4)
        .contentShape(Rectangle())
        .onTapGesture { if !device.isLowEnergyOnly { edit() } }
        .opacity(device.isLowEnergyOnly ? 0.45 : 1)
        .help(device.isLowEnergyOnly ? DeviceIcon.lowEnergyHelp : "Click to edit the rule for \(device.name)")
    }

    private func subtitle(managed: Bool) -> String {
        if device.isLowEnergyOnly { return "Bluetooth LE, not supported" }
        guard managed else { return device.isConnected ? "Connected, not managed" : "Not managed" }
        return model.managedDevice(for: device).rule.summary(for: device.kind)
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
                .font(.system(size: 13, weight: .semibold))
            Text(model.bluetoothAccess == .denied
                 ? "Unpair is not allowed to use Bluetooth. Turn it on for Unpair in Privacy & Security, then reopen the app."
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
                .font(.system(size: 13))
                .frame(width: 24, height: 22)
                .contentShape(Rectangle())
        }
        .buttonStyle(PressableStyle())
        .help(help)
    }
}

struct FooterButton: View {
    let title: String
    let symbol: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Label(title, systemImage: symbol)
                .font(.system(size: 12))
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
