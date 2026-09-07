import AppKit
import SwiftUI
import UserNotifications

final class AppDelegate: NSObject, NSApplicationDelegate, UNUserNotificationCenterDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        Benachrichtigung.anfragen()
        Benachrichtigung.registriereKategorien()
        UNUserNotificationCenter.current().delegate = self
    }

    func userNotificationCenter(_ center: UNUserNotificationCenter,
                                didReceive response: UNNotificationResponse,
                                withCompletionHandler completionHandler: @escaping () -> Void) {
        Benachrichtigung.actionHandler?(response)
        completionHandler()
    }
}

@main
struct IliasDownloaderApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @StateObject private var model = AppModel()

    var body: some Scene {
        WindowGroup(id: "main") {
            FachListeView()
                .environmentObject(model)
                .frame(minWidth: 820, minHeight: 520)
        }
        .windowStyle(.titleBar)
        .defaultSize(width: 1000, height: 640)
    }
}