import AppKit
import CoreAudio
import CoreGraphics
import Foundation
import IOKit
import IOKit.pwr_mgt
import UnpairCore

/// Reads machine state cheaply. Every call is a handful of CoreGraphics, IORegistry or CoreAudio lookups.
final class SignalProvider {
    /// Lock state from com.apple.screenIsLocked / screenIsUnlocked notifications, once one has arrived.
    /// Before that, the login session dictionary gives the state at launch.
    var notifiedLocked: Bool?

    func current(devices: [DeviceSnapshot] = [], now: Date = Date()) -> SystemSignals {
        let comps = Calendar.current.dateComponents([.hour, .minute], from: now)
        var perDevice: [String: Bool] = [:]
        let outputs = AudioDevices.outputs()
        for d in devices where d.isConnected && d.kind == .audio {
            if let id = AudioDevices.match(address: d.address, name: d.name, in: outputs) {
                perDevice[d.address] = AudioDevices.isRunningSomewhere(id)
            }
        }
        return SystemSignals(
            now: now,
            userIdleSeconds: userIdleSeconds(),
            audioPlaying: fallbackAudioPlaying(),
            deviceAudioRunning: perDevice,
            lidClosed: lidClosed(),
            screenLocked: screenLocked(),
            minuteOfDay: (comps.hour ?? 0) * 60 + (comps.minute ?? 0)
        )
    }

    // MARK: Idle

    /// Seconds since the last keyboard, mouse or trackpad input in this login session.
    /// CGEventSource needs no permission; HIDIdleTime is the fallback.
    func userIdleSeconds() -> TimeInterval {
        if let anyInput = CGEventType(rawValue: ~0) {
            let s = CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: anyInput)
            if s.isFinite && s >= 0 { return s }
        }
        let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("IOHIDSystem"))
        guard service != 0 else { return 0 }
        defer { IOObjectRelease(service) }
        let value = IORegistryEntryCreateCFProperty(service, "HIDIdleTime" as CFString, kCFAllocatorDefault, 0)?
            .takeRetainedValue() as? NSNumber
        return (value?.doubleValue ?? 0) / 1_000_000_000
    }

    // MARK: Audio

    /// Used only for devices without a matching CoreAudio output: the default output is running, or
    /// coreaudiod holds an "audio-out" power assertion (what `pmset -g assertions` shows).
    func fallbackAudioPlaying() -> Bool {
        if let id = AudioDevices.defaultOutput(), AudioDevices.isRunningSomewhere(id) { return true }
        var unmanaged: Unmanaged<CFDictionary>?
        guard IOPMCopyAssertionsByProcess(&unmanaged) == kIOReturnSuccess,
              let byPid = unmanaged?.takeRetainedValue() as? [AnyHashable: Any] else { return false }
        for (_, value) in byPid {
            for a in (value as? [[String: Any]]) ?? [] {
                let text = a.map { "\($0.key)=\($0.value)" }.joined(separator: " ").lowercased()
                if text.contains("audio-out") { return true }
            }
        }
        return false
    }

    // MARK: Lid and lock

    private func clamshellState() -> Bool? {
        let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("IOPMrootDomain"))
        guard service != 0 else { return nil }
        defer { IOObjectRelease(service) }
        return IORegistryEntryCreateCFProperty(service, "AppleClamshellState" as CFString, kCFAllocatorDefault, 0)?
            .takeRetainedValue() as? Bool
    }

    /// Desktops (Mac mini, Studio, Pro, iMac) have no AppleClamshellState; the lid trigger is hidden there.
    func hasLid() -> Bool { clamshellState() != nil }

    func lidClosed() -> Bool { clamshellState() ?? false }

    func screenLocked() -> Bool {
        if let notified = notifiedLocked { return notified }
        return Self.sessionSaysLocked()
    }

    static func sessionSaysLocked() -> Bool {
        guard let dict = CGSessionCopyCurrentDictionary() as? [String: Any] else { return false }
        return (dict["CGSSessionScreenIsLocked"] as? Bool) ?? false
    }
}

