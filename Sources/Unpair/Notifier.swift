import Foundation
import UnpairCore
import UserNotifications

/// Optional notifications when a rule disconnects a device, with Reconnect and Pause actions.
/// Off by default; turned on in Settings > General.
enum Notifier {
    static let category = "unpair.disconnected"
    static let reconnectAction = "unpair.reconnect"
    static let pauseAction = "unpair.pause1h"

    /// Registers the actions; called once at launch.
    static func registerCategory() {
        let reconnect = UNNotificationAction(identifier: reconnectAction, title: "Reconnect")
        let pause = UNNotificationAction(identifier: pauseAction, title: "Pause 1 Hour")
        UNUserNotificationCenter.current().setNotificationCategories([
            UNNotificationCategory(identifier: category, actions: [reconnect, pause], intentIdentifiers: []),
        ])
    }

    static func requestAuthorization() {
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert]) { granted, error in
            if let error { log.error("notification permission: \(error.localizedDescription, privacy: .public)") }
            log.notice("notification permission granted: \(granted)")
        }
    }

    static func post(name: String, address: String, reason: String) {
        let content = UNMutableNotificationContent()
        content.title = "Disconnected \(name)"
        content.body = reason.prefix(1).uppercased() + reason.dropFirst()
        content.categoryIdentifier = category
        content.userInfo = ["address": address]
        // One notification per device: a newer drop replaces the older one.
        let request = UNNotificationRequest(identifier: "drop-\(address)", content: content, trigger: nil)
        UNUserNotificationCenter.current().add(request) { error in
            if let error { log.error("notification: \(error.localizedDescription, privacy: .public)") }
        }
    }
}
