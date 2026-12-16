import AppKit
import Combine
import CoreBluetooth
import Foundation
import IOBluetooth
import ServiceManagement
import UnpairCore

/// Only what the menu bar icon needs, so the status item is not re-rendered on every check.
final class MenuBarIconState: ObservableObject {
    @Published var paused = false
}

enum BluetoothAccess: Equatable {
    case notDetermined
    case requesting
    case allowed
    case denied
}

/// App state and the check loop. Owns the rule engine and carries out its actions.
@MainActor
final class AppModel: ObservableObject {
    @Published private(set) var devices: [DeviceSnapshot] = []
    @Published private(set) var config: AppConfig {
        didSet {
            let paused = config.isPaused(at: Date())
            if icon.paused != paused { icon.paused = paused }
        }
    }
    let icon = MenuBarIconState()
    @Published private(set) var activity: ActivityLog
    @Published private(set) var lastSignals: SystemSignals?
    @Published private(set) var lastCheck: Date?
    @Published private(set) var bluetoothAccess: BluetoothAccess = .notDetermined
    @Published private(set) var loginItemStatus: SMAppService.Status = .notRegistered
    @Published var launchAtLoginError: String?
    let hasLid: Bool

    let store: ConfigStore
    private let bluetooth = BluetoothService()
    private let signals = SignalProvider()
    private let muter = OutputMuter()
    private var engine = RuleEngine()
    private var timer: Timer?
    private var observers: [NSObjectProtocol] = []
    private var pendingTick = false

    init(store: ConfigStore = ConfigStore(directory: ConfigStore.defaultDirectory)) {
        self.store = store
        self.config = store.loadConfig()
        self.activity = store.loadActivity()
        self.hasLid = signals.hasLid()
        icon.paused = config.isPaused(at: Date())
        refreshLoginItem()
    }

    // MARK: Lifecycle

