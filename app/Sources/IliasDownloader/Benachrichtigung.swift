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

    /// Kategorie mit "Hinzufügen"/"Löschen" für Abgabetermin-Vorschläge.
    static func registriereKategorien() {
        let hinzufuegen = UNNotificationAction(identifier: "HINZUFUEGEN", title: "Hinzufügen")
        let loeschen = UNNotificationAction(identifier: "LOESCHEN", title: "Löschen", options: [.destructive])
        let kategorie = UNNotificationCategory(
            identifier: "ABGABEN",
            actions: [hinzufuegen, loeschen],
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

    /// Vorschlag für EINE Abgabe mit "Hinzufügen"/"Löschen" (immer über das
    /// Notification Center, damit die Aktionen funktionieren).
    static func sendeAbgabenVorschlag(fach: Fach, termin: Abgabetermin) {
        let content = UNMutableNotificationContent()
        content.title = "Neue Abgabe: \(fach.name)"
        var body = "\(termin.titel)"
        if let hinweis = termin.hinweis {
            body += "\n⚠ \(hinweis)"
        }
        content.body = body
        content.sound = .default
        content.categoryIdentifier = "ABGABEN"
        content.userInfo = ["fachId": fach.id, "quelle": termin.quelle]
        let req = UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil)
        UNUserNotificationCenter.current().add(req)
        // Wenn die App im Vordergrund ist, zeigt macOS kein Banner – dann zusätzlich
        // einen AppleScript-Banner werfen. Die Aktionen bleiben über die Mitteilungszentrale nutzbar.
        if NSApp.isActive {
            benachrichtigeViaAppleScript(titel: content.title, body: content.body)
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