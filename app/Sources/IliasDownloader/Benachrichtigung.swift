import AppKit
import Foundation
import UserNotifications

/// macOS-Benachrichtigung. Im Vordergrund läuft die Banner-Unterdrückung
/// von UNUserNotificationCenter leer, deshalb wird dann ein AppleScript-
/// Banner genutzt, das zuverlässig erscheint.
enum Benachrichtigung {
    static func anfragen() {
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { _, _ in }
    }

    static func senden(titel: String, body: String) {
        if NSApp.isActive {
            benachrichtigeViaAppleScript(titel: titel, body: body)
        } else {
            benachrichtigeViaNotificationCenter(titel: titel, body: body)
        }
    }

    private static func benachrichtigeViaNotificationCenter(titel: String, body: String) {
        let content = UNMutableNotificationContent()
        content.title = titel
        content.body = body
        content.sound = .default
        let req = UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil)
        UNUserNotificationCenter.current().add(req)
    }

    private static func benachrichtigeViaAppleScript(titel: String, body: String) {
        let t = titel.replacingOccurrences(of: "\"", with: "\\\"")
        let b = body.replacingOccurrences(of: "\"", with: "\\\"")
        let script = "display notification \"\(b)\" with title \"\(t)\""
        guard let s = NSAppleScript(source: script) else { return }
        var err: NSDictionary?
        s.executeAndReturnError(&err)
    }
}