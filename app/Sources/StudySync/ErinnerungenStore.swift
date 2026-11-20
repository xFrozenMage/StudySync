import AppKit
import ApplicationServices
import EventKit
import Foundation

/// Legt bestätigte Abgabetermine in der Erinnerungen-App an (EventKit).
final class ErinnerungenStore {
    static let shared = ErinnerungenStore()
    private let store = EKEventStore()

    /// Fragt die Reminders-Berechtigung proaktiv im Vordergrund an (beim App-Start),
    /// damit der Dialog sichtbar wird – nicht erst beim Klick auf die Notification-Aktion.
    func voranmelden() {
        let status = EKEventStore.authorizationStatus(for: .reminder)
        Benachrichtigung.logg("voranmelden remiders status=\(status.rawValue)")
        guard status == .notDetermined else {
            if status == .denied {
                Benachrichtigung.logg("Reminders-Zugriff ist in den Systemeinstellungen verweigert")
            }
            return
        }
        store.requestFullAccessToReminders { granted, error in
            Benachrichtigung.logg("voranmelden granted=\(granted) err=\(error?.localizedDescription ?? "nil")")
        }
    }

    /// Ziel-Liste für neue Erinnerungen: Erst die in den Einstellungen gewählte
    /// Liste (falls vorhanden), sonst die bisherige Vorliebe „Uni Aufgaben“,
    /// sonst die System-Standardliste. Nur im Notfall die erste verfügbare.
    private func zielKalender() -> EKCalendar? {
        let alle = store.calendars(for: .reminder)
        if let id = AppEinstellungen.erinnerungenListeId,
           alle.contains(where: { $0.calendarIdentifier == id }) {
            return store.calendar(withIdentifier: id)
        }
        if let uni = alle.first(where: { $0.title.caseInsensitiveCompare("Uni Aufgaben") == .orderedSame }) {
            return uni
        }
        if let standard = store.defaultCalendarForNewReminders() {
            return standard
        }
        return alle.first
    }

    /// Alle Erinnerungs-Listen (Kalender), sortiert nach Titel – für die
    /// Listen-Auswahl in den Einstellungen.
    func verfuegbareListen() -> [(id: String, titel: String)] {
        store.calendars(for: .reminder)
            .map { ($0.calendarIdentifier, $0.title) }
            .sorted { $0.titel.localizedCaseInsensitiveCompare($1.titel) == .orderedAscending }
    }

    /// `aktiviereApp`: Beim Klick auf eine Benachrichtigung muss die App nach
    /// vorn, damit der Berechtigungsdialog sichtbar wird. Beim automatischen
    /// Anlegen nach einem Sync darf sie das NICHT – der Scan läuft im
    /// Hintergrund und würde den Nutzer sonst aus seiner Arbeit holen.
    /// `fertig` meldet, ob die Erinnerung wirklich gespeichert wurde (für die
    /// Rückmeldung im automatischen Modus).
    func bestaetige(termin: Abgabetermin, fachName: String, hinweisDatum: String,
                    aktiviereApp: Bool = true, fertig: ((Bool) -> Void)? = nil) {
        let status = EKEventStore.authorizationStatus(for: .reminder)
        Benachrichtigung.logg("Erinnerung anlegen: authStatus=\(status.rawValue) termin=\(termin.titel)")
        // App in den Vordergrund bringen, damit der Berechtigungsdialog erscheint
        // (App läuft bei einer Notification-Aktion sonst im Hintergrund).
        if aktiviereApp { NSApp.activate(ignoringOtherApps: true) }
        store.requestFullAccessToReminders { [weak self] granted, err in
            DispatchQueue.main.async {
                guard let self else { return }
                Benachrichtigung.logg("erinnerungen-Zugriff granted=\(granted) err=\(err?.localizedDescription ?? "nil")")
                guard granted else {
                    Benachrichtigung.logg("Erinnerungen-Zugriff verweigert")
                    fertig?(false)
                    return
                }
                let er = EKReminder(eventStore: self.store)
                er.title = "\(fachName): \(hinweisDatum)"
                er.notes = "Abgabe-Quelle: \(termin.quelle)"
                if let d = termin.datum {
                    let cal = Calendar.autoupdatingCurrent
                    // Vorwarnzeit aus den Einstellungen: Die Erinnerung wird um
                    // diese Tage VOR die eigentliche Abgabefrist gelegt, damit
                    // genug Puffer bleibt. 0 = exakt zur Frist.
                    let vorlauf = max(0, AppEinstellungen.abgabeVorwarnzeitTage)
                    let faellig = cal.date(byAdding: .day, value: -vorlauf, to: d) ?? d
                    let comps = cal.dateComponents([.year, .month, .day, .hour, .minute], from: faellig)
                    er.dueDateComponents = comps
                    er.startDateComponents = comps
                    // Fälligkeits-Alarm, damit macOS zur Vorwarnzeit einen Systemalarm auslöst.
                    er.addAlarm(EKAlarm(absoluteDate: faellig))
                    if vorlauf > 0 {
                        er.notes = "Abgabe-Quelle: \(termin.quelle)\nFrist: \(hinweisDatum) – Erinnerung \(vorlauf) Tag(e) vorher."
                    }
                }
                if let kalender = self.zielKalender() {
                    er.calendar = kalender
                }
                do {
                    try self.store.save(er, commit: true)
                    Benachrichtigung.logg("Erinnerung gespeichert: „\(er.title ?? "")“, Kalender „\(er.calendar?.title ?? "?")“")
                    fertig?(true)
                } catch {
                    Benachrichtigung.logg("Erinnerung konnte nicht gespeichert werden: \(error)")
                    fertig?(false)
                }
            }
        }
    }

