import AppKit

/// Öffnet das Einstellungsfenster – auch aus Code heraus.
///
/// Warum der Umweg über das Menü: `NSApp.sendAction(Selector("showSettingsWindow:"))`
/// schickt die Aktion durch die Responder-Kette und **schlägt lautlos fehl**, wenn
/// gerade kein Fenster den First Responder hält. Genau das ist beim Klick auf den
/// Button im Dashboard der Fall, weil das Hauptfenster da nicht im Vordergrund war.
/// Der Menüpunkt „Einstellungen…“ existiert dagegen immer (SwiftUI legt ihn mit
/// ⌘, an) und `performClick` macht genau das, was ein echter Klick macht.
@MainActor
enum EinstellungenOeffnen {

    /// Reiternummer aus `EinstellungenView`.
    enum Reiter: Int, CaseIterable {
        case allgemein = 1
        case oberflaeche = 2
        case abgabe = 3
        case benachrichtigungen = 4
        case anmeldungen = 5
        case wartung = 6

        /// Die Zahl, wie sie die `TabView` in `EinstellungenView` als Tag nutzt.
        var rohwert: Int { rawValue }

        /// Lesbarer Name für die Suchtreffer-Liste.
        var titel: String {
            switch self {
            case .allgemein: return "Allgemein"
            case .oberflaeche: return "Oberfläche"
            case .abgabe: return "Abgabe"
            case .benachrichtigungen: return "Benachrichtigungen"
            case .anmeldungen: return "Anmeldungen"
            case .wartung: return "Wartung"
            }
        }

        static func bezeichnung(_ wert: Int) -> String {
            Reiter(rawValue: wert)?.titel ?? ""
        }
    }

    /// - Parameter reiter: gewünschter Reiter. Wird verbraucht, sobald das Fenster
    ///   offen ist – auch wenn es dafür erst geöffnet werden musste.
    /// - Returns: `false`, wenn sich das Fenster gar nicht öffnen ließ.
    @discardableResult
    static func oeffnen(reiter: Reiter? = nil) -> Bool {
        if let reiter { AppEinstellungen.wunschReiter = reiter.rawValue }

        let offen = klickAufEinstellungenMenuepunkt() || sendeAnResponderKette()
        guard offen else { return false }

        NSApp.activate(ignoringOtherApps: true)
        if let reiter { meldeReiterAnOffenesFenster(reiter) }
        return true
    }

    /// Erkennt den Menüpunkt „Einstellungen…“ / „Settings…“.
    ///
    /// Bewusst streng: „Systemeinstellungen…“ / „System Settings…“ steht im
    /// Apple-Menü **davor** und würde beim lockeren „enthält“-Vergleich die
    /// Systemeinstellungen öffnen. Und die Aktion des Punkts ist ein generisches
    /// `menuAction:`, an dem man ihn nicht erkennen kann – es bleibt der Titel.
    static func istEinstellungenPunkt(_ titel: String) -> Bool {
        var t = titel.lowercased().trimmingCharacters(in: .whitespaces)
        while t.hasSuffix("…") || t.hasSuffix(".") || t.hasSuffix(":") {
            t = String(t.dropLast()).trimmingCharacters(in: .whitespaces)
        }
        guard !t.hasPrefix("system") else { return false }
        return t == "einstellungen" || t == "settings"
            || t.hasPrefix("einstellungen ") || t.hasPrefix("settings ")
    }

    /// Löst den Menüpunkt „Einstellungen…“ aus. Geht über `NSMenu`, weil das
    /// Menu selbst den First Responder als Ziel durchreicht – anders als ein
    /// nackter `NSApp.sendAction` ohne Kontext.
    private static func klickAufEinstellungenMenuepunkt() -> Bool {
        guard let hauptmenue = NSApp.mainMenu else { return false }
        for item in hauptmenue.items {
            guard let untermenue = item.submenu else { continue }
            for eintrag in untermenue.items
            where eintrag.isEnabled && eintrag.action != nil
                && istEinstellungenPunkt(eintrag.title) {
                let index = untermenue.index(of: eintrag)
                guard index >= 0 else { continue }
                untermenue.performActionForItem(at: index)
                return true
            }
        }
        return false
    }

    /// Zweiter Versuch für den Fall, dass das Menü umgebaut wurde.
    private static func sendeAnResponderKette() -> Bool {
        if #available(macOS 13.0, *),
           NSApp.sendAction(Selector(("showSettingsWindow:")), to: nil, from: nil) {
            return true
        }
        return NSApp.sendAction(Selector(("showPreferenceWindow:")), to: nil, from: nil)
    }

    /// Ist das Fenster schon offen, hilft `wunschReiter` nicht mehr – das
    /// `onAppear` läuft nicht erneut. Dann trägt die Notification den Wunsch
    /// direkt in den offenen Reiter.
    private static func meldeReiterAnOffenesFenster(_ reiter: Reiter) {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
            NotificationCenter.default.post(
                name: .reiterOeffnen, object: NSNumber(value: reiter.rawValue))
        }
    }
}
