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

    /// Debug-Log (Datei) für die Benachrichtigungs-Zustellung.
    static var logPfad: URL? {
        didSet { logg("=== App gestartet ===") }
    }

    /// Vorschläge, die bis zur Interaktion des Nutzers sichtbar bleiben sollen.
    /// Wert = (Anzahl der bisherigen Wiedervorlagen, ursprünglicher Request).
    /// Der Request wird MITgespeichert, weil der Re-Add-Task nur EINMAL (beim
    /// ersten Vorschlag) gestartet wird – er darf für weitere Termine nicht
    /// fälschlich den Request/die Inhalte des ERSTEN Vorschlags wiederverwenden.
    /// Zugriffe laufen teils von Hintergrund-Tasks (`reAddTask`), teils vom Main-
    /// Thread (Notification-Callbacks) → Zugriff über eine serielle Queue synchronisieren.
    private static var beobachtete: [String: (zaehler: Int, request: UNNotificationRequest)] = [:]
    private static let beobachteteQueue = DispatchQueue(label: "de.studysync.beobachtete")
    private static var reAddTask: Task<Void, Never>?
    /// Maximal so viele stumme Wiedervorlagen pro Vorschlag, bis aufgegeben wird.
    private static let MAX_READD = 6

    /// Hält eine vorgeschlagene Abgabe sichtbar, bis sie per Aktion oder Dismiss
    /// abgeschlossen wurde. Bei Benachrichtigungsstil "Alerts" (Wecker-Verhalten,
    /// in den Systemeinstellungen einstellbar) bleibt die Benachrichtigung von
    /// sich aus stehen – dann ist kein Nachstücken nötig. Bei "Banners" (die
    /// verschwinden automatisch nach wenigen Sekunden) wird alle ~10 Sekunden
    /// erneut zugestellt.
    ///
    /// Wiedervorlagen (re-add) werden bewusst STUMM zugestellt (ohne Ton – sonst
    /// würde ein nicht klickbarer Banner unendlich oft mit Sound abfeuern) und
    /// auf eine maximale Anzahl begrenzt.
    static func halteSichtbarBisAbgeschlossen(_ req: UNNotificationRequest) {
        UNUserNotificationCenter.current().getNotificationSettings { settings in
            if settings.alertStyle == .alert {
                logg("persistenz: style=alert, kein re-add noetig")
                return
            }
            logg("persistenz: style=banner, re-add aktiv")
            beobachteteQueue.sync {
                beobachtete[req.identifier] = (0, req)
                guard reAddTask == nil else { return }
                reAddTask = Task {
                    while !Task.isCancelled {
                        try? await Task.sleep(nanoseconds: 10_000_000_000)
                        let aktuell = beobachteteQueue.sync { beobachtete }
                        for (id, eintrag) in aktuell {
                            guard eintrag.zaehler < MAX_READD else {
                                beobachteteQueue.sync { beobachtete[id] = nil }
                                continue
                            }
                            beobachteteQueue.sync {
                                if let alt = beobachtete[id] {
                                    beobachtete[id] = (alt.zaehler + 1, alt.request)
                                }
                            }
                            // Stumme Kopie des EIGENEN Requests: gleiche Inhalte,
                            // aber kein Ton.
                            let content = eintrag.request.content.mutableCopy() as! UNMutableNotificationContent
                            content.sound = nil
                            let stumm = UNNotificationRequest(identifier: eintrag.request.identifier,
                                                              content: content,
                                                              trigger: nil)
                            try? await UNUserNotificationCenter.current().add(stumm)
                            logg("re-add \(id)")
                        }
                    }
                }
            }
        }
    }

    static func notifikationAbgeschlossen(_ id: String) {
        beobachteteQueue.sync {
            beobachtete.removeValue(forKey: id)
            if beobachtete.isEmpty {
                reAddTask?.cancel()
                reAddTask = nil
            }
        }
    }
    /// Bricht das Wieder-Herstellen sichtbarer Vorschläge ab (z.B. wenn der
    /// Nutzer "Abgabetermine vorschlagen" in den Einstellungen ausschaltet).
    static func stoppePersistenz() {
        beobachteteQueue.sync {
            beobachtete.removeAll()
            reAddTask?.cancel()
            reAddTask = nil
        }
    }

    /// Bug 122: Das Log wird von Engine-Callbacks, Hintergrund-Tasks und dem
    /// Main-Thread gleichzeitig beschrieben – nur eine serielle Queue
    /// verhindert überlappende, verwaschene Zeilen. `sync`, damit beim
    /// Beenden keine letzten Zeilen in einer ausstehenden Async-Que liegen
    /// bleiben.
    private static let logQueue = DispatchQueue(label: "de.studysync.log")

    static func logg(_ s: String) {
        guard logPfad != nil else { return }
        let zeile = "[\(Date())] \(s)\n"
        logQueue.sync {
            guard let p = logPfad else { return }
            if let handle = try? FileHandle(forWritingTo: p) {
                handle.seekToEndOfFile()
                handle.write(Data(zeile.utf8))
                try? handle.close()
            } else {
                try? zeile.write(to: p, atomically: true, encoding: .utf8)
            }
        }
    }

    static func anfragen() {
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { granted, err in
            logg("anfragen granted=\(granted) err=\(err?.localizedDescription ?? "nil")")
        }
    }

    /// Kategorie mit "Vorschau"/"Hinzufügen"/"Bearbeiten"/"Löschen" für Abgabetermin-Vorschläge.
    static func registriereKategorien() {
        let vorschau = UNNotificationAction(identifier: "VORSCHAU", title: "Vorschau")
        let hinzufuegen = UNNotificationAction(identifier: "HINZUFUEGEN", title: "Hinzufügen")
        let bearbeiten = UNNotificationAction(identifier: "BEARBEITEN", title: "Bearbeiten")
        let loeschen = UNNotificationAction(identifier: "LOESCHEN", title: "Löschen", options: [.destructive])
        let kategorie = UNNotificationCategory(
            identifier: "ABGABEN",
            actions: [vorschau, hinzufuegen, bearbeiten, loeschen],
            intentIdentifiers: [],
            options: [.customDismissAction]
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
        guard AppEinstellungen.abgabenVorschlaege else {
            logg("Abgabe-Vorschlag unterdrückt (Einstellung aus): \(termin.titel)")
            return
        }
        let content = UNMutableNotificationContent()
        content.title = "Neue Abgabe: \(fach.name)"
        var body = "\(termin.titel)"
        if let hinweis = termin.hinweis {
            body += "\n⚠ \(hinweis)"
        }
        content.body = body
        if AppEinstellungen.benachrichtigungsTon {
            content.sound = .default
        }
        content.categoryIdentifier = "ABGABEN"
        content.userInfo = ["fachId": fach.id, "quelle": termin.quelle]
        let center = UNUserNotificationCenter.current()
        center.getNotificationSettings { settings in
            logg("sendeAbgabenVorschlag status=\(settings.authorizationStatus.rawValue) zwar: \(Bundle.main.bundleIdentifier ?? "?")")
        }
        let req = UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil)
        center.add(req) { err in
            if let err {
                logg("add Fehler: \(err.localizedDescription)")
            } else {
                logg("add ok \(req.identifier)")
            }
        }
        halteSichtbarBisAbgeschlossen(req)
    }

    private static func benachrichtigeViaNotificationCenter(titel: String, body: String) {
        let content = UNMutableNotificationContent()
        content.title = titel
        content.body = body
        content.sound = .default
        let req = UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil)
        UNUserNotificationCenter.current().add(req)
    }

    /// Pause (Sekunden), in der dieselbe Fehlerbenachrichtigung nicht erneut
    /// zugestellt wird (bzw. jede Fehlermeldung in diesem Fenster unterdrückt
    /// wird). Verhindert Benachrichtigungs-Spam im 30s-Auto-Sync-Takt.
    static let fehlerPause: TimeInterval = 30 * 60

    private static func benachrichtigeViaAppleScript(titel: String, body: String) {
        // AppleScript-String-Literale: Backslash und Anführungszeichen maskieren,
        // Zeilenumbrüche kollabieren (rohe Newlines in "..." brechen das Skript).
        let esc = { (s: String) -> String in
            s
                .replacingOccurrences(of: "\\", with: "\\\\")
                .replacingOccurrences(of: "\"", with: "\\\"")
                .replacingOccurrences(of: "\r\n", with: " ")
                .replacingOccurrences(of: "\n", with: " ")
                .replacingOccurrences(of: "\r", with: " ")
        }
        let t = esc(titel)
        let b = esc(body)
        let script = "display notification \"\(b)\" with title \"\(t)\""
        // Bug 113: Fehler dürfen nicht verschluckt werden – scheitert das
        // AppleScript (z. B. ohne Benachrichtigungs-Berechtigung), fällt die
        // Zustellung auf das UserNotification-Center zurück.
        guard let s = NSAppleScript(source: script) else {
            benachrichtigeViaNotificationCenter(titel: titel, body: body)
            return
        }
        var err: NSDictionary?
        s.executeAndReturnError(&err)
        if err != nil {
            logg("AppleScript-Benachrichtigung fehlgeschlagen: \(err?.description ?? "?")")
            benachrichtigeViaNotificationCenter(titel: titel, body: body)
        }
    }
}