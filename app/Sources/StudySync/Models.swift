import Foundation

/// Eine Quelle, die an ein Fach gebunden ist.
///
/// Der Anker ist `kennung`, nicht `quelle`: dieselbe Plattform kann zweimal an
/// einem Fach hängen (zwei ILIAS-Kurse, ein ILIAS-Kurs und ein Nextcloud-Share)
/// – nur die Bindung unterscheidet sie.
struct QuellenBindung: Identifiable, Codable, Equatable {
    let kennung: String
    let quelle: String
    var kursId: Int?
    var link: String?
    var felder: [String: String]?
    /// Endungs-Auswahl und Stichwort-Ausschluss **dieser** Quelle.
    ///
    /// `endungen: nil` heißt „keine Auswahl" – dann gilt exakt, was ohne die
    /// Datei-Regeln galt. Das ist ein Unterschied zu `endungen: []`, das
    /// „keine Dateien" bedeutet, und deshalb darf hier nichts erfunden werden.
    var regeln: Dateiregeln

    var id: String { kennung }

    struct Dateiregeln: Codable, Equatable {
        var endungen: [String]?
        var ausschlussStichworte: [String]?
        var includeStichworte: Bool?

        /// Leere Regeln: der Zustand ohne jede Auswahl.
        static let standard = Dateiregeln(endungen: nil, ausschlussStichworte: nil)

        var istLeer: Bool {
            (endungen?.isEmpty ?? true) && (ausschlussStichworte?.isEmpty ?? true) && ((includeStichworte ?? false) == false)
        }

        enum CodingKeys: String, CodingKey {
            case endungen
            case ausschlussStichworte = "ausschluss_stichworte"
            case includeStichworte = "include_stichworte"
        }

        init(endungen: [String]?, ausschlussStichworte: [String]?) {
            self.endungen = endungen
            self.ausschlussStichworte = ausschlussStichworte
        }

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            endungen = try c.decodeIfPresent([String].self, forKey: .endungen)
            ausschlussStichworte = try c.decodeIfPresent([String].self,
                                                        forKey: .ausschlussStichworte)
            // Bug 70: fehlte – include_stichworte ging beim Laden verloren und
            // „nur Stichworte einschließen“ war nach App-Neustart wirkungslos.
            includeStichworte = try c.decodeIfPresent(Bool.self,
                                                      forKey: .includeStichworte)
        }
    }

    enum CodingKeys: String, CodingKey {
        case kennung, quelle, link, felder, regeln
        case kursId = "kurs_id"
    }

    /// config.json schreibt "id", `fach quellen --json` liefert "kennung" –
    /// beides meint dasselbe. Als eigener Schlüsseltyp statt in `CodingKeys`:
    /// dort würde die Codable-Synthese einen passenden Eintrag verlangen und
    /// `encode` damit brechen.
    fileprivate struct FremderSchluessel: CodingKey {
        let stringValue: String
        var intValue: Int? { nil }
        init(_ wert: String) { stringValue = wert }
        init?(stringValue: String) { self.stringValue = stringValue }
        init?(intValue: Int) { nil }

        /// Liest das "id" einer Bindung – als Zahl oder als Zeichenkette.
        static func fremdeId(in decoder: Decoder) -> String? {
            guard let c = try? decoder.container(keyedBy: FremderSchluessel.self),
                  let wert = (try? c.decodeIfPresent(String.self, forKey: FremderSchluessel("id")))
                    ?? nil else { return nil }
            return wert
        }
    }

    init(kennung: String, quelle: String, kursId: Int? = nil, link: String? = nil,
         felder: [String: String]? = nil,
         regeln: Dateiregeln = .standard) {
        self.kennung = kennung
        self.quelle = quelle
        self.kursId = kursId
        self.link = link
        self.felder = felder
        self.regeln = regeln
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        quelle = try c.decode(String.self, forKey: .quelle)
        var kennung = try c.decodeIfPresent(String.self, forKey: .kennung)
        if kennung == nil {
            kennung = FremderSchluessel.fremdeId(in: decoder)
        }
        self.kennung = kennung ?? ""
        kursId = try c.decodeIfPresent(Int.self, forKey: .kursId)
        link = try c.decodeIfPresent(String.self, forKey: .link)
        felder = try c.decodeIfPresent([String: String].self, forKey: .felder)
        regeln = (try c.decodeIfPresent(Dateiregeln.self, forKey: .regeln)) ?? .standard
    }
}

