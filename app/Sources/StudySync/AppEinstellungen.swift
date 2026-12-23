import AppKit
import Foundation
import ServiceManagement

/// Zentrale App-Einstellungen (UserDefaults). Standard: alles empfohlen aktiv.
enum AppEinstellungen {
    private static let defaults = UserDefaults.standard

    /// Abgabe-Vorschläge über das Notification Center versenden.
    static var abgabenVorschlaege: Bool {
        get { defaults.object(forKey: "abgabenVorschlaege") == nil ? true : defaults.bool(forKey: "abgabenVorschlaege") }
        set {
            defaults.set(newValue, forKey: "abgabenVorschlaege")
            if !newValue {
                Benachrichtigung.stoppePersistenz()
            }
        }
    }

    /// Ton bei Benachrichtigungen abspielen.
    static var benachrichtigungsTon: Bool {
        get { defaults.object(forKey: "benachrichtigungsTon") == nil ? true : defaults.bool(forKey: "benachrichtigungsTon") }
        set { defaults.set(newValue, forKey: "benachrichtigungsTon") }
    }

    /// Einzelne Notification-Typen, die der Nutzer wahlweise abschalten kann.
    /// Standard ist jeweils TRUE (alles empfohlen aktiv). Sie greifen, solange
    /// die Dynamische Insel ausgeschaltet ist – mit Insel erscheinen die
    /// Meldungen an der Notch.
    /// „Sync abgeschlossen“, wenn ein Sync fehlerfrei durchlief.
    /// („Sync fehlgeschlagen“ ist bewusst nicht abschaltbar.)
    static var benachrichtigeSyncAbgeschlossen: Bool {
        get { defaults.object(forKey: "benachrichtigeSyncAbgeschlossen") == nil ? true : defaults.bool(forKey: "benachrichtigeSyncAbgeschlossen") }
        set { defaults.set(newValue, forKey: "benachrichtigeSyncAbgeschlossen") }
    }

    /// „<Blatt> aktualisiert“ (Silent Update: Dozent hat Datei ersetzt).
    static var benachrichtigeBlattAktualisiert: Bool {
        get { defaults.object(forKey: "benachrichtigeBlattAktualisiert") == nil ? true : defaults.bool(forKey: "benachrichtigeBlattAktualisiert") }
        set { defaults.set(newValue, forKey: "benachrichtigeBlattAktualisiert") }
    }

    /// „Drop & Ask“: Dateien aufs Menüleisten-Icon ziehen, um sie einem Fach
    /// zuzuordnen. Standard: an. Greift, solange die Dynamische Insel aus ist.
    static var dropAndAskAktiv: Bool {
        get { defaults.object(forKey: "dropAndAskAktiv") == nil ? true : defaults.bool(forKey: "dropAndAskAktiv") }
        set { defaults.set(newValue, forKey: "dropAndAskAktiv") }
    }

    /// Automatischer Sync richtet sich direkt nach den Zeitplänen der einzelnen
    /// Fächer. Der Hauptschalter hier schaltet die Hintergrund-Automatik global
    /// ab, ohne die Zeitpläne der Fächer zu verlieren.
    static var autoSyncAktiv: Bool {
        get { defaults.object(forKey: "autoSyncAktiv") == nil ? true : defaults.bool(forKey: "autoSyncAktiv") }
        set { defaults.set(newValue, forKey: "autoSyncAktiv") }
    }

    /// Server-Schonung: vergrößert den Mindestabstand zwischen zwei Anfragen an
    /// denselben Uni-Server. Standard: an (1,5 s statt 0,5 s).
    static var serverSchonung: Bool {
        get { defaults.object(forKey: "serverSchonung") == nil ? true : defaults.bool(forKey: "serverSchonung") }
        set { defaults.set(newValue, forKey: "serverSchonung") }
    }

    /// Mindestabstand in Sekunden, der dem Backend als Env-Variable mitgegeben wird.
    static var serverAbstandSekunden: Double { serverSchonung ? 1.5 : 0.5 }

    /// Früheste Neubewertung eines Faches in Stunden (Prüf-Intervall).
    static var pruefIntervallStunden: Int {
        get { defaults.object(forKey: "pruefIntervallStunden") == nil ? 3 : defaults.integer(forKey: "pruefIntervallStunden") }
        set { defaults.set(newValue, forKey: "pruefIntervallStunden") }
    }

