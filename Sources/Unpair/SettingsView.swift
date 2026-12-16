import SwiftUI
import UnpairCore

enum SettingsPane: Hashable {
    case device(String)
    case general
    case activity
}

final class SettingsSelection: ObservableObject {
    @Published var pane: SettingsPane? = .general
}

struct SettingsView: View {
    @ObservedObject var model: AppModel
    @ObservedObject var selection: SettingsSelection

    var body: some View {
        NavigationSplitView {
            List(selection: $selection.pane) {
                Section("Devices") {
                    ForEach(model.devices) { device in
                        DeviceRow(device: device, managed: model.isManaged(device))
                            .tag(SettingsPane.device(device.address))
                    }
                }
                Section("Unpair") {
                    Label("General", systemImage: "slider.horizontal.3").tag(SettingsPane.general)
                    Label("Activity", systemImage: "clock.arrow.circlepath").tag(SettingsPane.activity)
                }
            }
            .listStyle(.sidebar)
            .navigationSplitViewColumnWidth(min: 220, ideal: 240)
        } detail: {
            switch selection.pane {
            case let .device(address):
                if let device = model.devices.first(where: { $0.address == address }) {
                    DeviceRuleEditor(model: model, device: device).id(address)
                } else {
                    placeholder("Device is no longer paired")
                }
            case .activity:
                ActivityPane(model: model)
            case .general, .none:
                GeneralPane(model: model)
            }
        }
        .frame(minWidth: 720, minHeight: 500)
    }

    private func placeholder(_ text: String) -> some View {
        Text(text).foregroundStyle(.secondary).frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

struct DeviceRow: View {
    let device: DeviceSnapshot
    let managed: Bool

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: DeviceIcon.symbolName(for: device))
                .frame(width: 18)
                .foregroundStyle(.secondary)
            VStack(alignment: .leading, spacing: 1) {
                Text(device.name).lineLimit(1)
                Text(device.isLowEnergyOnly ? "Bluetooth LE" : managed ? "Managed" : "Not managed")
                    .font(.caption)
                    .foregroundStyle(managed ? Color.accentColor : .secondary)
            }
            Spacer(minLength: 4)
            Circle()
                .fill(device.isConnected ? Color.green : Color.secondary.opacity(0.3))
                .frame(width: 7, height: 7)
                .help(device.isConnected ? "Connected" : "Not connected")
        }
        .padding(.vertical, 2)
        .opacity(device.isLowEnergyOnly ? 0.45 : 1)
        .help(device.isLowEnergyOnly ? DeviceIcon.lowEnergyHelp : "")
    }
}

// MARK: Device rule editor

struct DeviceRuleEditor: View {
    @ObservedObject var model: AppModel
    let device: DeviceSnapshot

    private var managed: ManagedDevice { model.managedDevice(for: device) }
    private var rule: DeviceRule { managed.rule }

    private func binding<T>(_ keyPath: WritableKeyPath<DeviceRule, T>) -> Binding<T> {
        Binding(
            get: { model.managedDevice(for: device).rule[keyPath: keyPath] },
            set: { value in
                var r = model.managedDevice(for: device).rule
                r[keyPath: keyPath] = value
                model.setRule(device, r)
            })
    }

