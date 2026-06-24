//
//  NotificationManager.swift
//  Sprout
//
//  Thin wrapper around UserNotifications for the "needs water" alert.
//

import Foundation
import UserNotifications

@MainActor
final class NotificationManager: NSObject, UNUserNotificationCenterDelegate {
    static let shared = NotificationManager()

    private override init() {
        super.init()
        UNUserNotificationCenter.current().delegate = self
    }

    func requestAuthorization() {
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { granted, error in
            if let error {
                print("Notification authorization error: \(error)")
            }
            _ = granted
        }
    }

    func notifyNeedsWater(moisture: Int, threshold: Int, plant: String?) {
        let content = UNMutableNotificationContent()
        content.title = "🌱 Time to water \(plant ?? "your plant")"
        content.body = "Soil moisture is \(moisture)%, below your \(threshold)% threshold."
        content.sound = .default

        let request = UNNotificationRequest(
            identifier: UUID().uuidString,
            content: content,
            trigger: nil // deliver immediately
        )
        UNUserNotificationCenter.current().add(request)
    }

    // Show the banner even though Sprout runs as a menu-bar agent.
    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification
    ) async -> UNNotificationPresentationOptions {
        [.banner, .sound]
    }
}