    /// Umgebungsvariablen, mit denen die Engine-Regler an `run.py` übergeben
    /// werden. Der Wert gilt für alle Subprozesse (auch die darin gestarteten
    /// Playwright-Läufe), weil sie die Umgebung erben.
    static var engineReglerUmgebung: [String: String] {
        [
            "STUDYSYNC_LIMITER_ABSTAND_S": String(serverAbstandSekunden),
            "STUDYSYNC_PRUEFABSTAND_S": String(pruefIntervallStunden * 3600),
        ]
    }

    /// Archivierte Fächer in der Seitenleiste komplett ausblenden statt
    /// eingeklappt anzuzeigen. Standard: aus (Archiv bleibt sichtbar).
    static var archivierteAusblenden: Bool {
        get { defaults.bool(forKey: "archivierteAusblenden") }
        set { defaults.set(newValue, forKey: "archivierteAusblenden") }
    }

    /// Semester-Zeitstrahl (Timeline) in den Fach-Details anzeigen.
    static var timelineAnzeigen: Bool {
        get { defaults.object(forKey: "timelineAnzeigen") == nil ? true : defaults.bool(forKey: "timelineAnzeigen") }
        set { defaults.set(newValue, forKey: "timelineAnzeigen") }
    }

    // MARK: - Dashboard-Karten

    /// Karte „Letzter Sync“ auf dem Dashboard anzeigen.
    static var dashboardSyncKarte: Bool {
        get { defaults.object(forKey: "dashboardSyncKarte") == nil ? true : defaults.bool(forKey: "dashboardSyncKarte") }
        set { defaults.set(newValue, forKey: "dashboardSyncKarte") }
    }

    /// Karte „Nächster Auto-Sync“ auf dem Dashboard anzeigen.
    static var dashboardAutoSyncKarte: Bool {
        get { defaults.object(forKey: "dashboardAutoSyncKarte") == nil ? true : defaults.bool(forKey: "dashboardAutoSyncKarte") }
        set { defaults.set(newValue, forKey: "dashboardAutoSyncKarte") }
    }

    /// Karte „Statistik“ auf dem Dashboard anzeigen.
    static var dashboardStatistikKarte: Bool {
        get { defaults.object(forKey: "dashboardStatistikKarte") == nil ? true : defaults.bool(forKey: "dashboardStatistikKarte") }
        set { defaults.set(newValue, forKey: "dashboardStatistikKarte") }
    }

    /// Karte „Nächste Abgabefristen“ auf dem Dashboard anzeigen.
    static var dashboardAbgabenKarte: Bool {
        get { defaults.object(forKey: "dashboardAbgabenKarte") == nil ? true : defaults.bool(forKey: "dashboardAbgabenKarte") }
        set { defaults.set(newValue, forKey: "dashboardAbgabenKarte") }
    }

    /// True, wenn diese Kopie an einem echten Installationsort liegt
    /// (`/Applications` oder `~/Applications`).
    ///
    /// Build- und Testkopien (z. B. `app/build/StudySync.app` oder ein
    /// temporärer SwiftPM-Build) dürfen sich NIE als Anmeldeobjekt eintragen:
    /// Sie werden bei jedem Build neu erzeugt und haben dann eine andere
    /// Identität. macOS hielte sie nach jedem Neustart für eine neue App und
    /// würde erneut alle Ordner-, Erinnerungs- und Benachrichtigungs-
    /// Berechtigungen abfragen. Genau das passierte, wenn neben der
    /// installierten App auch eine Build-Kopie beim Anmelden startete.
    static var laeuftAusInstallation: Bool {
        let pfad = Bundle.main.bundleURL.standardizedFileURL.resolvingSymlinksInPath().path
        let home = FileManager.default.homeDirectoryForCurrentUser
            .standardizedFileURL.resolvingSymlinksInPath().path
        return pfad == "/Applications/StudySync.app"
            || pfad == "\(home)/Applications/StudySync.app"
    }