    var body: some View {
        Form {
            Section {
                HStack(spacing: 12) {
                    Image(systemName: DeviceIcon.symbolName(for: device))
                        .font(.system(size: 22))
                        .frame(width: 40, height: 40)
                        .background(.quaternary, in: RoundedRectangle(cornerRadius: 9))
                    VStack(alignment: .leading, spacing: 2) {
                        Text(device.name).font(.headline)
                        Text("\(device.kind.displayName) · \(device.address.uppercased()) · \(device.isConnected ? "Connected" : "Not connected")")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    if device.isConnected {
                        Button("Disconnect Now") { model.disconnectNow(device) }
                    }
                }
                if device.isLowEnergyOnly {
                    Label(DeviceIcon.lowEnergyHelp, systemImage: "info.circle")
                        .font(.callout).foregroundStyle(.secondary)
                } else {
                    Toggle("Manage this device", isOn: Binding(
                        get: { model.isManaged(device) },
                        set: { model.setManaged(device, $0) }))
                }
            }

            Group {
                Section {
                    if device.kind != .input {
                        Toggle("Mac is idle", isOn: binding(\.triggers.macIdle))
                    }
                    if device.kind == .audio {
                        Toggle("No audio playing", isOn: binding(\.triggers.noAudio))
                        AudioHoldersRow(model: model, device: device)
                    }
                    if device.kind != .input {
                        Picker("For at least", selection: binding(\.idleMinutes)) {
                            ForEach(DeviceRule.idleChoices, id: \.self) { Text("\($0) min").tag($0) }
                        }
                        .pickerStyle(.segmented)
                        .disabled(!rule.triggers.macIdle && !rule.triggers.noAudio)
                    }
                    if model.hasLid {
                        Toggle("Lid is closed", isOn: binding(\.triggers.lidClosed))
                    }
                    Toggle("Screen is locked", isOn: binding(\.triggers.screenLocked))
                    Picker("Fire when", selection: binding(\.match)) {
                        Text("All of these hold").tag(TriggerMatch.all)
                        Text("Any of these holds").tag(TriggerMatch.any)
                    }
                    TimeWindowRow(window: binding(\.timeWindow))
                } header: {
                    Text("When")
                } footer: {
                    if device.kind == .input {
                        Text(model.hasLid
                             ? "Input devices only use lid and lock triggers, so you can always wake the Mac with them."
                             : "Input devices only use the lock trigger, so you can always wake the Mac with them.")
                            .font(.caption).foregroundStyle(.secondary)
                    } else if rule.triggers.isEmpty {
                        Text("No triggers enabled, this rule never fires.").font(.caption).foregroundStyle(.orange)
                    }
                }

                Section("Then") {
                    Toggle("Disconnect the device", isOn: binding(\.disconnect))
                    if device.kind == .audio {
                        Toggle("Mute Mac output", isOn: binding(\.muteOutput))
                            .help("Off by default. Mutes before disconnecting and again two seconds later, so the speakers stay silent. The previous mute state comes back when the device reconnects.")
                    }
                    if rule.triggers.lidClosed || rule.triggers.screenLocked {
                        Toggle("Reconnect when unlocked", isOn: binding(\.reconnectOnUnlock))
                    }
                }

                Section {
                    HStack {
                        Text("Preset")
                        Spacer()
                        Menu("Apply Preset") {
                            ForEach(RulePreset.allCases.filter { allowed($0) }, id: \.self) { preset in
                                Button(preset.displayName) { model.applyPreset(device, preset) }
                            }
                        }
                        .fixedSize()
                    }
                }
            }
            .disabled(!model.isManaged(device) || device.isLowEnergyOnly)
        }
        .formStyle(.grouped)
        .navigationTitle(device.name)
    }

    private func allowed(_ preset: RulePreset) -> Bool {
        switch device.kind {
        case .audio: return true
        case .input: return preset == .input
        case .other: return preset != .audio
        }
    }
}

/// Shows which apps keep the device's audio open, with a way to ignore them for "No audio playing".
struct AudioHoldersRow: View {
    @ObservedObject var model: AppModel
    let device: DeviceSnapshot

    var body: some View {
        let ignored = model.managedDevice(for: device).rule.ignoredAudioApps
        let holders = (model.audioHolders[device.address] ?? []).filter { !ignored.contains($0.key) }
        if model.unmatchedAudio.contains(device.address) {
            Text("Unpair cannot see this device's own audio output, so it uses the Mac's default output instead.")
                .font(.caption).foregroundStyle(.orange)
        }
        ForEach(Array(Set(holders)).sorted { $0.name < $1.name }, id: \.self) { holder in
            HStack {
                Text("Audio open in \(holder.name)").font(.caption).foregroundStyle(.secondary)
                Spacer()
                Button("Ignore") { model.setAudioApp(holder.key, ignored: true, for: device) }
                    .controlSize(.small)
                    .help("\(holder.name) keeps a stream open even when silent? Ignore it so \"No audio playing\" can hold.")
            }
        }
        ForEach(ignored, id: \.self) { key in
            HStack {
                Text("Ignoring \(key)").font(.caption).foregroundStyle(.secondary)
                Spacer()
                Button("Stop Ignoring") { model.setAudioApp(key, ignored: false, for: device) }.controlSize(.small)
            }
        }
    }
}

struct TimeWindowRow: View {
    @Binding var window: TimeWindow?

    private static func date(_ minute: Int) -> Date {
        Calendar.current.startOfDay(for: Date()).addingTimeInterval(TimeInterval(minute * 60))
    }

    private static func minute(_ date: Date) -> Int {
        let c = Calendar.current.dateComponents([.hour, .minute], from: date)
        return (c.hour ?? 0) * 60 + (c.minute ?? 0)
    }

    var body: some View {
        Toggle("Only between", isOn: Binding(
            get: { window != nil },
            set: { window = $0 ? TimeWindow(startMinute: 22 * 60, endMinute: 7 * 60) : nil }))
        if let w = window {
            HStack {
                DatePicker("From", selection: Binding(
                    get: { Self.date(w.startMinute) },
                    set: { window?.startMinute = Self.minute($0) }), displayedComponents: .hourAndMinute)
                DatePicker("to", selection: Binding(
                    get: { Self.date(w.endMinute) },
                    set: { window?.endMinute = Self.minute($0) }), displayedComponents: .hourAndMinute)
            }
        }
    }
}

// MARK: General

struct GeneralPane: View {
    @ObservedObject var model: AppModel

