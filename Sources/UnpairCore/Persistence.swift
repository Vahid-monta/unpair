import Foundation

public struct ActivityEvent: Codable, Equatable, Sendable, Identifiable {
    public enum Kind: String, Codable, Sendable {
        case disconnect, reconnect, mute, info, error
    }

    public var id: UUID
    public var date: Date
    public var kind: Kind
    public var message: String
    /// The device the event is about, for filtering. Optional: older logs have none.
    public var address: String?
    /// What Unpair saw when it decided (idle, audio, lid, lock), to answer "why" later.
    public var details: String?

    public init(id: UUID = UUID(), date: Date, kind: Kind, message: String, address: String? = nil, details: String? = nil) {
        self.id = id
        self.date = date
        self.kind = kind
        self.message = message
        self.address = address.map(normalizeAddress)
        self.details = details
    }
}

/// Bounded, newest-first activity log.
public struct ActivityLog: Codable, Equatable, Sendable {
    public static let defaultLimit = 50
    public private(set) var events: [ActivityEvent]
    public var limit: Int

    public init(events: [ActivityEvent] = [], limit: Int = ActivityLog.defaultLimit) {
        self.limit = limit
        self.events = Array(events.prefix(limit))
    }

    public mutating func append(_ event: ActivityEvent) {
        events.insert(event, at: 0)
        if events.count > limit { events.removeLast(events.count - limit) }
    }

    public mutating func clear() { events.removeAll() }
}

/// config.json could not be read exactly as written. Before the app saves anything, a copy of the
/// original is kept at `backup`; when that copy could not be written, `backup` is nil and the app must
/// not overwrite the file, so nothing the user configured is lost for good.
public enum ConfigLoadProblem: Equatable, Sendable {
    /// The file is not valid JSON or not a config at all; defaults are used.
    case unreadable(backup: URL?)
    /// Some device entries could not be read and were skipped.
    case skippedDevices(count: Int, backup: URL?)
    /// Written by a newer version of Unpair; read as far as possible.
    case newerVersion(Int, backup: URL?)
    /// Read, but some values were missing or unknown and fell back to defaults
    /// (an older format, a hand edit, or a value this version does not know).
    case adjusted(backup: URL?)

    public var backup: URL? {
        switch self {
        case let .unreadable(url), let .skippedDevices(_, url), let .newerVersion(_, url), let .adjusted(url): return url
        }
    }

    /// True when settings may have been lost, as opposed to a format update with defaults filled in.
    public var isLossy: Bool {
        if case .adjusted = self { return false }
        return true
    }

    public var message: String {
        let base: String
        switch self {
        case .unreadable: base = "Settings file could not be read, started with defaults"
        case let .skippedDevices(count, _): base = "Skipped \(count) unreadable device setting(s)"
        case let .newerVersion(v, _): base = "Settings were written by a newer Unpair (format \(v))"
        case .adjusted: base = "Settings were updated to the current format"
        }
        guard let backup else { return "\(base). Could not back up the original, so it will not be overwritten" }
        return "\(base). The original is saved as \(backup.lastPathComponent)"
    }
}

/// Reads and writes config.json and activity.json in one directory
/// (by default ~/Library/Application Support/Unpair).
public struct ConfigStore: Sendable {
    public let directory: URL

    public init(directory: URL) {
        self.directory = directory
    }

    public static var defaultDirectory: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Application Support")
        return base.appendingPathComponent("Unpair", isDirectory: true)
    }

    public var configURL: URL { directory.appendingPathComponent("config.json") }
    public var activityURL: URL { directory.appendingPathComponent("activity.json") }

    private static func encoder() -> JSONEncoder {
        let e = JSONEncoder()
        e.outputFormatting = [.prettyPrinted, .sortedKeys]
        e.dateEncodingStrategy = .iso8601
        return e
    }

    private static func decoder() -> JSONDecoder {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .iso8601
        return d
    }

    public func loadConfig() -> AppConfig {
        loadConfigReportingProblems().config
    }

    /// Loads config.json. A missing file gives defaults silently; anything that cannot be fully read
    /// is copied to a timestamped backup first and reported, because the next save overwrites the file.
    public func loadConfigReportingProblems(now: Date = Date()) -> (config: AppConfig, problem: ConfigLoadProblem?) {
        guard let data = try? Data(contentsOf: configURL) else { return (AppConfig(), nil) }
        guard let config = try? ConfigStore.decoder().decode(AppConfig.self, from: data) else {
            return (AppConfig(), .unreadable(backup: backupConfig(data, now: now)))
        }
        let raw = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
        if let version = raw["version"] as? Int, version > AppConfig.currentVersion {
            return (config, .newerVersion(version, backup: backupConfig(data, now: now)))
        }
        let rawCount = (raw["devices"] as? [String: Any])?.count ?? 0
        if rawCount > config.devices.count {
            return (config, .skippedDevices(count: rawCount - config.devices.count, backup: backupConfig(data, now: now)))
        }
        // Any field that fell back to a default makes the re-encoded config differ from the file.
        let reencoded = (try? ConfigStore.encoder().encode(config))
            .flatMap { try? JSONSerialization.jsonObject(with: $0) } as? [String: Any] ?? [:]
        if !NSDictionary(dictionary: raw).isEqual(to: reencoded) {
            return (config, .adjusted(backup: backupConfig(data, now: now)))
        }
        return (config, nil)
    }

    private func backupConfig(_ data: Data, now: Date) -> URL? {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = TimeZone(identifier: "UTC")
        f.dateFormat = "yyyyMMdd-HHmmss"
        let url = directory.appendingPathComponent("config.backup-\(f.string(from: now)).json")
        do {
            try write(data, to: url)
            return url
        } catch {
            return nil
        }
    }

    public func save(_ config: AppConfig) throws {
        try write(ConfigStore.encoder().encode(config), to: configURL)
    }

    public func loadActivity() -> ActivityLog {
        guard let data = try? Data(contentsOf: activityURL),
              let log = try? ConfigStore.decoder().decode(ActivityLog.self, from: data) else {
            return ActivityLog()
        }
        return log
    }

    public func save(_ log: ActivityLog) throws {
        try write(ConfigStore.encoder().encode(log), to: activityURL)
    }

    private func write(_ data: Data, to url: URL) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try data.write(to: url, options: .atomic)
    }
}
