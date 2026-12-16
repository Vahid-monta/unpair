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
        guard let data = try? Data(contentsOf: configURL),
              let config = try? ConfigStore.decoder().decode(AppConfig.self, from: data) else {
            return AppConfig()
        }
        return config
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
