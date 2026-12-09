import Foundation
import IOBluetooth
import UnpairCore

/// Thin wrapper over IOBluetooth for paired devices, connection state and disconnect/reconnect.
final class BluetoothService {
    func pairedDevices() -> [DeviceSnapshot] {
        guard let list = IOBluetoothDevice.pairedDevices() as? [IOBluetoothDevice] else { return [] }
        return list.compactMap { device in
            guard let address = device.addressString else { return nil }
            return DeviceSnapshot(
                address: address,
                name: device.nameOrAddress ?? address,
                kind: DeviceKind.from(classOfDevice: device.classOfDevice),
                isConnected: device.isConnected()
            )
        }
        .sorted { lhs, rhs in
            if lhs.isConnected != rhs.isConnected { return lhs.isConnected }
            return lhs.name.localizedCaseInsensitiveCompare(rhs.name) == .orderedAscending
        }
    }

    private func device(_ address: String) -> IOBluetoothDevice? {
        IOBluetoothDevice(addressString: normalizeAddress(address))
    }

    /// Closes the baseband connection, same as `blueutil --disconnect`.
    @discardableResult
    func disconnect(_ address: String) -> Bool {
        guard let d = device(address) else { return false }
        if !d.isConnected() { return true }
        return d.closeConnection() == kIOReturnSuccess
    }

    @discardableResult
    func reconnect(_ address: String) -> Bool {
        guard let d = device(address) else { return false }
        if d.isConnected() { return true }
        return d.openConnection() == kIOReturnSuccess
    }

    func isConnected(_ address: String) -> Bool {
        device(address)?.isConnected() ?? false
    }
}
