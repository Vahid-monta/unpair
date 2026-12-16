import Foundation
import IOBluetooth
import os
import UnpairCore

let log = Logger(subsystem: "io.github.vahid-almasi.unpair", category: "unpair")

/// Thin wrapper over IOBluetooth: paired devices, connect notifications, verified disconnect and reconnect.
/// Only ever touches single device links; Unpair never switches the Bluetooth radio off.
@MainActor
final class BluetoothService: NSObject {
    private var connectNotification: IOBluetoothUserNotification?
    private var disconnectNotifications: [String: IOBluetoothUserNotification] = [:]
    private var onChange: ((String) -> Void)?

    func pairedDevices() -> [DeviceSnapshot] {
        guard let list = IOBluetoothDevice.pairedDevices() as? [IOBluetoothDevice] else { return [] }
        return list.compactMap { device in
            guard let address = device.addressString else { return nil }
            return DeviceSnapshot(
                address: address,
                name: device.nameOrAddress ?? address,
                kind: DeviceKind.from(classOfDevice: device.classOfDevice),
                isConnected: device.isConnected(),
                isLowEnergyOnly: DeviceKind.isLikelyLowEnergyOnly(classOfDevice: device.classOfDevice),
                inputRole: InputRole.from(classOfDevice: device.classOfDevice)
            )
        }
        .sorted { lhs, rhs in
            if lhs.isLowEnergyOnly != rhs.isLowEnergyOnly { return !lhs.isLowEnergyOnly }
            if lhs.isConnected != rhs.isConnected { return lhs.isConnected }
            return lhs.name.localizedCaseInsensitiveCompare(rhs.name) == .orderedAscending
        }
    }

    /// Calls `handler` with the device address whenever a Bluetooth device connects or disconnects.
    func observeConnections(_ handler: @escaping (String) -> Void) {
        onChange = handler
        connectNotification?.unregister()
        connectNotification = IOBluetoothDevice.register(forConnectNotifications: self,
                                                         selector: #selector(deviceConnected(_:device:)))
    }

    @objc private func deviceConnected(_ note: IOBluetoothUserNotification, device: IOBluetoothDevice) {
        guard let address = device.addressString else { return }
        log.info("connect notification: \(device.nameOrAddress ?? address, privacy: .public)")
        let key = normalizeAddress(address)
        // Per-device disconnect notifications only exist for a live connection: register on each connect.
        disconnectNotifications[key]?.unregister()
        disconnectNotifications[key] = device.register(forDisconnectNotification: self,
                                                       selector: #selector(deviceDisconnected(_:device:)))
        onChange?(key)
    }

    @objc private func deviceDisconnected(_ note: IOBluetoothUserNotification, device: IOBluetoothDevice) {
        guard let address = device.addressString else { return }
        log.info("disconnect notification: \(device.nameOrAddress ?? address, privacy: .public)")
        let key = normalizeAddress(address)
        disconnectNotifications.removeValue(forKey: key)?.unregister()
        onChange?(key)
    }

    private func device(_ address: String) -> IOBluetoothDevice? {
        IOBluetoothDevice(addressString: normalizeAddress(address))
    }

    /// `closeConnection()` returns before the link is really gone, so poll `isConnected()` for about
    /// 5 seconds and retry once if the device is still there.
    func disconnect(_ address: String) async -> Bool {
        guard let d = device(address) else { return false }
        let name = d.nameOrAddress ?? address
        for attempt in 1...2 {
            if !d.isConnected() { return true }
            let result = d.closeConnection()
            log.notice("closeConnection(\(name, privacy: .public)) attempt \(attempt) returned \(result)")
            for _ in 0..<10 {
                try? await Task.sleep(nanoseconds: 500_000_000)
                if !d.isConnected() {
                    log.notice("\(name, privacy: .public) disconnected")
                    return true
                }
            }
            log.notice("\(name, privacy: .public) still connected after attempt \(attempt)")
        }
        return !d.isConnected()
    }

    func reconnect(_ address: String) -> Bool {
        guard let d = device(address) else { return false }
        if d.isConnected() { return true }
        let result = d.openConnection()
        log.notice("openConnection(\(d.nameOrAddress ?? address, privacy: .public)) returned \(result)")
        return result == kIOReturnSuccess
    }
}
