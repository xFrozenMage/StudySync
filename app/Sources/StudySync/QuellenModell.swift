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
    /// Kann die Quelle für eine konkrete Bindung ermitteln, welche Endungen es
    /// dort tatsächlich gibt? Steht hier `true`, darf die App eine Discovery
    /// anbieten – das Ergebnis ist aber immer an eine Bindung gebunden, nie an
    /// die Quelle: derselbe Plugin bedient mehrere Kurse mit verschiedenen
    /// Dateien.
    let endungenErmitteln: Bool?

    /// Der Vertrag verlangt das Feld – ältere Plugins aus dem Repo ohne es
    /// dürfen die App nicht sprengen, daher Default.
    enum CodingKeys: String, CodingKey {
        case quelle, label, symbol, farbe, reihenfolge, auth, felder, faehigkeiten
        case fehler, fallback
        // Python schreibt snake_case – ohne diese Zeile wäre `endungenErmitteln`
        // immer nil und der Knopf „Neu ermitteln" bliebe für immer weg.
        case endungenErmitteln = "endungen_ermitteln"
        case oeffentlicherZugriff = "oeffentlicher_zugriff"
    }

    init(quelle: String, label: String, symbol: String, farbe: String,
         reihenfolge: Int, auth: String, oeffentlicherZugriff: Bool = true,
         felder: [Feld], faehigkeiten: [String], fehler: String?, fallback: Bool?,
         endungenErmitteln: Bool? = nil) {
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
        self.endungenErmitteln = endungenErmitteln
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
        endungenErmitteln = try c.decodeIfPresent(Bool.self, forKey: .endungenErmitteln)
    }

    var id: String { quelle }

    /// Braucht diese Quelle eine Anmeldung? Dann hat sie in den Einstellungen
    /// einen eigenen Eintrag mit Benutzer/Passwort.
    var brauchtAnmeldung: Bool { auth != "keine" }

    var hatFeldName: Bool { felder.contains { $0.typ == "name" } }
    var hatFeldLink: Bool { felder.contains { $0.typ == "link" } }
    var hatKursliste: Bool { felder.contains { $0.typ == "kursliste" } }
    var brauchtLink: Bool { hatFeldLink }

    var kannAbgabe: Bool { faehigkeiten.contains("abgabe") }

    /// Felder, die der Add-Dialog zusätzlich zum Namen abfragt.
    var optionaleFelder: [Feld] { felder.filter { $0.typ != "name" } }

    /// Alle Felder, die der Add-Dialog als Formular zeigt – in der Reihenfolge
    /// des Plugins. Ohne `.name` wäre das Formular leer und der Button bliebe
    /// immer aus, weil die Prüfung einen Namen verlangt.
    var formularFelder: [Feld] { felder.filter { $0.typ != "kursliste" } }

    struct Feld: Codable, Equatable, Identifiable {
        /// Der Feldtyp, wie die Quelle ihn deklariert.
        ///
        /// Bewusst *kein* Enum: Eine neue Quelle mit einem Feld, das die App
        /// nie gesehen hat (Nextcloud: `host`, `benutzer`, `token`) darf die
        /// ganze Quellenliste nicht kaputt machen. Die App zeigt dann den
        /// Typen selbst an – ungeschminkt, aber lesbar – statt still auf
        /// die Offline-Fallbackliste zurückzufallen, die erfundene Quellen
        /// zeigen würde. `beschriftet` mappt bekannte Typen auf saubere
        /// Titel, die der Add-Dialog verwendet.
        let typ: String
        let platzhalter: String?
        let pflicht: Bool?

        /// Ob der Add-Dialog einen Kurs aus einer Liste abfragen soll.
        var istKursliste: Bool { typ == "kursliste" }

        /// Ein schöner Titel fürs Formular. Bekannte Typen haben deutsche
        /// Namen; alle anderen fallen auf eine geräুমte Variante des
        /// Rohen zurück, damit eine frische Quelle ohne App-Update
        /// funktionsfähig bleibt.
        var beschriftet: String {
            switch typ {
            case "name": return "Name des Fachs"
            case "link": return "Link"
            case "kursliste": return "Kurs"
            case "passwort": return "Passwort"
            case "host": return "Server-Adresse"
            case "benutzer": return "Benutzername"
            case "pfad": return "Pfad"
            case "token": return "Zugangstoken"
            default:
                let grob = typ.prefix(1).uppercased() + typ.dropFirst()
                return grob
            }
        }

        var id: String { typ }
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
            felder: [.init(typ: "name", platzhalter: nil, pflicht: nil),
                     .init(typ: "kursliste", platzhalter: nil, pflicht: nil)],
            faehigkeiten: ["download", "abgabe", "kursliste"],
            fehler: nil, fallback: nil),
        QuellenEintrag(
            quelle: "daphne", label: "DaphneTF", symbol: "network",
            farbe: "indigo", reihenfolge: 1, auth: "form_login",
            oeffentlicherZugriff: true,
            felder: [.init(typ: "name", platzhalter: "z. B. Algorithmentheorie", pflicht: nil),
                     .init(typ: "link", platzhalter: "https://daphne.tf.uni-freiburg.de/…", pflicht: nil)],
            faehigkeiten: ["download"],
            fehler: nil, fallback: nil),
        QuellenEintrag(
            quelle: "web", label: "Nextcloud", symbol: "arrow.down.doc.fill",
            farbe: "blue", reihenfolge: 2, auth: "keine", oeffentlicherZugriff: true,
            felder: [.init(typ: "name", platzhalter: "z. B. Übungsblätter", pflicht: nil),
                     .init(typ: "link", platzhalter: "https://host/index.php/s/<Token>", pflicht: nil)],
            faehigkeiten: ["download"],
            fehler: nil, fallback: nil),
        QuellenEintrag(
            quelle: "html", label: "Website", symbol: "globe",
            farbe: "teal", reihenfolge: 3, auth: "keine", oeffentlicherZugriff: true,
            felder: [.init(typ: "name", platzhalter: "z. B. Vorlesungsseite", pflicht: nil),
                     .init(typ: "link", platzhalter: "https://beispiel.de/vorlesung", pflicht: nil)],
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

// MARK: - Abgabeorte

/// Eine Plattform, die Dateien entgegennimmt (ILIAS, später Moodle, …).
///
/// Kommt aus `run.py abgabe orte --json`. Wie bei den Quellen gilt: eine neue
/// Plattform ist eine Python-Datei, kein App-Build – deshalb ist hier nichts
/// hart verdrahtet und `Abgabeorte.offline` deckt nur den Fallback ab.
struct AbgabeortEintrag: Identifiable, Codable, Equatable {
    let abgabe: String
    let label: String
    let symbol: String
    let farbe: String
    /// Quellen-Plugin, das Anmeldung und Sitzung liefert.
    let quelle: String
    let reihenfolge: Int
    /// Endungen, die die Oberfläche für diesen Ort anbietet (`.pdf` bei ILIAS).
    let dateitypen: [String]
    /// Wie dieser Ort adressiert wird – dieselbe deklarative Form wie bei den
    /// Download-Quellen. ILIAS hat hier nur `kurs_id`, SVN käme mit `url`.
    let felder: [AbgabeFeld]
    /// Nur gesetzt, wenn das Plugin den Vertrag verletzt hat.
    let fehler: String?

    var id: String { abgabe }

    /// Passt dieser Abgabe-Ort zu einer Quelle? Deckt sich mit
    /// `iliascore.abgaben.kann_abgeben`: die Quelle entscheidet, nicht ein
    /// gespeicherter Wert.
    func passtZu(quelle: String) -> Bool { self.quelle == quelle }

    enum CodingKeys: String, CodingKey {
        case abgabe, label, symbol, farbe, quelle, reihenfolge, dateitypen, felder
        case fehler
    }

    init(abgabe: String, label: String, symbol: String, farbe: String, quelle: String,
         reihenfolge: Int, dateitypen: [String], felder: [AbgabeFeld] = [],
         fehler: String?) {
        self.abgabe = abgabe
        self.label = label
        self.symbol = symbol
        self.farbe = farbe
        self.quelle = quelle
        self.reihenfolge = reihenfolge
        self.dateitypen = dateitypen
        self.felder = felder
        self.fehler = fehler
    }

    /// Welche Felder muss die Oberfläche noch abfragen?
    ///
    /// `kurs_id` gilt als beantwortet, wenn die Material-Quelle den Kurs schon
    /// kennt – bei ILIAS ist das immer der Fall. Alles andere (URL, Pfad,
    /// Adresse) ist echte Eingabe und wird erfragt.
    func offeneFelder(mit bindung: QuellenBindung?) -> [AbgabeFeld] {
        felder.filter { feld in
            if feld.typ == "kurs_id" {
                return bindung?.kursId == nil
            }
            let wert = bindung?.felder?[feld.typ] ?? ""
            return wert.isEmpty
        }
    }

    /// Braucht dieser Ort gar kein Feld, weil die Quelle ihn mitbringt?
    var brauchtKeineEingabe: Bool { offeneFelder(mit: nil).isEmpty }

    /// Platzhalter einer bestimmten Quell-Kennung.
    func platzhalter(_ typ: String) -> String? {
        felder.first { $0.typ == typ }?.platzhalter
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        abgabe = try c.decode(String.self, forKey: .abgabe)
        label = try c.decode(String.self, forKey: .label)
        symbol = (try c.decodeIfPresent(String.self, forKey: .symbol)) ?? "tray.and.arrow.up.fill"
        farbe = (try c.decodeIfPresent(String.self, forKey: .farbe)) ?? "blue"
        quelle = try c.decode(String.self, forKey: .quelle)
        reihenfolge = (try c.decodeIfPresent(Int.self, forKey: .reihenfolge)) ?? 0
        dateitypen = (try c.decodeIfPresent([String].self, forKey: .dateitypen)) ?? []
        felder = (try c.decodeIfPresent([AbgabeFeld].self, forKey: .felder)) ?? []
        fehler = try c.decodeIfPresent(String.self, forKey: .fehler)
    }
}

/// Ein Eingabefeld eines Abgabe-Plugins – dieselbe Form wie bei den Quellen.
struct AbgabeFeld: Codable, Equatable, Identifiable {
    let typ: String
    let platzhalter: String?

    var id: String { typ }
    var titel: String {
        switch typ {
        case "kurs_id": return "Kurs-ID"
        case "url": return "Adresse"
        case "pfad": return "Pfad"
        case "ziel": return "Ziel"
        default: return typ
        }
    }
}

enum Abgabeorte {
    /// Fester Stand für den Fall, dass run.py nicht antwortet. Deckt ILIAS ab –
    /// heute der einzige Ort.
    static let offline: [AbgabeortEintrag] = [
        AbgabeortEintrag(abgabe: "ilias", label: "ILIAS",
                         symbol: "tray.and.arrow.up.fill", farbe: "blue",
                         quelle: "ilias", reihenfolge: 0, dateitypen: [".pdf"],
                         fehler: nil),
    ]

    static func eintrag(_ abgabe: String, in liste: [AbgabeortEintrag]) -> AbgabeortEintrag? {
        liste.first { $0.abgabe == abgabe }
    }

    /// Der Abgabe-Ort, der zu einer Quelle passt – oder nil.
    ///
    /// Bewusst nach `quelle` gesucht und nicht nach einem gespeicherten
    /// `abgabe`-Feld: die Bindung merkt sich nur, *dass* über diese Quelle
    /// abgegeben wird; welches Plugin daraus wird, entscheidet die Registry.
    /// Sonst zeigte die Oberfläche nach dem Entfernen des ILIAS-Plugins einen
    /// Abgabe-Ort, den es nicht mehr gibt.
    static func fuerQuelle(_ quelle: String, in liste: [AbgabeortEintrag]) -> AbgabeortEintrag? {
        liste.first { $0.passtZu(quelle: quelle) && $0.fehler == nil }
    }
}

// MARK: - Dateitypen

/// Die Endungen nach Typ aus `run.py dateitypen --json`.
///
/// Die Liste kommt aus Python, damit beide Seiten dieselbe führen. Würde Swift
/// sie selbst bauen, wiche sie beim nächsten `filetypes.py`-Update still ab –
/// und die Oberfläche würde Endungen anbieten, die der Sync nicht erkennt.
struct DateitypAntwort: Codable {
    let typen: [DateitypGruppe]
    /// Was ohne jede Auswahl geladen würde.
    let standard: [String]

    struct DateitypGruppe: Codable, Identifiable, Equatable {
        let typ: String
        let endungen: [String]
        var id: String { typ }
    }
}

// MARK: - Ermittelte Endungen je Bindung

/// Was **eine** Quellen-Bindung tatsächlich an Dateien anbietet
/// (`run.py endungen --json`).
///
/// Der Grund für diese eigene Antwort: Endungen lassen sich nur je Bindung
/// ermitteln, nicht je Quelle. Ein ILIAS-Kurs hat Übungsblätter (`.zip`,
/// `.py`), der nächste nicht – dieselbe Quelle, verschiedene Kurse. Eine
/// statische Liste je Plugin wäre hier schlicht falsch.
///
/// Deshalb hängt hier auch nur das *Ergebnis* einer konkreten Bindung, ohne
/// Dateiregeln: was der Nutzer auswählt, bleibt in `Fach`, unverändert.
struct EndungsEintrag: Identifiable, Codable, Equatable {
    /// Schlüssel `fachId:bindungKennung` – die Bindung ist das Eindeutige,
    /// nicht der Name des Fachs.
    let id: String
    let fach: String
    let fachId: Int?
    let quelle: String
    let bindung: String
    /// `nil` = noch nicht ermittelt. Bewusst **nicht** `[]`: eine leere Liste
    /// heißt "ermittelt, die Quelle hat nichts gefunden".
    let endungen: [String]?
    /// Nach Typ gruppiert, damit die Oberfläche nicht selbst sortieren muss.
    let typen: [DateitypAntwort.DateitypGruppe]
    /// Unix-Zeitpunkt der letzten Prüfung.
    let geprueft: Double
    let fehler: String?
    /// Der letzte erfolgreiche Stand, aber zu alt für eine Entscheidung.
    let veraltet: Bool
    let unterstuetzt: Bool

    enum CodingKeys: String, CodingKey {
        case id, fach, quelle, bindung, endungen, typen, geprueft, fehler
        case veraltet, unterstuetzt
        case fachId = "fach_id"
    }

    init(id: String, fach: String, fachId: Int?, quelle: String, bindung: String,
         endungen: [String]?, typen: [DateitypAntwort.DateitypGruppe],
         geprueft: Double, fehler: String?, veraltet: Bool, unterstuetzt: Bool) {
        self.id = id
        self.fach = fach
        self.fachId = fachId
        self.quelle = quelle
        self.bindung = bindung
        self.endungen = endungen
        self.typen = typen
        self.geprueft = geprueft
        self.fehler = fehler
        self.veraltet = veraltet
        self.unterstuetzt = unterstuetzt
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        fach = try c.decode(String.self, forKey: .fach)
        quelle = try c.decode(String.self, forKey: .quelle)
        bindung = try c.decodeIfPresent(String.self, forKey: .bindung) ?? "0"
        endungen = try c.decodeIfPresent([String].self, forKey: .endungen)
        typen = try c.decodeIfPresent([DateitypAntwort.DateitypGruppe].self,
                                      forKey: .typen) ?? []
        geprueft = try c.decodeIfPresent(Double.self, forKey: .geprueft) ?? 0
        fehler = try c.decodeIfPresent(String.self, forKey: .fehler)
        veraltet = try c.decodeIfPresent(Bool.self, forKey: .veraltet) ?? false
        unterstuetzt = try c.decodeIfPresent(Bool.self, forKey: .unterstuetzt) ?? true
        fachId = try c.decodeIfPresent(Int.self, forKey: .fachId)
        // Die Kennung kommt aus dem Python-Wert, damit beide Seiten denselben
        // Schlüssel benutzen – sonst fände die App ihren eigenen Eintrag nicht.
        id = "\(fachId.map(String.init) ?? fach)#\(bindung)"
    }

    /// Die Endungen als flache Menge – für „alle wählen/abwählen".
    var menge: Set<String> { Set(endungen ?? []) }

    /// Der Fall, in dem die Oberfläche die globale Liste zeigen muss: nichts
    /// Ermitteltes vorhanden.
    var istErmittelt: Bool { endungen != nil }
}

struct EndungsAntwort: Codable {
    let bindungen: [EndungsEintrag]
}