/// CoreAudio helpers: find a Bluetooth device's own output and read or set its state.
enum AudioDevices {
    struct Output {
        let id: AudioObjectID
        let uid: String
        let name: String
    }

    private static func address(_ selector: AudioObjectPropertySelector,
                                _ scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: selector, mScope: scope, mElement: kAudioObjectPropertyElementMain)
    }

    static func defaultOutput() -> AudioObjectID? {
        var device = AudioObjectID(kAudioObjectUnknown)
        var size = UInt32(MemoryLayout<AudioObjectID>.size)
        var addr = address(kAudioHardwarePropertyDefaultOutputDevice)
        let status = AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &addr, 0, nil, &size, &device)
        return status == noErr && device != kAudioObjectUnknown ? device : nil
    }

    static func outputs() -> [Output] {
        var addr = address(kAudioHardwarePropertyDevices)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(AudioObjectID(kAudioObjectSystemObject), &addr, 0, nil, &size) == noErr else { return [] }
        var ids = [AudioObjectID](repeating: 0, count: Int(size) / MemoryLayout<AudioObjectID>.size)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &addr, 0, nil, &size, &ids) == noErr else { return [] }
        return ids.compactMap { id in
            var streams = address(kAudioDevicePropertyStreams, kAudioDevicePropertyScopeOutput)
            var streamSize: UInt32 = 0
            guard AudioObjectGetPropertyDataSize(id, &streams, 0, nil, &streamSize) == noErr, streamSize > 0 else { return nil }
            return Output(id: id, uid: string(id, kAudioDevicePropertyDeviceUID) ?? "",
                          name: string(id, kAudioObjectPropertyName) ?? "")
        }
    }

    static func uid(of id: AudioObjectID) -> String? { string(id, kAudioDevicePropertyDeviceUID) }

    private static func string(_ id: AudioObjectID, _ selector: AudioObjectPropertySelector) -> String? {
        var addr = address(selector)
        var value: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        guard AudioObjectGetPropertyData(id, &addr, 0, nil, &size, &value) == noErr else { return nil }
        return value?.takeRetainedValue() as String?
    }

    /// Bluetooth audio devices put the address in their UID ("38-18-4C-E9-EB-2C:output"); fall back to the name.
    static func match(address: String, name: String, in outputs: [Output]) -> AudioObjectID? {
        let dashed = normalizeAddress(address)
        let colon = dashed.replacingOccurrences(of: "-", with: ":")
        if let hit = outputs.first(where: { $0.uid.lowercased().contains(dashed) || $0.uid.lowercased().contains(colon) }) {
            return hit.id
        }
        return outputs.first(where: { $0.name == name })?.id
    }

    /// kAudioDevicePropertyDeviceIsRunningSomewhere: some process has an IO stream open on the device.
    static func isRunningSomewhere(_ id: AudioObjectID) -> Bool {
        var running: UInt32 = 0
        var size = UInt32(MemoryLayout<UInt32>.size)
        var addr = address(kAudioDevicePropertyDeviceIsRunningSomewhere)
        return AudioObjectGetPropertyData(id, &addr, 0, nil, &size, &running) == noErr && running != 0
    }

    static func isMuted(_ id: AudioObjectID) -> Bool? {
        var addr = address(kAudioDevicePropertyMute, kAudioDevicePropertyScopeOutput)
        guard AudioObjectHasProperty(id, &addr) else { return nil }
        var muted: UInt32 = 0
        var size = UInt32(MemoryLayout<UInt32>.size)
        guard AudioObjectGetPropertyData(id, &addr, 0, nil, &size, &muted) == noErr else { return nil }
        return muted != 0
    }

    @discardableResult
    static func setMuted(_ id: AudioObjectID, _ muted: Bool) -> Bool {
        var addr = address(kAudioDevicePropertyMute, kAudioDevicePropertyScopeOutput)
        guard AudioObjectHasProperty(id, &addr) else { return false }
        var settable: DarwinBoolean = false
        guard AudioObjectIsPropertySettable(id, &addr, &settable) == noErr, settable.boolValue else { return false }
        var value: UInt32 = muted ? 1 : 0
        return AudioObjectSetPropertyData(id, &addr, 0, nil, UInt32(MemoryLayout<UInt32>.size), &value) == noErr
    }
}