struct Fach: Identifiable, Codable, Equatable {
    let id: Int
    var name: String
    var quelle: String?
    var link: String?
    var pfad: String?
    /// Plan-Zeiten pro Wochentag (mehrere Slots pro Tag möglich). Liest beim
    /// Decodieren zusätzlich das alte String-Format (Einzel-Zeit) kompatibel ein.
    var plan: [String: [String]]
    var regeln: Regeln
    var ziel: [String: String]
    var extraktion: Extraktion?
    /// Quellenspezifische Zusatzfelder (siehe QUELLE["felder"] in iliascore/quellen/).
    var felder: [String: String]?
    /// Die Quellen-Bindungen. Leeres Array = noch nicht migriert, dann gilt
    /// die alte Einzel-Quelle aus `quelle` (siehe `bindungen`).
    var quellen: [QuellenBindung]?
    /// Ausgeblendet, aber nicht gelöscht: bleibt im Ordner, wird nicht mehr
    /// automatisch synchronisiert und in der Seitenleiste eingeklappt gezeigt.
    var archiviert: Bool

    /// Ein selbst benannter Zielordner: Dateien, deren Name oder deren
    /// Fachordner eines der Stichworte enthält, landen direkt darin –
    /// ohne Wochenunterordner.
    struct EigeneRegel: Codable, Equatable, Identifiable {
        var ordner: String
        var stichworte: [String]

        var id: String { ordner }

        enum CodingKeys: String, CodingKey { case ordner, stichworte }

        init(ordner: String, stichworte: [String]) {
            self.ordner = ordner
            self.stichworte = stichworte
        }

