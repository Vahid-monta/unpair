import AppKit
import CoreAudio
import CoreGraphics
import Foundation
import IOKit
import IOKit.pwr_mgt
import UnpairCore

/// Reads machine state cheaply. Every call is a handful of IORegistry/CoreAudio lookups, no polling threads.
final class SignalProvider {
    /// Lock state from com.apple.screenIsLocked / screenIsUnlocked notifications, when we have seen one.
    var notifiedLocked: Bool?

    func current(now: Date = Date()) -> SystemSignals {
        let comps = Calendar.current.dateComponents([.hour, .minute], from: now)
        return SystemSignals(
            now: now,
            userIdleSeconds: userIdleSeconds(),
            audioPlaying: audioPlaying(),
            lidClosed: lidClosed(),
            screenLocked: screenLocked(),
            minuteOfDay: (comps.hour ?? 0) * 60 + (comps.minute ?? 0)
        )
    }

    // MARK: Idle

    /// IOHIDSystem HIDIdleTime (nanoseconds since the last HID event), falls back to CGEventSource.
    func userIdleSeconds() -> TimeInterval {
        let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("IOHIDSystem"))
        if service != 0 {
            defer { IOObjectRelease(service) }
            if let value = IORegistryEntryCreateCFProperty(service, "HIDIdleTime" as CFString, kCFAllocatorDefault, 0)?
                .takeRetainedValue() as? NSNumber {
                return value.doubleValue / 1_000_000_000
            }
        }
        let anyEvent = CGEventType(rawValue: ~0)!
        return CGEventSource.secondsSinceLastEventType(.hidSystemState, eventType: anyEvent)
    }

    // MARK: Audio

    func audioPlaying() -> Bool {
        defaultOutputIsRunning() || coreAudioHoldsAssertion()
    }

    /// kAudioDevicePropertyDeviceIsRunningSomewhere on the default output device.
    func defaultOutputIsRunning() -> Bool {
        guard let device = defaultOutputDevice() else { return false }
        var running: UInt32 = 0
        var size = UInt32(MemoryLayout<UInt32>.size)
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyDeviceIsRunningSomewhere,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain)
        let status = AudioObjectGetPropertyData(device, &address, 0, nil, &size, &running)
        return status == noErr && running != 0
    }

    /// coreaudiod takes a PreventUserIdleSystemSleep assertion with resource "audio-out" while audio plays
    /// (what `pmset -g assertions` shows).
    func coreAudioHoldsAssertion() -> Bool {
        var unmanaged: Unmanaged<CFDictionary>?
        guard IOPMCopyAssertionsByProcess(&unmanaged) == kIOReturnSuccess,
              let byPid = unmanaged?.takeRetainedValue() as? [AnyHashable: Any] else { return false }
        for (_, value) in byPid {
            guard let assertions = value as? [[String: Any]] else { continue }
            for a in assertions {
                let text = a.map { "\($0.key)=\($0.value)" }.joined(separator: " ").lowercased()
                if text.contains("audio-out") { return true }
            }
        }
        return false
    }

    func defaultOutputDevice() -> AudioObjectID? {
        var device = AudioObjectID(kAudioObjectUnknown)
        var size = UInt32(MemoryLayout<AudioObjectID>.size)
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultOutputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain)
        let status = AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &device)
        return status == noErr && device != kAudioObjectUnknown ? device : nil
    }

    // MARK: Lid and lock

    /// IOPMrootDomain AppleClamshellState.
    func lidClosed() -> Bool {
        let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("IOPMrootDomain"))
        guard service != 0 else { return false }
        defer { IOObjectRelease(service) }
        let value = IORegistryEntryCreateCFProperty(service, "AppleClamshellState" as CFString, kCFAllocatorDefault, 0)?
            .takeRetainedValue()
        return (value as? Bool) ?? false
    }

    func screenLocked() -> Bool {
        if let dict = CGSessionCopyCurrentDictionary() as? [String: Any],
           let locked = dict["CGSSessionScreenIsLocked"] as? Bool {
            return locked
        }
        return notifiedLocked ?? false
    }
}

/// Mutes the current default output. CoreAudio first, AppleScript `set volume` as fallback.
enum OutputMuter {
    static func mute() {
        if muteWithCoreAudio() { return }
        let task = Process()
        task.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
        task.arguments = ["-e", "set volume with output muted"]
        try? task.run()
        task.waitUntilExit()
    }

    private static func muteWithCoreAudio() -> Bool {
        guard let device = SignalProvider().defaultOutputDevice() else { return false }
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyMute,
            mScope: kAudioDevicePropertyScopeOutput,
            mElement: kAudioObjectPropertyElementMain)
        guard AudioObjectHasProperty(device, &address) else { return false }
        var settable: DarwinBoolean = false
        guard AudioObjectIsPropertySettable(device, &address, &settable) == noErr, settable.boolValue else { return false }
        var muted: UInt32 = 1
        return AudioObjectSetPropertyData(device, &address, 0, nil, UInt32(MemoryLayout<UInt32>.size), &muted) == noErr
    }
}
