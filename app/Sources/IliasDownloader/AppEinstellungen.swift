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

    /// Automatischer Sync (Vortag-Plan) verwenden.
    static var autoSyncAktiv: Bool {
        get { defaults.object(forKey: "autoSyncAktiv") == nil ? true : defaults.bool(forKey: "autoSyncAktiv") }
        set { defaults.set(newValue, forKey: "autoSyncAktiv") }
    }

    /// Beim Anmelden im Hintergrund starten (Login-Item über SMAppService).
    static var beimAnmeldenStarten: Bool {
        get { SMAppService.mainApp.status == .enabled }
        set {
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

    /// Auto-Login bei abgelaufener Session über gespeicherte Zugangsdaten
    /// (Passwort liegt im Apple Schlüsselbund).
    static var autoLoginAktiv: Bool {
        get { defaults.object(forKey: "autoLoginAktiv") == nil ? false : defaults.bool(forKey: "autoLoginAktiv") }
        set { defaults.set(newValue, forKey: "autoLoginAktiv") }
    }

    /// Benutzername für den Auto-Login (nicht geheim → UserDefaults).
    static var autoLoginBenutzer: String {
        get { defaults.string(forKey: "autoLoginBenutzer") ?? "" }
        set { defaults.set(newValue, forKey: "autoLoginBenutzer") }
    }

    /// True, wenn Benutzer + gespeichertes Passwort für den Auto-Login bereitstehen.
    static var autoLoginVerfuegbar: Bool {
        guard autoLoginAktiv, !autoLoginBenutzer.isEmpty else { return false }
        return Schluesselbund.holePassword(fuer: autoLoginBenutzer) != nil
    }

    /// Erklärtext zum aktuellen Login-Item-Status.
    static var loginItemHinweis: String {
        switch SMAppService.mainApp.status {
        case .enabled:
            return "Aktiv – die App startet automatisch mit macOS und läuft im Hintergrund."
        case .requiresApproval:
            return "Erlaubnis nötig: Systemeinstellungen → Allgemein → Anmeldeobjekte → IliasDownloader aktivieren."
        case .notFound:
            return "Die App muss in /Applications installiert sein (./build_app.sh), damit der automatische Start geht."
        default:
            return "Nicht aktiv – die App startet nur manuell."
        }
    }

    /// Versucht beim ersten Start nach der Installation, sich als Login-Item zu
    /// registrieren (einmalig; danach entscheidet der Nutzer über den Toggle).
    static func initialisiereLoginItemEinmal() {
        guard !defaults.bool(forKey: "loginItemAutoVersuch") else { return }
        defaults.set(true, forKey: "loginItemAutoVersuch")
        switch SMAppService.mainApp.status {
        case .notRegistered, .notFound:
            do {
                try SMAppService.mainApp.register()
                Benachrichtigung.logg("Login-Item registriert (Status: \(SMAppService.mainApp.status))")
            } catch {
                Benachrichtigung.logg("Login-Item konnte nicht registriert werden: \(error.localizedDescription)")
            }
        default:
            break
        }
    }

    static func oeffneAnmeldeobjekteEinstellungen() {
        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.LoginItems-Settings.extension")!)
    }

    /// Setzt alle Einstellungen auf die empfohlenen Werte zurück.
    static func evidenzielleDefaultsAnwenden() {
        abgabenVorschlaege = true
        benachrichtigungsTon = true
        autoSyncAktiv = true
        autoLoginAktiv = false
    }
}