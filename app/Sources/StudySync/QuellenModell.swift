import Foundation
import SwiftUI

/// Eine verfügbare Quelle (ILIAS, DaphneTF, Nextcloud, Website, ...).
///
/// Die App kennt keine Quellen hart: sie liest diese Liste aus
/// `run.py quellen list --json`. Eine neue Quelle braucht deshalb nur eine
/// Python-Datei – kein App-Build.
struct QuellenEintrag: Identifiable, Codable, Equatable {
    let quelle: String
    let label: String
    let symbol: String
    let farbe: String
    let reihenfolge: Int
    /// "keine" | "form_login" | "browser_login"
    let auth: String
    /// Kommen ohne Anmeldung noch Dateien an? `false` heißt: ohne Login ist die
    /// ganze Quelle dicht (ILIAS), `true` heißt: öffentlich geht, nur
    /// geschützt fehlt (DaphneTF). Steuert den Wortlaut der Hinweise.
    let oeffentlicherZugriff: Bool
    let felder: [Feld]
    let faehigkeiten: [String]
    /// Nur gesetzt, wenn das Plugin den Vertrag verletzt hat.
    let fehler: String?
    /// true, wenn die Quelle jeden http(s)-Link akzeptiert (nur als Auffangnetz).
    let fallback: Bool?

    /// Der Vertrag verlangt das Feld – ältere Plugins aus dem Repo ohne es
    /// dürfen die App nicht sprengen, daher Default.
    enum CodingKeys: String, CodingKey {
        case quelle, label, symbol, farbe, reihenfolge, auth, felder, faehigkeiten
        case fehler, fallback
        case oeffentlicherZugriff = "oeffentlicher_zugriff"
    }

    init(quelle: String, label: String, symbol: String, farbe: String,
         reihenfolge: Int, auth: String, oeffentlicherZugriff: Bool = true,
         felder: [Feld], faehigkeiten: [String], fehler: String?, fallback: Bool?) {
        self.quelle = quelle
        self.label = label
        self.symbol = symbol
        self.farbe = farbe
        self.reihenfolge = reihenfolge
        self.auth = auth
        self.oeffentlicherZugriff = oeffentlicherZugriff
        self.felder = felder
        self.faehigkeiten = faehigkeiten
        self.fehler = fehler
        self.fallback = fallback
    }

    init(from decoder: Decoder) throws {        let c = try decoder.container(keyedBy: CodingKeys.self)
        quelle = try c.decode(String.self, forKey: .quelle)
        label = try c.decode(String.self, forKey: .label)
        symbol = try c.decode(String.self, forKey: .symbol)
        farbe = try c.decode(String.self, forKey: .farbe)
        reihenfolge = try c.decode(Int.self, forKey: .reihenfolge)
        auth = try c.decode(String.self, forKey: .auth)
        oeffentlicherZugriff = try c.decodeIfPresent(Bool.self, forKey: .oeffentlicherZugriff) ?? true
        felder = try c.decode([Feld].self, forKey: .felder)
        faehigkeiten = try c.decode([String].self, forKey: .faehigkeiten)
        fehler = try c.decodeIfPresent(String.self, forKey: .fehler)
        fallback = try c.decodeIfPresent(Bool.self, forKey: .fallback)
    }

    var id: String { quelle }

    /// Braucht diese Quelle eine Anmeldung? Dann hat sie in den Einstellungen
    /// einen eigenen Eintrag mit Benutzer/Passwort.
    var brauchtAnmeldung: Bool { auth != "keine" }

    var hatFeldName: Bool { felder.contains { $0.typ == .name } }
    var hatFeldLink: Bool { felder.contains { $0.typ == .link } }
    var hatKursliste: Bool { felder.contains { $0.typ == .kursliste } }
    var brauchtLink: Bool { hatFeldLink }

    var kannAbgabe: Bool { faehigkeiten.contains("abgabe") }