        /// Alte oder von Hand editierte Einträge dürfen die App nicht
        /// blockieren: fehlende Felder gelten als leer statt zu scheitern.
        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            ordner = (try c.decodeIfPresent(String.self, forKey: .ordner)) ?? ""
            stichworte = (try c.decodeIfPresent([String].self, forKey: .stichworte)) ?? []
        }
    }

    struct Regeln: Codable, Equatable {
        var folie: [String]
        var uebung: [String]
        var ausschluss: [String]
        /// Reihenfolge ist bedeutsam: der erste passende eigene Ordner gewinnt.
        var eigene: [EigeneRegel]

        init(folie: [String], uebung: [String], ausschluss: [String],
             eigene: [EigeneRegel] = []) {
            self.folie = folie
            self.uebung = uebung
            self.ausschluss = ausschluss
            self.eigene = eigene
        }

        enum CodingKeys: String, CodingKey { case folie, uebung, ausschluss, eigene }

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            folie = (try c.decodeIfPresent([String].self, forKey: .folie)) ?? []
            uebung = (try c.decodeIfPresent([String].self, forKey: .uebung)) ?? []
            ausschluss = (try c.decodeIfPresent([String].self, forKey: .ausschluss)) ?? []
            eigene = (try c.decodeIfPresent([EigeneRegel].self, forKey: .eigene)) ?? []
        }
    }

    /// Per-Fach-Suchworte für die Abgabedatum-Extraktion. Wenn gesetzt, wird
    /// vor der globalen Regex gesucht, wann das Fach selbst die Abgabe nennt.
    struct Extraktion: Codable, Equatable {
        var suchbegriffe: [String]
    }

    enum CodingKeys: String, CodingKey {
        case id, name, quelle, link, pfad, plan, regeln, ziel, extraktion, felder
        case quellen, archiviert
    }

    /// Vorgaben für ein Fach, dessen `regeln`/`ziel` in der Datei fehlen.
    /// Wortgleich zu `DEFAULT_REGELN` und `DEFAULT_ZIEL` in
    /// `iliascore/config.py` – die App rechnet die Ordnernamen an zwei
    /// Stellen aus, und ein stiller Unterschied hieße, dass Dateien im
    /// Backend in „Uebungen" landen und in der App in „Uebungen" fehlen.
    static let defaultRegeln = Regeln(
        folie: ["folie", "slide", "skript", "vorlesung", "kapitel"],
        uebung: ["uebung", "übung", "blatt", "aufgabe", "exercise"],
        ausschluss: []
    )
    static let defaultZiel = ["uebung": "Uebungen", "folie": "Folien"]

    init(id: Int, name: String, quelle: String? = nil, link: String? = nil,
         pfad: String? = nil, plan: [String: [String]], regeln: Regeln,
         ziel: [String: String], extraktion: Extraktion?, felder: [String: String]? = nil,
         quellen: [QuellenBindung]? = nil, archiviert: Bool = false) {
        self.id = id
        self.name = name
        self.quelle = quelle
        self.link = link
        self.pfad = pfad
        self.plan = plan
        self.regeln = regeln
        self.ziel = ziel
        self.extraktion = extraktion
        self.felder = felder
        self.quellen = quellen
        self.archiviert = archiviert
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(Int.self, forKey: .id)
        name = try c.decode(String.self, forKey: .name)
        quelle = try c.decodeIfPresent(String.self, forKey: .quelle)
        link = try c.decodeIfPresent(String.self, forKey: .link)
        pfad = try c.decodeIfPresent(String.self, forKey: .pfad)
        // `regeln` und `ziel` sind optional, mit denselben Vorgaben wie in
        // `iliascore/config.py` (DEFAULT_REGELN / DEFAULT_ZIEL). Vorher stand
        // hier ein `decode`, und ein einzelnes Fach ohne diese Felder – etwa
        // eine von Hand angelegte oder noch nicht migrierte Datei – ließ die
        // App mit „config.json ist beschädigt" starten und zeigte *keine*
        // Fächer, obwohl der Rest der Datei in Ordnung war. Fehlende Regeln
        // sind ein Detail dieses Faches, kein Fehler der ganzen Liste.
        regeln = (try c.decodeIfPresent(Regeln.self, forKey: .regeln)) ?? Fach.defaultRegeln
        ziel = (try c.decodeIfPresent([String: String].self, forKey: .ziel))
            ?? Fach.defaultZiel
        extraktion = try c.decodeIfPresent(Extraktion.self, forKey: .extraktion)
        felder = try c.decodeIfPresent([String: String].self, forKey: .felder)
        quellen = try c.decodeIfPresent([QuellenBindung].self, forKey: .quellen)
        archiviert = (try c.decodeIfPresent(Bool.self, forKey: .archiviert)) ?? false
        // Bindungen ohne eigene Kennung bekommen ihre Position – sonst hätten
        // zwei von ihnen dieselbe leere ID, und die Oberfläche würde beim
        // Speichern einequelle treffen statt einer bestimmten.
        if let qs = quellen {
            quellen = qs.enumerated().map { index, b in
                b.kennung.isEmpty
                    ? QuellenBindung(kennung: "\(index)", quelle: b.quelle,
                                     kursId: b.kursId, link: b.link, felder: b.felder,
                                     regeln: b.regeln)
                    : b
            }
        }
        if let dict = try? c.decode([String: [String]].self, forKey: .plan) {
            plan = dict
        } else if let dict = try? c.decode([String: String].self, forKey: .plan) {
            plan = dict.mapValues { [$0] }
        } else {
            plan = [:]
        }
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encode(name, forKey: .name)
        try c.encodeIfPresent(quelle, forKey: .quelle)
        try c.encodeIfPresent(link, forKey: .link)
        try c.encodeIfPresent(pfad, forKey: .pfad)
        try c.encode(plan, forKey: .plan)
        try c.encode(regeln, forKey: .regeln)
        try c.encode(ziel, forKey: .ziel)
        try c.encodeIfPresent(extraktion, forKey: .extraktion)
        try c.encodeIfPresent(felder, forKey: .felder)
        try c.encodeIfPresent(quellen, forKey: .quellen)
        if archiviert { try c.encode(true, forKey: .archiviert) }
    }

    // MARK: - Quellen-Bindungen

    /// Die Bindungen des Fachs – aus der Liste, sonst aus dem alten Einzelstand.
    ///
    /// Die Synthese hier ist Absicht: die App soll ein Fach aus einer alten
    /// `config.json` genauso anzeigen können wie ein neues, ohne erst eine
    /// Migration abzuwarten. Die Kennung `"0"` stimmt mit der überein, die
    /// `iliascore.config.quelle_bindung_id` für die erste Bindung vergibt.
    var bindungen: [QuellenBindung] {
        if let q = quellen, !q.isEmpty { return q }
        return [QuellenBindung(
            kennung: "0",
            quelle: quelle ?? "ilias",
            kursId: id,
            link: link,
            felder: felder
        )]
    }

    func bindung(_ kennung: String) -> QuellenBindung? {
        bindungen.first { $0.kennung == kennung }
    }
}

