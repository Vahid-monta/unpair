import Foundation

/// A snapshot of machine state, gathered by the app and injected into the engine.
public struct SystemSignals: Equatable, Sendable {
    public var now: Date
    /// Seconds since the last keyboard, mouse or trackpad event.
    public var userIdleSeconds: TimeInterval
    /// True while any audio is being played (CoreAudio running or a coreaudiod "audio-out" assertion).
    public var audioPlaying: Bool
    public var lidClosed: Bool
    public var screenLocked: Bool
    /// Local minute of the day (0...1439), used for time windows.
    public var minuteOfDay: Int

    public init(now: Date, userIdleSeconds: TimeInterval, audioPlaying: Bool, lidClosed: Bool,
                screenLocked: Bool, minuteOfDay: Int) {
        self.now = now
        self.userIdleSeconds = userIdleSeconds
        self.audioPlaying = audioPlaying
        self.lidClosed = lidClosed
        self.screenLocked = screenLocked
        self.minuteOfDay = minuteOfDay
    }
}

/// What the app currently sees for one paired device.
public struct DeviceSnapshot: Equatable, Sendable, Identifiable {
    public var address: String
    public var name: String
    public var kind: DeviceKind
    public var isConnected: Bool
    public var id: String { address }

    public init(address: String, name: String, kind: DeviceKind, isConnected: Bool) {
        self.address = normalizeAddress(address)
        self.name = name
        self.kind = kind
        self.isConnected = isConnected
    }
}

public enum EngineAction: Equatable, Sendable {
    /// Disconnect the device. When `muteOutput` is set, mute before and again shortly after
    /// so the Mac speakers stay silent once audio falls back to them.
    case disconnect(address: String, name: String, muteOutput: Bool, reason: String)
    /// Mute without disconnecting (rule has mute but not disconnect).
    case mute(address: String, name: String, reason: String)
    case reconnect(address: String, name: String, reason: String)
}

public struct RuleEvaluation: Equatable, Sendable {
    public var fires: Bool
    /// Human readable reasons for the triggers that held, e.g. ["idle 6 min", "silent 5 min"].
    public var reasons: [String]
}

/// Stateful but deterministic rule engine. All inputs (time, signals, devices, config) are injected.
public struct RuleEngine: Sendable {
    /// Minimum time between two actions for the same device while it stays connected.
    public var cooldown: TimeInterval = 120

    public private(set) var lastAudioAt: Date?
    public private(set) var connectedSince: [String: Date] = [:]
    public private(set) var lastFiredAt: [String: Date] = [:]
    /// Devices we disconnected because of lid/lock, eligible for reconnect on unlock.
    public private(set) var awaitingReconnect: Set<String> = []
    /// Devices whose rule currently holds; mute-only rules act once per episode.
    public private(set) var firingEpisode: Set<String> = []
    private var wasLockedOrClosed = false

    public init() {}

    /// Seconds without audio for a device, counted from the later of last audio and its connection time.
    public func silentSeconds(for address: String, now: Date) -> TimeInterval {
        let since = connectedSince[normalizeAddress(address)] ?? now
        let start = max(since, lastAudioAt ?? since)
        return max(0, now.timeIntervalSince(start))
    }

    /// Pure evaluation of a single rule.
    public static func evaluate(rule raw: DeviceRule, kind: DeviceKind, signals s: SystemSignals,
                                silentSeconds: TimeInterval) -> RuleEvaluation {
        let rule = raw.sanitized(for: kind)
        if let window = rule.timeWindow, !window.contains(minuteOfDay: s.minuteOfDay) {
            return RuleEvaluation(fires: false, reasons: [])
        }
        let limit = TimeInterval(rule.idleMinutes * 60)
        var results: [(Bool, String)] = []
        if rule.triggers.macIdle {
            results.append((s.userIdleSeconds >= limit, "idle \(Int(s.userIdleSeconds / 60)) min"))
        }
        if rule.triggers.noAudio {
            results.append((!s.audioPlaying && silentSeconds >= limit, "silent \(Int(silentSeconds / 60)) min"))
        }
        if rule.triggers.lidClosed {
            results.append((s.lidClosed, "lid closed"))
        }
        if rule.triggers.screenLocked {
            results.append((s.screenLocked, "screen locked"))
        }
        guard !results.isEmpty else { return RuleEvaluation(fires: false, reasons: []) }
        let fires: Bool
        switch rule.match {
        case .all: fires = results.allSatisfy { $0.0 }
        case .any: fires = results.contains { $0.0 }
        }
        let reasons = fires ? results.filter { $0.0 }.map { $0.1 } : []
        return RuleEvaluation(fires: fires, reasons: reasons)
    }

    /// Advances the engine by one check and returns the actions to perform.
    public mutating func tick(signals s: SystemSignals, devices: [DeviceSnapshot], config: AppConfig) -> [EngineAction] {
        if s.audioPlaying { lastAudioAt = s.now }

        // Track connection times; forget devices that went away.
        var connectedNow = Set<String>()
        for d in devices where d.isConnected {
            connectedNow.insert(d.address)
            if connectedSince[d.address] == nil { connectedSince[d.address] = s.now }
            awaitingReconnect.remove(d.address)
        }
        for address in Array(connectedSince.keys) where !connectedNow.contains(address) {
            connectedSince[address] = nil
            lastFiredAt[address] = nil
            firingEpisode.remove(address)
        }

        var actions: [EngineAction] = []
        let lockedOrClosed = s.screenLocked || s.lidClosed
        let justUnlocked = wasLockedOrClosed && !lockedOrClosed
        wasLockedOrClosed = lockedOrClosed

        if justUnlocked {
            for d in devices where awaitingReconnect.contains(d.address) && !d.isConnected {
                guard let md = config.device(d.address), md.managed, md.rule.reconnectOnUnlock else { continue }
                actions.append(.reconnect(address: d.address, name: d.name, reason: "unlocked"))
            }
            awaitingReconnect.removeAll()
        }

        if config.isPaused(at: s.now) { return actions }

        for d in devices where d.isConnected {
            guard let md = config.device(d.address), md.managed else { continue }
            let rule = md.rule.sanitized(for: d.kind)
            guard rule.disconnect || rule.muteOutput else { continue }
            let eval = RuleEngine.evaluate(rule: rule, kind: d.kind, signals: s,
                                           silentSeconds: silentSeconds(for: d.address, now: s.now))
            guard eval.fires else {
                firingEpisode.remove(d.address)
                continue
            }
            let alreadyFiring = firingEpisode.contains(d.address)
            firingEpisode.insert(d.address)
            if !rule.disconnect && alreadyFiring { continue }
            // Disconnect retries after the cooldown if the device is somehow still connected.
            if let last = lastFiredAt[d.address], s.now.timeIntervalSince(last) < cooldown { continue }
            let reason = eval.reasons.joined(separator: ", ")
            lastFiredAt[d.address] = s.now
            if rule.disconnect {
                actions.append(.disconnect(address: d.address, name: d.name, muteOutput: rule.muteOutput, reason: reason))
                if rule.reconnectOnUnlock && lockedOrClosed { awaitingReconnect.insert(d.address) }
            } else {
                actions.append(.mute(address: d.address, name: d.name, reason: reason))
            }
        }
        return actions
    }
}
