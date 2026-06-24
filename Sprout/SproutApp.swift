//
//  SproutApp.swift
//  Sprout
//
//  Created by Sigurd Ljødal on 24/06/2026.
//

import SwiftUI
import AppKit

/// Used only to hook `applicationDidFinishLaunching`, which is the earliest
/// point at which the app is registered with the notification daemon. Requesting
/// notification authorization any earlier fails with UNErrorDomain Code=1.
final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        NotificationManager.shared.requestAuthorization()
    }
}

@main
struct SproutApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @StateObject private var store = SensorStore()

    var body: some Scene {
        MenuBarExtra {
            MenuView()
                .environmentObject(store)
        } label: {
            MenuBarLabel(store: store)
        }
        .menuBarExtraStyle(.window)
    }
}
