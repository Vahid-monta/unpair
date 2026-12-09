import AppKit
import Combine
import Foundation
import ServiceManagement
import UnpairCore

/// App state and the check loop. Owns the rule engine and executes its actions.
@MainActor
final class AppModel: ObservableObject {
    @Published private(set) var devices: [DeviceSnapshot] = []
    @Published private(set) var config: AppConfig
    @Published private(set) var activity: ActivityLog
    @Published private(set) var lastSignals: SystemSignals?
    @Published private(set) var lastCheck: Date?
    @Published private(set) var launchAtLogin: Bool = false
    @Published var launchAtLoginError: String?

    let store: ConfigStore
    private let bluetooth = BluetoothService()
    private let signals = SignalProvider()
    private var engine = RuleEngine()
    private var timer: Timer?
    private var observers: [NSObjectProtocol] = []

    init(store: ConfigStore = ConfigStore(directory: ConfigStore.defaultDirectory)) {
        self.store = store
        self.config = store.loadConfig()
        self.activity = store.loadActivity()
        refreshLaunchAtLogin()
    }

    // MARK: Lifecycle

    func start() {
        refreshDevices()
        log(.info, "Unpair started, watching \(managedCount) device(s)")
        scheduleTimer()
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

    var managedCount: Int { config.devices.values.filter(\.managed).count }

    var isPaused: Bool { config.isPaused(at: Date()) }

    // MARK: Check loop

    func refreshDevices() {
        devices = bluetooth.pairedDevices()
        // Keep stored names fresh.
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
        refreshDevices()
        if let until = config.pausedUntil, until <= Date() {
            config.pausedUntil = nil
            log(.info, "Pause ended")
            save()
        }
        let s = signals.current()
        lastSignals = s
        lastCheck = s.now
        let actions = engine.tick(signals: s, devices: devices, config: config)
        perform(actions)
    }

    private func perform(_ actions: [EngineAction]) {
        for action in actions {
            switch action {
            case let .disconnect(address, name, mute, reason):
                if mute { OutputMuter.mute() }
                let ok = bluetooth.disconnect(address)
                if ok {
                    log(.disconnect, "Disconnected \(name) (\(reason))")
                } else {
                    log(.error, "Could not disconnect \(name) (\(reason))")
                }
                if mute {
                    // Output falls back to the Mac speakers after the device goes away; mute again.
                    DispatchQueue.main.asyncAfter(deadline: .now() + 2) { OutputMuter.mute() }
                }
            case let .mute(_, name, reason):
                OutputMuter.mute()
                log(.mute, "Muted output for \(name) (\(reason))")
            case let .reconnect(address, name, reason):
                let ok = bluetooth.reconnect(address)
                log(ok ? .reconnect : .error, ok ? "Reconnected \(name) (\(reason))" : "Could not reconnect \(name)")
            }
        }
        if !actions.isEmpty {
            DispatchQueue.main.asyncAfter(deadline: .now() + 3) { [weak self] in self?.refreshDevices() }
        }
    }

    // MARK: Manual actions

    func disconnectNow(_ device: DeviceSnapshot) {
        let mute = device.kind == .audio && (config.device(device.address)?.rule.muteOutput ?? false)
        perform([.disconnect(address: device.address, name: device.name, muteOutput: mute, reason: "manual")])
    }

    func pause(for interval: TimeInterval) {
        config.pausedUntil = Date().addingTimeInterval(interval)
        log(.info, "Paused until \(Self.timeFormatter.string(from: config.pausedUntil!))")
        save()
    }

    func resume() {
        config.pausedUntil = nil
        log(.info, "Resumed")
        save()
    }

    // MARK: Config editing

    func managedDevice(for d: DeviceSnapshot) -> ManagedDevice {
        config.devices[d.address] ?? ManagedDevice(address: d.address, name: d.name, kind: d.kind, managed: false)
    }

    func isManaged(_ d: DeviceSnapshot) -> Bool { config.devices[d.address]?.managed ?? false }

    func setManaged(_ d: DeviceSnapshot, _ managed: Bool) {
        var md = managedDevice(for: d)
        md.managed = managed
        config.devices[d.address] = md
        log(.info, managed ? "Managing \(d.name)" : "Stopped managing \(d.name)")
        save()
    }

    func setRule(_ d: DeviceSnapshot, _ rule: DeviceRule) {
        var md = managedDevice(for: d)
        md.rule = rule.sanitized(for: d.kind)
        config.devices[d.address] = md
        save()
    }

    func applyPreset(_ d: DeviceSnapshot, _ preset: RulePreset) {
        setRule(d, DeviceRule.preset(preset))
    }

    private func save() {
        do { try store.save(config) } catch { log(.error, "Could not save settings: \(error.localizedDescription)") }
    }

    func log(_ kind: ActivityEvent.Kind, _ message: String) {
        activity.append(ActivityEvent(date: Date(), kind: kind, message: message))
        try? store.save(activity)
    }

    func clearActivity() {
        activity.clear()
        try? store.save(activity)
    }

    // MARK: Launch at login

    func refreshLaunchAtLogin() {
        launchAtLogin = SMAppService.mainApp.status == .enabled
    }

    func setLaunchAtLogin(_ on: Bool) {
        do {
            if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
            launchAtLoginError = nil
        } catch {
            launchAtLoginError = error.localizedDescription
        }
        refreshLaunchAtLogin()
    }

    static let timeFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateStyle = .none
        f.timeStyle = .short
        return f
    }()
}
