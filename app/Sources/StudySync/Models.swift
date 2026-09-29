import Foundation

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
    }

    init(id: Int, name: String, quelle: String? = nil, link: String? = nil,
         pfad: String? = nil, plan: [String: [String]], regeln: Regeln,
         ziel: [String: String], extraktion: Extraktion?, felder: [String: String]? = nil) {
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
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(Int.self, forKey: .id)
        name = try c.decode(String.self, forKey: .name)
        quelle = try c.decodeIfPresent(String.self, forKey: .quelle)
        link = try c.decodeIfPresent(String.self, forKey: .link)
        pfad = try c.decodeIfPresent(String.self, forKey: .pfad)
        regeln = try c.decode(Regeln.self, forKey: .regeln)
        ziel = try c.decode([String: String].self, forKey: .ziel)
        extraktion = try c.decodeIfPresent(Extraktion.self, forKey: .extraktion)
        felder = try c.decodeIfPresent([String: String].self, forKey: .felder)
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