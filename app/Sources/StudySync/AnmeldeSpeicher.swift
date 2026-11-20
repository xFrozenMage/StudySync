import Foundation
import SwiftUI

/// Der Anmeldezustand aller Quellen – Schlüsselbund plus Benutzernamen.
///
/// Eigener kleiner Speicher statt einer Eigenschaft von `AppModel`, weil zwei
/// Fenster unabhängig voneinander darauf zugreifen: das Hauptfenster samt
/// seiner Dialoge und das Einstellungsfenster, das sein eigenes `EngineClient`
/// mitbringt und gar kein `AppModel` hat. Ein Zustand im Model wäre in einem
/// der beiden Fenster nicht vorhanden.
///
/// Beobachtbarkeit ist hier das eigentliche Thema: `hatQuellenPasswort` liest
/// aus dem Schlüsselbund, und Keychain-Zugriffe sind für SwiftUI nichts, was
/// sich beobachten lässt. Nach dem Speichern bliebe sonst „kein Passwort
/// hinterlegt" stehen – und im Dialog bliebe der Knopf „Hinzufügen" dauerhaft
/// gesperrt. `aenderung` ist deshalb eine veröffentlichte Eigenschaft: Wer sie
/// liest, wird zuverlässig neu gezeichnet.
@MainActor
final class AnmeldeSpeicher: ObservableObject {
    static let shared = AnmeldeSpeicher()

    @Published private(set) var aenderung = 0
    private(set) var letzterFehler: String?

    private init() {}

    /// Der gespeicherte Benutzername einer Quelle.
    func benutzer(_ quelle: String) -> String {
        AppEinstellungen.quellenBenutzer(quelle)
    }

    /// Liegt eine vollständige Anmeldung vor?
    ///
    /// Beide Teile zählen: Ein Benutzername ohne Passwort ist keine Anmeldung,
    /// genauso wenig ein Passwort ohne Namen dazu – das Schlüsselbund-Konto
    /// besteht aus beidem.
    func hatAnmeldung(_ quelle: String) -> Bool {
        _ = aenderung
        let b = benutzer(quelle)
        guard !b.isEmpty else { return false }
        return Schluesselbund.holePasswort(fuer: quelle, benutzer: b) != nil
    }

    /// Dasselbe für eine ganze Quelle.
    func hatAnmeldung(_ quelle: QuellenEintrag) -> Bool {
        hatAnmeldung(quelle.quelle)
    }

    /// Speichert Benutzername und Passwort.
    ///
    /// Das ist der einzige Schreibpfad im ganzen Programm: Dialog und
    /// Einstellungen benutzen beide diese Methode, damit „gespeichert"
    /// überall dasselbe bedeutet. Der Benutzername wandert nach UserDefaults,
    /// das Passwort ausschließlich in den Schlüsselbund – nie in `config.json`,
    /// nie ins Log.
    ///
    /// Gibt false zurück, wenn der Schlüsselbund nicht schreiben wollte. Das
    /// muss der Aufrufer dem Nutzer sagen, sonst glaubt er, er sei angemeldet,
    /// und wundert sich später über ein Fach, das nichts lädt.
    @discardableResult
    func speichern(quelle: String, benutzer: String, passwort: String) -> Bool {
        letzterFehler = nil
        let sauber = benutzer.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !sauber.isEmpty, !passwort.isEmpty else { return false }
        // Bug 85: erst in den Schlüsselbund schreiben, dann erst den Namen im
        // Einstellungen-Speicher aktualisieren. Gelingt der Keychain-Schreibvorgang
        // nicht, bleibt der alte Benutzername erhalten.
        let alterBenutzer = AppEinstellungen.quellenBenutzer(quelle)
        let vorherNeuesKonto = alterBenutzer == sauber ? nil : Schluesselbund.holePasswort(fuer: quelle, benutzer: sauber)
        guard Schluesselbund.speicherePasswort(passwort, quelle: quelle, benutzer: sauber) else {
            return false
        }
        if !alterBenutzer.isEmpty, alterBenutzer != sauber,
           !Schluesselbund.loeschePasswort(quelle: quelle, benutzer: alterBenutzer) {
            let zurueckgesetzt: Bool
            if let vorherNeuesKonto {
                zurueckgesetzt = Schluesselbund.speicherePasswort(vorherNeuesKonto, quelle: quelle, benutzer: sauber)
            } else {
                zurueckgesetzt = Schluesselbund.loeschePasswort(quelle: quelle, benutzer: sauber)
            }
            letzterFehler = zurueckgesetzt
                ? "Das bisherige Passwort konnte im Schlüsselbund nicht gelöscht werden."
                : "Beide Konten können noch im Schlüsselbund stehen. Der Kontowechsel wurde abgebrochen."
            return false
        }
        AppEinstellungen.setzeQuellenBenutzer(sauber, quelle: quelle)
        aenderung &+= 1
        NotificationCenter.default.post(name: .anmeldungGeaendert, object: nil)
        return true
    }

    /// Nimmt die Anmeldung einer Quelle wieder weg.
    func entfernen(quelle: String) -> Bool {
        guard Schluesselbund.loeschePasswort(quelle: quelle, benutzer: benutzer(quelle)) else { return false }
        AppEinstellungen.setzeQuellenBenutzer("", quelle: quelle)
        aenderung &+= 1
        NotificationCenter.default.post(name: .anmeldungGeaendert, object: nil)
        return true
    }
}