struct Kurs: Identifiable, Codable, Equatable {
    let id: Int
    let name: String
}

struct Konfig: Codable {
    var selected_courses: [SavedCourse]?
    var download_dir: String
    var fach: [Fach]
    var kurse: [Kurs]

    struct SavedCourse: Codable {
        var id: Int
        var name: String
    }
}
// MARK: - Zielordner eines Faches

/// Wie `iliascore.organize.sanitize`: Fachnamen landen in Pfaden.
func dateiNameSafe(_ name: String) -> String {
    var s = name
    for ch in "\\/:*?\"<>|" {
        s = s.replacingOccurrences(of: String(ch), with: "_")
    }
    let t = s.trimmingCharacters(in: .whitespacesAndNewlines)
    // Bug 76: „.“ und „..“ sind kein leerer Pfadbestandteil, sondern ein
    // Verzeichnis-Verweis – als Fachordner wäre das ein Ausbruch aus dem
    // Zielordner. Alle-Punkte-Namen laufen deshalb ebenfalls auf „kurs“.
    if t.isEmpty || t.allSatisfy({ $0 == "." }) {
        return "kurs"
    }
    return t
}

extension Fach {
    /// Der Ordner, in den `Folien/`, `Uebungen/` und `Sonstiges/` gehen.
    ///
    /// Spiegelt `iliascore.organize.course_dir`. Beide Seiten müssen dieselbe
    /// Antwort geben – standen hier und dort verschiedene, zeigte die App einen
    /// anderen Ordner an, als die Engine beschreibt, und der Sync legte seine
    /// Dateien ins Leere.
    ///
    /// * Ohne `pfad`: `<downloadDir>/<Fachname>`.
    /// * Mit `pfad`: `<pfad>/<Fachname>` – der gewählte Ordner ist der
    ///   übergeordnete. Wer „Desktop“ wählt, bekommt `Desktop/Mathe II/`.
    ///   Vorher wären `Folien/` und `Uebungen/` direkt auf dem Desktop
    ///   gelandet und der Desktop wäre praktisch unbrauchbar.
    /// * Ausnahme: enthält `pfad` schon ein Fachordner-Gerüst, gilt er selbst
    ///   als Fachordner. In älteren Ständen war der gewählte Pfad nämlich
    ///   selbst der Fachordner; ohne diese Ausgabe rutschten solche Fächer
    ///   nach dem Update eine Ebene tiefer.
    func zielordner(downloadDir: String) -> URL {
        zielordner(pfad: pfad, standard: downloadDir)
    }