    func oeffneErinnerungen() {
        NSWorkspace.shared.open(URL(fileURLWithPath: "/System/Applications/Reminders.app"))
    }

    /// Öffnet die Erinnerungen-App mit dem "Neue Erinnerung"-Editiermenü (Cmd+N)
    /// und trägt Titel sowie Fälligkeit vor ein. Erfordert einmalig die
    /// Bedienungshilfen-Freigabe (AppleScript/System Events).
    func oeffneNeueErinnerung(titel: String, datum: String) {
        Benachrichtigung.logg("oeffneNeueErinnerung titel=\(titel) datum=\(datum)")
        // App in den Vordergrund holen, damit der Bedienungshilfen-Dialog erscheint
        // (beim Aktion-Klick läuft die App sonst im Hintergrund).
        NSApp.activate(ignoringOtherApps: true)
        let promptKey = kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String
        let opts = [promptKey: true] as CFDictionary
        guard AXIsProcessTrustedWithOptions(opts) else {
            Benachrichtigung.logg("oeffneNeueErinnerung: Bedienungshilfen fehlt – Dialog gezeigt, bitte erlauben und erneut klicken")
            return
        }
        oeffneErinnerungen()
        let esc = { (s: String) -> String in
            s.replacingOccurrences(of: "\\", with: "\\\\")
             .replacingOccurrences(of: "\"", with: "\\\"")
             .replacingOccurrences(of: "\r\n", with: " ")
             .replacingOccurrences(of: "\n", with: " ")
             .replacingOccurrences(of: "\r", with: " ")
        }
        let escapierterTitel = esc(titel)
        let escapiertesDatum = esc(datum)
            let script = """
            tell application "Reminders" to activate
            delay 0.7
            tell application "System Events"
                keystroke "n" using command down
                delay 1.0
                keystroke "\(escapierterTitel)"
                delay 0.3
                set dfeld to missing value
                try
                    tell process "Reminders"
                        repeat with w in windows
                            repeat with b in (buttons of w)
                                set bn to ""
                                try
                                    set bn to (name of b)
                                end try
                                -- Feldname ist sprachabhängig: "Fällig" (de) / "Due" (en) …
                                if bn contains "ällig" or bn contains "due" then
                                    set dfeld to b
                                    exit repeat
                                end if
                            end repeat
                            if dfeld is not missing value then exit repeat
                        end repeat
                    end tell
                end try
                if dfeld is not missing value then
                    click dfeld
                    delay 0.5
                    keystroke "\(escapiertesDatum)"
                    delay 0.3
                    key code 36
                end if
            end tell
            """
        guard let s = NSAppleScript(source: script) else {
            Benachrichtigung.logg("oeffneNeueErinnerung: Skript nicht erzeugbar")
            return
        }
        var err: NSDictionary?
        s.executeAndReturnError(&err)
        if let err {
            Benachrichtigung.logg("oeffneNeueErinnerung: AppleScript-Fehler \(err)")
        } else {
            Benachrichtigung.logg("oeffneNeueErinnerung: Skript ausgefuehrt (Fälligkeit best effort)")
        }
    }
}