/// Mutes the current default output and remembers what to put back, per device Unpair muted it for.
/// The record is saved to disk, so a quit, crash or update never leaves the Mac muted for good.
@MainActor
final class OutputMuter {
    /// Key for the system volume fallback (outputs without a mute control).
    static let systemKey = "system-volume"

    struct Saved: Codable, Equatable {
        /// Mute state before Unpair touched this output.
        var wasMuted: Bool
        /// Devices (normalized addresses) whose rule muted it; restored when the last one is done.
        var holders: Set<String>
    }

    private let stateURL: URL
    /// Keyed by audio device UID, or `systemKey`.
    private(set) var saved: [String: Saved]

    init(stateURL: URL) {
        self.stateURL = stateURL
        let data = try? Data(contentsOf: stateURL)
        saved = data.flatMap { try? JSONDecoder().decode([String: Saved].self, from: $0) } ?? [:]
    }

    /// Devices Unpair currently holds a mute for.
    var holders: Set<String> { saved.values.reduce(into: Set()) { $0.formUnion($1.holders) } }

    func mute(for address: String) {
        let holder = normalizeAddress(address)
        defer { persist() }
        if let id = AudioDevices.defaultOutput(), let uid = AudioDevices.uid(of: id), let wasMuted = AudioDevices.isMuted(id) {
            hold(uid, wasMuted: wasMuted, by: holder)
            if AudioDevices.setMuted(id, true) { return }
        }
        // Devices without a mute control: fall back to the system volume.
        if saved[Self.systemKey] == nil {
            hold(Self.systemKey, wasMuted: Self.osascript("output muted of (get volume settings)") == "true", by: holder)
        } else {
            hold(Self.systemKey, wasMuted: false, by: holder)
        }
        _ = Self.osascript("set volume with output muted")
    }

    /// Puts back what `address` muted, once no other device still needs that output muted.
    /// Returns true when anything was restored or released.
    @discardableResult
    func restore(for address: String) -> Bool {
        let holder = normalizeAddress(address)
        let keys = saved.filter { $0.value.holders.contains(holder) }.map(\.key)
        guard !keys.isEmpty else { return false }
        for key in keys {
            saved[key]?.holders.remove(holder)
            if saved[key]?.holders.isEmpty == true, let entry = saved.removeValue(forKey: key) { put(key, back: entry.wasMuted) }
        }
        persist()
        return true
    }

    /// The user asked to unmute: put everything back.
    func restoreAll() {
        for (key, entry) in saved { put(key, back: entry.wasMuted) }
        saved.removeAll()
        persist()
    }

    /// The first holder records the state before Unpair; later holders only join.
    private func hold(_ key: String, wasMuted: Bool, by holder: String) {
        if saved[key] == nil { saved[key] = Saved(wasMuted: wasMuted, holders: []) }
        saved[key]?.holders.insert(holder)
    }

    private func put(_ key: String, back wasMuted: Bool) {
        if key == Self.systemKey {
            if !wasMuted { _ = Self.osascript("set volume without output muted") }
            return
        }
        if let out = AudioDevices.outputs().first(where: { $0.uid == key }) { AudioDevices.setMuted(out.id, wasMuted) }
    }

    private func persist() {
        do {
            if saved.isEmpty {
                if FileManager.default.fileExists(atPath: stateURL.path) { try FileManager.default.removeItem(at: stateURL) }
            } else {
                try FileManager.default.createDirectory(at: stateURL.deletingLastPathComponent(), withIntermediateDirectories: true)
                try JSONEncoder().encode(saved).write(to: stateURL, options: .atomic)
            }
        } catch {
            log.error("could not save mute state: \(error.localizedDescription, privacy: .public)")
        }
    }

    private static func osascript(_ script: String) -> String {
        let task = Process()
        let pipe = Pipe()
        task.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
        task.arguments = ["-e", script]
        task.standardOutput = pipe
        guard (try? task.run()) != nil else { return "" }
        task.waitUntilExit()
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        return String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