    /// Der Ordner, den das Fach **ohne** eigenen Speicherort bekommen würde.
    ///
    /// Für das Zurücksetzen: `zielordner(downloadDir:)` beantwortet „wo liegt
    /// es jetzt?“, hier braucht man „wo läge es ohne eigenen Pfad?“.
    func standardordner(downloadDir: String) -> URL {
        zielordner(pfad: nil, standard: downloadDir)
    }

    /// Welcher Fachordner entstünde, wenn dieser Pfad eingetragen würde?
    ///
    /// Für die Vorschau vor dem Speichern: die Rückfrage zeigt den Ordner an,
    /// der danach wirklich existiert. Aus „Desktop“ wird „Desktop/Mathe II“ –
    /// würde man hier den rohen Pfad anzeigen, verspräche die Oberfläche einen
    /// Ordner, den es nicht gibt.
    func zielordner(pfad neuerPfad: String?, standard: String) -> URL {
        let name = dateiNameSafe(self.name)
        guard let neuerPfad, !neuerPfad.isEmpty else {
            return URL(fileURLWithPath: standard).appendingPathComponent(name)
        }
        let ordner = URL(fileURLWithPath: neuerPfad)
        if istFachordner(ordner) { return ordner }
        return ordner.appendingPathComponent(name)
    }

    /// Liegt in `ordner` schon das Ordnergerüst eines Faches?
    ///
    /// Verlangt werden *beide* Sortierordner. Ein einzelner Ordner namens
    /// „Uebungen“ ist kein Beweis: auf einem Desktop oder in „Dokumente“ kann
    /// so einer zufällig liegen, und dann hielte die App den ganzen Desktop für
    /// den Fachordner. Umgekehrt hat ein echter Fachordner immer beide, weil
    /// der Sorter sie anlegt.
    func istFachordner(_ ordner: URL) -> Bool {
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: ordner.path, isDirectory: &isDir),
              isDir.boolValue
        else { return false }
        guard let vorhanden = try? FileManager.default.contentsOfDirectory(atPath: ordner.path)
        else { return false }
        return [ziel["folie"] ?? "Folien", ziel["uebung"] ?? "Uebungen"].allSatisfy { name in
            var istOrdner: ObjCBool = false
            return vorhanden.contains(name) && FileManager.default.fileExists(
                atPath: ordner.appendingPathComponent(name).path, isDirectory: &istOrdner) && istOrdner.boolValue
        }
    }

    /// Die festen Ordner, die StudySync im Fachordner anlegt: die beiden
    /// Sortierordner, `Sonstiges` und den Bestand der Altklausuren.
    ///
    /// Für das Entfernen eines Faches ist die Liste nicht zuständig: Welche
    /// Dateien StudySync geschrieben hat, weiß nur das Backend (Hash-Cache),
    /// und `run.py fach dateien` liefert sie. Diese Liste hier beschreibt
    /// Ordner-Namen – sie kann nicht unterscheiden, ob eine Datei in `Folien/`
    /// vom Sync oder vom Nutzer stammt.
    ///
    /// Spiegelt `build_kind()` + `SORTIER_ORDNER` in iliascore/organize.py.
    /// `Sonstiges` und `Altklausuren & Pruefungsmaterial` sind nicht
    /// umbenennbar, die beiden Sortierordner schon – deshalb kommen sie aus
    /// `ziel` und nicht als Konstanten.
    var sortierOrdner: [String] {
        var namen = ["Sonstiges", "Altklausuren & Pruefungsmaterial"]
        for key in ["folie", "uebung"] {
            if let n = ziel[key], !n.isEmpty { namen.append(n) }
        }
        return namen
    }
}