    func start() {
        // Lock state at launch; notifications keep it current afterwards.
        signals.notifiedLocked = SignalProvider.sessionSaysLocked()
        let dnc = DistributedNotificationCenter.default()
        observers.append(dnc.addObserver(forName: .init("com.apple.screenIsLocked"), object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.signals.notifiedLocked = true
                self?.tick()
            }
        })
        observers.append(dnc.addObserver(forName: .init("com.apple.screenIsUnlocked"), object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.signals.notifiedLocked = false
                self?.tick()
            }
        })
        // Access granted in System Settings while Unpair runs: pick it up when the user comes back.
        observers.append(NotificationCenter.default.addObserver(forName: NSApplication.didBecomeActiveNotification,
                                                                object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.recheckBluetoothAccess() }
        })
        scheduleTimer()
        switch CBManager.authorization {
        case .allowedAlways: bluetoothAllowed()
        case .notDetermined: bluetoothAccess = .notDetermined
        default: bluetoothAccess = .denied
        }
        log.notice("Unpair started, bluetooth access \(String(describing: self.bluetoothAccess), privacy: .public)")
        addEvent(.info, "Unpair started, watching \(managedCount) device(s)")
    }

    /// The first IOBluetooth call asks for permission and blocks until the user answers,
    /// so it runs off the main thread and only after the user pressed the button.
    func requestBluetoothAccess() {
        guard bluetoothAccess != .requesting else { return }
        bluetoothAccess = .requesting
        DispatchQueue.global(qos: .userInitiated).async {
            let paired = (IOBluetoothDevice.pairedDevices() ?? []).count
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    // Some systems answer without a prompt and keep reporting notDetermined; a non-empty
                    // device list is proof enough that access works.
                    if CBManager.authorization == .allowedAlways || paired > 0 {
                        self.bluetoothAllowed()
                    } else {
                        self.bluetoothAccess = .denied
                    }
                }
            }
        }
    }

    /// Denied or not asked yet, but System Settings now says allowed: start working without a relaunch.
    func recheckBluetoothAccess() {
        guard bluetoothAccess == .denied || bluetoothAccess == .notDetermined,
              CBManager.authorization == .allowedAlways else { return }
        bluetoothAllowed()
    }

    func openBluetoothPrivacySettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Bluetooth") {
            NSWorkspace.shared.open(url)
        }
    }

    private func bluetoothAllowed() {
        bluetoothAccess = .allowed
        bluetooth.observeConnections { [weak self] _ in self?.scheduleSoonTick() }
        tick()
    }

    private func scheduleTimer() {
        timer?.invalidate()
        let t = Timer(timeInterval: max(15, config.checkIntervalSeconds), repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
        t.tolerance = 5 // let the system coalesce wakeups, this is a cheap background check
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    /// Connect notifications arrive before the link is fully up; check a moment later, once.
    private func scheduleSoonTick() {
        guard !pendingTick else { return }
        pendingTick = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak self] in
            self?.pendingTick = false
            self?.tick()
        }
    }

    var managedCount: Int { config.devices.values.filter(\.managed).count }

    var isPaused: Bool { config.isPaused(at: Date()) }

    // MARK: Check loop

    func refreshDevices() {
        guard bluetoothAccess == .allowed else { return }
        devices = bluetooth.pairedDevices()
        for d in devices {
            if var md = config.devices[d.address], md.name != d.name || md.kind != d.kind {
                md.name = d.name
                md.kind = d.kind
                md.rule = md.rule.sanitized(for: d.kind)
                config.devices[d.address] = md
            }
        }
    }

    func tick() {
        recheckBluetoothAccess()
        refreshDevices()
        if let until = config.pausedUntil, until <= Date() {
            config.pausedUntil = nil
            addEvent(.info, "Pause ended")
            save()
        }
        let s = signals.current(devices: devices)
        lastSignals = s
        lastCheck = s.now
        guard bluetoothAccess == .allowed else { return }
        let actions = engine.tick(signals: s, devices: devices, config: config)
        for a in actions { log.notice("action: \(String(describing: a), privacy: .public)") }
        Task { await perform(actions) }
    }

    private func perform(_ actions: [EngineAction]) async {
        for action in actions {
            switch action {
            case let .disconnect(address, name, mute, reason):
                if mute { muter.mute() }
                let ok = await bluetooth.disconnect(address)
                addEvent(ok ? .disconnect : .error,
                         ok ? "Disconnected \(name) (\(reason))" : "Could not disconnect \(name) (\(reason))")
                if mute {
                    // Output falls back to the Mac speakers once the device is gone; mute those too.
                    try? await Task.sleep(nanoseconds: 2_000_000_000)
                    muter.mute()
                }
            case let .mute(_, name, reason):
                muter.mute()
                addEvent(.mute, "Muted output for \(name) (\(reason))")
            case let .restoreMute(_, name):
                if muter.hasSavedState {
                    muter.restore()
                    addEvent(.mute, "Restored mute state, \(name) is back")
                }
            case let .reconnect(address, name, reason):
                let ok = bluetooth.reconnect(address)
                addEvent(ok ? .reconnect : .error, ok ? "Reconnected \(name) (\(reason))" : "Could not reconnect \(name)")
            }
        }
        if !actions.isEmpty { refreshDevices() }
    }

    // MARK: Manual actions

    func disconnectNow(_ device: DeviceSnapshot) {
        Task {
            let ok = await bluetooth.disconnect(device.address)
            addEvent(ok ? .disconnect : .error, ok ? "Disconnected \(device.name) (manual)" : "Could not disconnect \(device.name)")
            refreshDevices()
        }
    }

    func pause(for interval: TimeInterval) {
        config.pausedUntil = Date().addingTimeInterval(interval)
        addEvent(.info, "Paused until \(Self.timeFormatter.string(from: config.pausedUntil!))")
        save()
    }

    func resume() {
        config.pausedUntil = nil
        addEvent(.info, "Resumed")
        save()
    }

    // MARK: Config editing

    func managedDevice(for d: DeviceSnapshot) -> ManagedDevice {
        config.devices[d.address] ?? ManagedDevice(address: d.address, name: d.name, kind: d.kind, managed: false)
    }

    func isManaged(_ d: DeviceSnapshot) -> Bool { config.devices[d.address]?.managed ?? false }

    func setManaged(_ d: DeviceSnapshot, _ managed: Bool) {
        guard !d.isLowEnergyOnly || !managed else { return }
        var md = managedDevice(for: d)
        md.managed = managed
        config.devices[d.address] = md
        addEvent(.info, managed ? "Managing \(d.name)" : "Stopped managing \(d.name)")
        save()
    }

    func setRule(_ d: DeviceSnapshot, _ rule: DeviceRule) {
        var md = managedDevice(for: d)
        md.rule = rule.sanitized(for: d.kind)
        config.devices[d.address] = md
        save()
    }

    /// Settings kept for devices that are no longer paired.
    var stalePairings: [ManagedDevice] {
        guard bluetoothAccess == .allowed else { return [] }
        let paired = Set(devices.map(\.address))
        return config.devices.values.filter { !paired.contains($0.address) }.sorted { $0.name < $1.name }
    }

    func forget(_ address: String) {
        guard let md = config.devices.removeValue(forKey: normalizeAddress(address)) else { return }
        addEvent(.info, "Forgot \(md.name)")
        save()
    }

    var versionText: String {
        let info = Bundle.main.infoDictionary
        let version = info?["CFBundleShortVersionString"] as? String ?? "dev"
        let build = info?["CFBundleVersion"] as? String ?? "0"
        return "\(version) (\(build))"
    }

    func applyPreset(_ d: DeviceSnapshot, _ preset: RulePreset) {
        setRule(d, DeviceRule.preset(preset))
    }

    private func save() {
        do { try store.save(config) } catch { addEvent(.error, "Could not save settings: \(error.localizedDescription)") }
    }

    func addEvent(_ kind: ActivityEvent.Kind, _ message: String) {
        log.notice("\(message, privacy: .public)")
        activity.append(ActivityEvent(date: Date(), kind: kind, message: message))
        try? store.save(activity)
    }

    func clearActivity() {
        activity.clear()
        try? store.save(activity)
    }

    // MARK: Launch at login

    /// SMAppService login items are only offered from /Applications or ~/Applications, so the
    /// registration does not point at a build folder or the Homebrew Cellar.
    var isInApplicationsFolder: Bool {
        let path = Bundle.main.bundleURL.resolvingSymlinksInPath().path
        let userApps = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Applications").path
        return path.hasPrefix("/Applications/") || path.hasPrefix(userApps + "/")
    }

    func refreshLoginItem() {
        loginItemStatus = SMAppService.mainApp.status
    }

    func setLaunchAtLogin(_ on: Bool) {
        do {
            if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
            launchAtLoginError = nil
        } catch {
            launchAtLoginError = error.localizedDescription
        }
        refreshLoginItem()
        if loginItemStatus == .requiresApproval { SMAppService.openSystemSettingsLoginItems() }
    }

    func openLoginItemsSettings() {
        SMAppService.openSystemSettingsLoginItems()
    }

    static let timeFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateStyle = .none
        f.timeStyle = .short
        return f
    }()
}