    /// Felder, die der Add-Dialog zusätzlich zum Namen abfragt.
    var optionaleFelder: [Feld] { felder.filter { $0.typ != .name } }

    /// Alle Felder, die der Add-Dialog als Formular zeigt – in der Reihenfolge
    /// des Plugins. Ohne `.name` wäre das Formular leer und der Button bliebe
    /// immer aus, weil die Prüfung einen Namen verlangt.
    var formularFelder: [Feld] { felder.filter { $0.typ != .kursliste } }

    struct Feld: Codable, Equatable, Identifiable {
        let typ: Typ
        let platzhalter: String?
        let pflicht: Bool?

        enum Typ: String, Codable {
            case name, link, kursliste, passwort
        }

        var id: String { typ.rawValue }
    }

    /// Schlüssel des Credentials im Keychain-Accountnamen.
    var schluesselAccount: String { "quellen.\(quelle)" }
}

/// Antwort von `run.py quellen list --json`.
struct QuellenAntwort: Codable {
    let quellen: [QuellenEintrag]
}

enum Quellen {
    /// Fester Stand für den Fall, dass run.py beim Start nicht antwortet
    /// (Python fehlt, Projektordner verschoben). Deckt die eingebauten
    /// Quellen ab, damit der Add-Dialog nie leer ist.
    static let offline: [QuellenEintrag] = [
        QuellenEintrag(
            quelle: "ilias", label: "ILIAS", symbol: "books.vertical.fill",
            farbe: "blue", reihenfolge: 0, auth: "browser_login",
            oeffentlicherZugriff: false,
            felder: [.init(typ: .name, platzhalter: nil, pflicht: nil),
                     .init(typ: .kursliste, platzhalter: nil, pflicht: nil)],
            faehigkeiten: ["download", "abgabe", "kursliste"],
            fehler: nil, fallback: nil),
        QuellenEintrag(
            quelle: "daphne", label: "DaphneTF", symbol: "network",
            farbe: "indigo", reihenfolge: 1, auth: "form_login",
            oeffentlicherZugriff: true,
            felder: [.init(typ: .name, platzhalter: "z. B. Algorithmentheorie", pflicht: nil),
                     .init(typ: .link, platzhalter: "https://daphne.tf.uni-freiburg.de/…", pflicht: nil)],
            faehigkeiten: ["download"],
            fehler: nil, fallback: nil),
        QuellenEintrag(
            quelle: "web", label: "Nextcloud", symbol: "arrow.down.doc.fill",
            farbe: "blue", reihenfolge: 2, auth: "keine", oeffentlicherZugriff: true,
            felder: [.init(typ: .name, platzhalter: "z. B. Übungsblätter", pflicht: nil),
                     .init(typ: .link, platzhalter: "https://host/index.php/s/<Token>", pflicht: nil)],
            faehigkeiten: ["download"],
            fehler: nil, fallback: nil),
        QuellenEintrag(
            quelle: "html", label: "Website", symbol: "globe",
            farbe: "teal", reihenfolge: 3, auth: "keine", oeffentlicherZugriff: true,
            felder: [.init(typ: .name, platzhalter: "z. B. Vorlesungsseite", pflicht: nil),
                     .init(typ: .link, platzhalter: "https://beispiel.de/vorlesung", pflicht: nil)],
            faehigkeiten: ["download"],
            fehler: nil, fallback: true),
    ]

    /// Quelle zu einer Kennung, sonst nil (z. B. bei einem entfernten Plugin).
    static func eintrag(_ quelle: String, in liste: [QuellenEintrag]) -> QuellenEintrag? {
        liste.first { $0.quelle == quelle }
    }

    /// SwiftUI-Farbe aus der Farbangabe des Plugins.
    static func farbe(_ name: String) -> Color {
        switch name {
        case "blue": return .blue
        case "indigo": return .indigo
        case "teal": return .teal
        case "orange": return .orange
        case "purple": return .purple
        case "green": return .green
        case "red": return .red
        default: return .accentColor
        }
    }
}