    var body: some View {
        Form {
            if model.bluetoothAccess != .allowed {
                Section("Bluetooth") {
                    BluetoothOnboarding(model: model)
                }
            }
            Section("Startup") {
                if model.isInApplicationsFolder {
                    Toggle("Launch at login", isOn: Binding(
                        get: { model.loginItemStatus == .enabled || model.loginItemStatus == .requiresApproval },
                        set: { model.setLaunchAtLogin($0) }))
                    if model.loginItemStatus == .requiresApproval {
                        HStack {
                            Text("Waiting for approval in Login Items").font(.callout).foregroundStyle(.orange)
                            Spacer()
                            Button("Open Login Items") { model.openLoginItemsSettings() }
                        }
                    }
                } else {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Launch at login")
                        Text("Move Unpair to Applications first (`make install`, or `unpair-install` with Homebrew). Login items should not point at a build folder.")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
                if let error = model.launchAtLoginError {
                    Text(error).font(.caption).foregroundStyle(.red)
                }
            }
            Section("Pause") {
                if let until = model.config.pausedUntil, until > Date() {
                    HStack {
                        Text("Paused until \(AppModel.timeFormatter.string(from: until))")
                        Spacer()
                        Button("Resume") { model.resume() }
                    }
                } else {
                    HStack {
                        Text("Rules are active")
                        Spacer()
                        Button("Pause for 1 Hour") { model.pause(for: 3600) }
                    }
                }
            }
            Section("Status") {
                if let s = model.lastSignals {
                    LabeledContent("Mac idle", value: "\(Int(s.userIdleSeconds / 60)) min")
                    LabeledContent("Default output running", value: s.audioPlaying ? "Yes" : "No")
                    ForEach(model.devices.filter { s.deviceAudioRunning[$0.address] != nil }) { d in
                        let names = (model.audioHolders[d.address] ?? []).map(\.name)
                        LabeledContent("\(d.name) audio", value: s.deviceAudioRunning[d.address] == true
                                       ? (names.isEmpty ? "Running" : "Running (\(names.joined(separator: ", ")))")
                                       : (names.isEmpty ? "Idle" : "Idle (ignoring \(names.joined(separator: ", ")))"))
                    }
                    ForEach(model.devices.filter { model.unmatchedAudio.contains($0.address) }) { d in
                        LabeledContent("\(d.name) audio", value: "Not found, using default output")
                    }
                    if model.hasLid {
                        LabeledContent("Lid", value: s.lidClosed ? "Closed" : "Open")
                    }
                    LabeledContent("Screen", value: s.screenLocked ? "Locked" : "Unlocked")
                }
                if let last = model.lastCheck {
                    LabeledContent("Last check", value: AppModel.timeFormatter.string(from: last))
                }
                LabeledContent("Checks every", value: "\(Int(model.config.checkIntervalSeconds)) s")
                HStack {
                    Spacer()
                    Button("Check Now") { model.tick() }
                    Button("Show Config Folder") {
                        NSWorkspace.shared.activateFileViewerSelecting([model.store.configURL])
                    }
                }
            }
            Section("Privacy") {
                Text("Unpair never uses the network and never turns Bluetooth off, so Find My and Apple Watch unlock keep working. Settings and the activity log stay in ~/Library/Application Support/Unpair.")
                    .font(.callout).foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .navigationTitle("General")
    }
}

// MARK: Activity

struct ActivityPane: View {
    @ObservedObject var model: AppModel

    private static let formatter: DateFormatter = {
        let f = DateFormatter()
        f.dateStyle = .short
        f.timeStyle = .short
        return f
    }()

    var body: some View {
        Group {
            if model.activity.events.isEmpty {
                Text("No activity yet").foregroundStyle(.secondary).frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                List(model.activity.events) { event in
                    HStack(spacing: 10) {
                        Image(systemName: icon(event.kind))
                            .foregroundStyle(color(event.kind))
                            .frame(width: 18)
                        Text(event.message)
                        Spacer()
                        Text(Self.formatter.string(from: event.date))
                            .font(.caption).monospacedDigit().foregroundStyle(.secondary)
                    }
                    .padding(.vertical, 2)
                }
            }
        }
        .navigationTitle("Activity")
        .toolbar {
            Button("Clear") { model.clearActivity() }.disabled(model.activity.events.isEmpty)
        }
    }

    private func icon(_ k: ActivityEvent.Kind) -> String {
        switch k {
        case .disconnect: return "bolt.horizontal.circle"
        case .reconnect: return "link"
        case .mute: return "speaker.slash"
        case .info: return "info.circle"
        case .error: return "exclamationmark.triangle"
        }
    }

    private func color(_ k: ActivityEvent.Kind) -> Color {
        switch k {
        case .disconnect: return .blue
        case .reconnect: return .green
        case .mute: return .purple
        case .info: return .secondary
        case .error: return .orange
        }
    }
}