    /// Beim Anmelden im Hintergrund starten (Login-Item über SMAppService).
    /// Basiert auf der NUTZER-ABSICHT (Standard: an), nicht auf dem Live-
    /// Systemstatus – so ist die Einstellung auf jedem Rechner nach der
    /// Installation standardmäßig aktiviert, bis sie explizit abgeschaltet wird.
    static var beimAnmeldenStarten: Bool {
        get {
            let key = loginItemManuellAusKey
            guard defaults.object(forKey: key) != nil else { return true } // Standard: an
            return !defaults.bool(forKey: key)
        }
        set {
            // Merkt sich eine EXPLIZITE Nutzer-Entscheidung: nur dann wird die
            // Auto-Registrierung (stellSicherLoginItem) beim nächsten Start NICHT
            // erneut erzwungen.
            defaults.set(!newValue, forKey: loginItemManuellAusKey)
            // Build-/Testkopien nie als Anmeldeobjekt registrieren.
            guard laeuftAusInstallation else { return }
            do {
                switch (newValue, SMAppService.mainApp.status) {
                case (true, .notRegistered), (true, .notFound):
                    try SMAppService.mainApp.register()
                case (true, .requiresApproval):
                    oeffneAnmeldeobjekteEinstellungen()
                case (false, .enabled):
                    try SMAppService.mainApp.unregister()
                default:
                    break
                }
            } catch {
                print("Login-Item-Fehler: \(error.localizedDescription)")
            }
        }
    }

    /// Ob das Willkommensfenster beim allerersten Start schon gezeigt wurde.
    /// Danach bleibt es für immer weg (auch über Neuinstallationen hinweg).
    static var erststartErledigt: Bool {
        get { defaults.bool(forKey: "erststartErledigt") }
        set { defaults.set(newValue, forKey: "erststartErledigt") }
    }

    private static let loginItemManuellAusKey = "loginItemManuellAus"

    // MARK: - Zugangsdaten je Quelle

    /// Benutzername je Quelle (nicht geheim → UserDefaults). Schlüssel: die
    /// Quellen-Kennung, z. B. "quellenBenutzerIlias".
    static func quellenBenutzer(_ quelle: String) -> String {
        defaults.string(forKey: "quellenBenutzer.\(quelle)") ?? ""
    }

    static func setzeQuellenBenutzer(_ benutzer: String, quelle: String) {
        let key = "quellenBenutzer.\(quelle)"
        let wert = benutzer.trimmingCharacters(in: .whitespaces)
        if wert.isEmpty {
            defaults.removeObject(forKey: key)
        } else {
            defaults.set(wert, forKey: key)
        }
    }

    /// Ist für diese Quelle ein Passwort hinterlegt? Der Schlüsselbund ist die
    /// Wahrheitsquelle – in den Einstellungen steht nur der Benutzername.
    static func hatQuellenPasswort(_ quelle: String) -> Bool {
        Schluesselbund.hatPasswort(fuer: quelle, benutzer: quellenBenutzer(quelle))
    }

    

    /// Reiter, den das Einstellungsfenster beim nächsten Öffnen zeigen soll.
    ///
    /// Nötig, weil die Notification „Anmeldungen öffnen“ auch dann kommt, wenn
    /// das Fenster noch gar nicht existiert – dann ginge sie ins Leere. Der
    /// Wunsch steht deshalb hier, bis das Fenster ihn gelesen hat.
    static var wunschReiter: Int? {
        get {
            let wert = defaults.integer(forKey: "wunschReiter")
            return wert == 0 ? nil : wert
        }
        set {
            if let newValue, newValue > 0 {
                defaults.set(newValue, forKey: "wunschReiter")
            } else {
                defaults.removeObject(forKey: "wunschReiter")
            }
        }
    }

    /// Neue Übungsblätter ohne Rückfrage in Apples Erinnerungen-App eintragen.
    ///
    /// Aus (bisheriges Verhalten): Die Benachrichtigung bietet „Hinzufügen“ an,
    /// der Termin wird erst nach dem Klick angelegt. An (Standard): Der Termin
    /// landet direkt in der Erinnerungs-Liste, die Benachrichtigung meldet nur
    /// noch, dass die Erinnerung angelegt wurde.
    static var abgabeAutomatischErinnerung: Bool {
        get { defaults.object(forKey: "abgabeAutomatischErinnerung") == nil ? true : defaults.bool(forKey: "abgabeAutomatischErinnerung") }
        set { defaults.set(newValue, forKey: "abgabeAutomatischErinnerung") }
    }

