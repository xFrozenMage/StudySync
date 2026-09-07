import AppKit
import Foundation
import UserNotifications

/// macOS-Benachrichtigung. Im Vordergrund läuft die Banner-Unterdrückung
/// von UNUserNotificationCenter leer, deshalb wird dann ein AppleScript-
/// Banner genutzt, das zuverlässig erscheint.
/// Abgabe-Vorschläge nutzen immer UNUserNotificationCenter, weil dort
/// Aktionen ("In Erinnerungen") möglich sind.
enum Benachrichtigung {
    /// Wird vom AppDelegate gesetzt, wenn der Nutzer auf eine Aktion klickt.
    static var actionHandler: ((UNNotificationResponse) -> Void)?

    static func anfragen() {
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { _, _ in }
    }

    /// Kategorie mit "In Erinnerungen"-Aktion für Abgabetermin-Vorschläge.
    static func registriereKategorien() {
        let bestaetigen = UNNotificationAction(identifier: "BESTAETIGEN", title: "In Erinnerungen")
        let ignorieren = UNNotificationAction(identifier: "IGNORIEREN", title: "Ignorieren", options: [.destructive])
        let kategorie = UNNotificationCategory(
            identifier: "ABGABEN",
            actions: [bestaetigen, ignorieren],
            intentIdentifiers: [],
            options: []
        )
        UNUserNotificationCenter.current().setNotificationCategories([kategorie])
    }

    static func senden(titel: String, body: String) {
        if NSApp.isActive {
            benachrichtigeViaAppleScript(titel: titel, body: body)
        } else {
            benachrichtigeViaNotificationCenter(titel: titel, body: body)
        }
    }

    /// Vorschlag mit "In Erinnerungen"-Aktion (immer über das Notification Center,
    /// damit die Taste funktioniert). Auch im Vordergrund landen die Buttons dann
    /// in der Mitteilungszentrale; zusätzlich zeigt die Detailansicht sie an.
    static func sendeAbgabenVorschlag(titel: String, body: String, fachId: Int, quellen: [String]) {
        let content = UNMutableNotificationContent()
        content.title = titel
        content.body = body
        content.sound = .default
        content.categoryIdentifier = "ABGABEN"
        content.userInfo = ["fachId": fachId, "quellen": quellen]
        let req = UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil)
        UNUserNotificationCenter.current().add(req)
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