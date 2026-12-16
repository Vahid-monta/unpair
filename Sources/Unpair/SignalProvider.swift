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
    /// From the last `current(...)`: apps with audio open on each connected audio device (macOS 14.2+).
    private(set) var audioHolders: [String: [AudioDevices.Holder]] = [:]
    /// Connected audio devices without a matching CoreAudio output: their rule uses the fallback signal.
    private(set) var unmatchedAudio: Set<String> = []

    /// `ignoredApps`: per device address, holder keys that do not count as playing.
    func current(devices: [DeviceSnapshot] = [], ignoredApps: [String: Set<String>] = [:], now: Date = Date()) -> SystemSignals {
        let comps = Calendar.current.dateComponents([.hour, .minute], from: now)
        var perDevice: [String: Bool] = [:]
        var holders: [String: [AudioDevices.Holder]] = [:]
        var unmatched = Set<String>()
        let outputs = AudioDevices.outputs()
        let processes = AudioDevices.processHolders()
        for d in devices where d.isConnected && d.kind == .audio {
            guard let id = AudioDevices.match(address: d.address, name: d.name, in: outputs) else {
                unmatched.insert(d.address)
                continue
            }
            if let processes {
                // Who has output running on this device; ignored apps do not count.
                let onDevice = processes.filter { $0.devices.contains(id) }.map(\.holder)
                holders[d.address] = onDevice
                let ignored = ignoredApps[d.address] ?? []
                perDevice[d.address] = onDevice.contains { !ignored.contains($0.key) }
            } else {
                perDevice[d.address] = AudioDevices.isRunningSomewhere(id)
            }
        }
        audioHolders = holders
        unmatchedAudio = unmatched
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

    /// An app with an output stream running.
    struct Holder: Hashable {
        let bundleID: String?
        let pid: pid_t
        let name: String
        /// What the ignore list stores: the bundle id, or the process name for command line tools.
        var key: String { bundleID ?? name }
    }

    /// Processes with output running and the devices they use, from the CoreAudio process objects.
    /// Nil before macOS 14.2, where those do not exist: callers fall back to DeviceIsRunningSomewhere.
    static func processHolders() -> [(holder: Holder, devices: Set<AudioObjectID>)]? {
        var addr = address(kAudioHardwarePropertyProcessObjectList)
        var size: UInt32 = 0
        let system = AudioObjectID(kAudioObjectSystemObject)
        guard AudioObjectGetPropertyDataSize(system, &addr, 0, nil, &size) == noErr else { return nil }
        var processes = [AudioObjectID](repeating: 0, count: Int(size) / MemoryLayout<AudioObjectID>.size)
        guard AudioObjectGetPropertyData(system, &addr, 0, nil, &size, &processes) == noErr else { return nil }
        return processes.compactMap { process in
            guard uint32(process, kAudioProcessPropertyIsRunningOutput) == 1 else { return nil }
            var devAddr = address(kAudioProcessPropertyDevices, kAudioObjectPropertyScopeOutput)
            var devSize: UInt32 = 0
            guard AudioObjectGetPropertyDataSize(process, &devAddr, 0, nil, &devSize) == noErr, devSize > 0 else { return nil }
            var devices = [AudioObjectID](repeating: 0, count: Int(devSize) / MemoryLayout<AudioObjectID>.size)
            guard AudioObjectGetPropertyData(process, &devAddr, 0, nil, &devSize, &devices) == noErr else { return nil }
            let pid = pid_t(bitPattern: uint32(process, kAudioProcessPropertyPID) ?? 0)
            let bundleID = string(process, kAudioProcessPropertyBundleID).flatMap { $0.isEmpty ? nil : $0 }
            return (Holder(bundleID: bundleID, pid: pid, name: displayName(pid: pid, bundleID: bundleID)), Set(devices))
        }
    }

    private static func uint32(_ id: AudioObjectID, _ selector: AudioObjectPropertySelector) -> UInt32? {
        var addr = address(selector)
        var value: UInt32 = 0
        var size = UInt32(MemoryLayout<UInt32>.size)
        return AudioObjectGetPropertyData(id, &addr, 0, nil, &size, &value) == noErr ? value : nil
    }

    /// "Google Chrome" for apps, the executable name for command line tools.
    private static func displayName(pid: pid_t, bundleID: String?) -> String {
        if pid > 0, let app = NSRunningApplication(processIdentifier: pid), let name = app.localizedName { return name }
        var buffer = [CChar](repeating: 0, count: 4 * Int(MAXPATHLEN))
        if pid > 0, proc_pidpath(pid, &buffer, UInt32(buffer.count)) > 0 {
            return URL(fileURLWithPath: String(cString: buffer)).lastPathComponent
        }
        return bundleID ?? "pid \(pid)"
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

/// Mutes the current default output and remembers each device's previous mute state so it can be restored.
@MainActor
final class OutputMuter {
    /// Previous mute state per audio device UID, recorded the first time Unpair mutes that device.
    private var previous: [String: Bool] = [:]
    private var usedAppleScript: Bool?

    var hasSavedState: Bool { !previous.isEmpty || usedAppleScript != nil }

    func mute() {
        if let id = AudioDevices.defaultOutput(), let uid = AudioDevices.uid(of: id), let wasMuted = AudioDevices.isMuted(id) {
            if previous[uid] == nil { previous[uid] = wasMuted }
            if AudioDevices.setMuted(id, true) { return }
        }
        // Devices without a mute control: fall back to the system volume.
        if usedAppleScript == nil { usedAppleScript = Self.osascript("output muted of (get volume settings)") == "true" }
        _ = Self.osascript("set volume with output muted")
    }

    /// Puts back the mute state each device had before Unpair touched it.
    func restore() {
        let outputs = AudioDevices.outputs()
        for (uid, wasMuted) in previous {
            if let out = outputs.first(where: { $0.uid == uid }) { AudioDevices.setMuted(out.id, wasMuted) }
        }
        previous.removeAll()
        if let wasMuted = usedAppleScript, !wasMuted { _ = Self.osascript("set volume without output muted") }
        usedAppleScript = nil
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