    /// Vorwarnzeit für Abgabe-Erinnerungen in Tagen (1 = Vortag, 2 = 2 Tage vorher, 3 = 3 Tage vorher).
    static var abgabeVorwarnzeitTage: Int {
        get { defaults.object(forKey: "abgabeVorwarnzeitTage") == nil ? 1 : defaults.integer(forKey: "abgabeVorwarnzeitTage") }
        set { defaults.set(newValue, forKey: "abgabeVorwarnzeitTage") }
    }

    /// Kalender-ID der Erinnerungen-Liste, in der bestätigte Abgabe-Termine
    /// angelegt werden. nil = Systemstandard (bzw. bisheriges Verhalten:
    /// „Uni Aufgaben“ falls vorhanden).
    static var erinnerungenListeId: String? {
        get { defaults.string(forKey: "erinnerungenListeId") }
        set {
            if let v = newValue, !v.isEmpty {
                defaults.set(v, forKey: "erinnerungenListeId")
            } else {
                defaults.removeObject(forKey: "erinnerungenListeId")
            }
        }
    }

    /// Breite der Fächer-Seitenleiste (Standard: 232 pt). Ist die Breite,
    /// mit der die Seitenleiste beim Start des Hauptfensters aufgeht;
    /// manuelles Ziehen während der Sitzung bleibt davon unberührt.
    static var seitenleistenBreite: CGFloat {
        get {
            let raw = defaults.double(forKey: "seitenleistenBreite")
            let wert = raw == 0 ? 232 : raw
            return CGFloat(min(max(wert, 160), 400))
        }
        set { defaults.set(Double(newValue), forKey: "seitenleistenBreite") }
    }

    /// True, wenn mindestens eine Quelle ein gespeichertes Passwort hat – nur
    /// dann lohnt sich der Auto-Login-Aufwand im Sync.
    static func autoLoginVerfuegbar(quellen: [QuellenEintrag] = Quellen.offline) -> Bool {
        quellen.contains { $0.brauchtAnmeldung && hatQuellenPasswort($0.quelle) }
    }

    /// Stellt sicher, dass die App auf jedem Rechner nach der Installation
    /// automatisch beim Anmelden startet. Registers beim App-Start neu, falls
    /// der Login-Item fehlt/fremd ist. Nur eine EXPLIZITE Nutzer-Abschaltung
    /// in den Einstellungen (loginItemManuellAus) verhindert das.
    static func stellSicherLoginItem() {
        // Build-/Testkopien nie als Anmeldeobjekt registrieren – und hier
        // auch NICHT `unregister()` aufrufen: SMAppService.mainApp bezieht sich
        // auf die Bundle-ID und würde sonst das Anmeldeobjekt der echten
        // Installation in /Applications entfernen.
        guard laeuftAusInstallation else { return }
        if defaults.bool(forKey: loginItemManuellAusKey) { return }
        switch SMAppService.mainApp.status {
        case .notRegistered, .notFound:
            do {
                try SMAppService.mainApp.register()
                Benachrichtigung.logg("Login-Item registriert (Status: \(SMAppService.mainApp.status))")
            } catch {
                Benachrichtigung.logg("Login-Item konnte nicht registriert werden: \(error.localizedDescription)")
            }
        case .requiresApproval:
            Benachrichtigung.logg("Login-Item braucht Freigabe (Systemeinstellungen → Anmeldeobjekte).")
        default:
            break
        }
    }

    static func oeffneAnmeldeobjekteEinstellungen() {
        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.LoginItems-Settings.extension")!)
    }
}

/// Zustand des letzten Syncs für die Menüleisten-Anzeige (rotes X-Icon +
/// lesbare Fehlermeldung). Wird persistiert, damit ein Fehler auch ohne
/// täglichen Sync sichtbar bleibt; der nächste erfolgreiche Sync löscht ihn.
enum AppSyncFehler {
    private static let meldungKey = "sync.letzterFehler"
    private static let zeitKey = "sync.letzterFehlerZeit"

    static var meldung: String? {
        get { UserDefaults.standard.string(forKey: meldungKey) }
        set { UserDefaults.standard.set(newValue, forKey: meldungKey) }
    }

    static var vorhanden: Bool {
        guard let m = meldung else { return false }
        return !m.isEmpty
    }

