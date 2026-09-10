import Foundation

struct Fach: Identifiable, Codable, Equatable {
    let id: Int
    var name: String
    var quelle: String?
    var link: String?
    var pfad: String?
    var plan: [String: String]
    var regeln: Regeln
    var ziel: [String: String]
    var extraktion: Extraktion?

    struct Regeln: Codable, Equatable {
        var folie: [String]
        var uebung: [String]
        var ausschluss: [String]
    }

    /// Per-Fach-Suchworte für die Abgabedatum-Extraktion. Wenn gesetzt, wird
    /// vor der globalen Regex gesucht, wann das Fach selbst die Abgabe nennt.
    struct Extraktion: Codable, Equatable {
        var suchbegriffe: [String]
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