    static func gemeldet(_ text: String) {
        meldung = text
        UserDefaults.standard.set(Date(), forKey: zeitKey)
        NotificationCenter.default.post(name: .syncStatusGeaendert, object: nil)
    }

    static func zuruecksetzen() {
        meldung = nil
        UserDefaults.standard.removeObject(forKey: zeitKey)
        NotificationCenter.default.post(name: .syncStatusGeaendert, object: nil)
    }
}

/// Erlaubt das ECHTE Beenden über „App beenden“ in den Einstellungen bzw.
/// „App schließen“ im Menüleisten-Menü. `applicationShouldTerminate` lässt nur für
/// genau diesen einen Aufruf durch – ⌘Q und die anderen Beenden-Wege bleiben
/// blockiert. Ausgenommen ist nur das System selbst: Herunterfahren, Neustart
/// und Abmeldung werden immer durchgelassen (siehe `AppDelegate`).
enum AppQuit {
    static var erlaubt = false
}

/// Marker-Datei, die gesetzt wird, sobald macOS Herunterfahren, Neustart oder
/// Abmeldung ankündigt. Der Selbstupdate-Prozess liest sie, bevor er die App
/// beendet und neu startet – läuft gerade ein Shutdown, darf er sie nicht
/// wieder aufspringen lassen. Beim App-Start wird sie gelöscht, damit sie nach
/// einem harten Kill nicht als Altlast hängen bleibt.
enum ShutdownMarke {
    static var pfad: URL {
        FileManager.default
            .urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("StudySync", isDirectory: true)
            .appendingPathComponent("shutdown_laeuft")
    }

    static func setzen() {
        let dir = pfad.deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try? Data().write(to: pfad)
    }

    static func loeschen() {
        try? FileManager.default.removeItem(at: pfad)
    }
}

extension Notification.Name {
    /// Menüleiste aktualisieren (Icon + Fehlermeldungs-Eintrag), weil ein Sync
    /// erfolgreich war oder fehlgeschlagen ist.
    static let syncStatusGeaendert = Notification.Name("de.studysync.syncStatusGeaendert")
    /// config.json wurde importiert → Fachliste und Ordner-Überwachung neu laden.
    static let configImportiert = Notification.Name("de.studysync.configImportiert")
    /// Git-Prüfung abgeschlossen → Menüleiste aktualisieren (Update-Eintrag/Icon).
    static let updateStatusGeaendert = Notification.Name("de.studysync.updateStatusGeaendert")
    /// Seitenleisten-Breite in den Einstellungen geändert → offene Fenster anpassen.
    static let seitenleistenBreiteGeaendert = Notification.Name("de.studysync.seitenleistenBreiteGeaendert")
    /// Drop & Ask wurde ein-/ausgeschaltet → Status-Item-Ziel registrieren/abmelden.
    static let dropAndAskEinstellungGeaendert = Notification.Name("de.studysync.dropAndAskEinstellungGeaendert")
    /// Timeline-Sichtbarkeit wurde umgeschaltet → offene Fach-Details anpassen.
    static let timelineAnzeigenGeaendert = Notification.Name("de.studysync.timelineAnzeigenGeaendert")
    /// Sichtbarkeit archivierter Fächer wurde umgeschaltet → Seitenleiste anpassen.
    static let archivierteAnzeigeGeaendert = Notification.Name("de.studysync.archivierteAnzeigeGeaendert")
    /// Dashboard-Karten wurden umgeschaltet → Dashboard neu aufbauen.
    static let dashboardEinstellungGeaendert = Notification.Name("de.studysync.dashboardEinstellungGeaendert")
    /// Tutorial / Willkommens-Assistent öffnen.
    static let tutorialOeffnen = Notification.Name("de.studysync.tutorialOeffnen")
    /// Anmeldungen in den Einstellungen öffnen (Reiter „Anmeldungen“).
    static let reiterOeffnen = Notification.Name("de.studysync.reiterOeffnen")
    /// Zugangsdaten geändert/gespeichert → Hinweiskarte im Hauptfenster prüfen.
    static let anmeldungGeaendert = Notification.Name("de.studysync.anmeldungGeaendert")
    /// Aus dem Tutorial heraus das „Fach hinzufügen“-Sheet öffnen.
    static let fachHinzufuegenOeffnen = Notification.Name("de.studysync.fachHinzufuegenOeffnen")
}