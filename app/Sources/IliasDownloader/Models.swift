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

    struct Regeln: Codable, Equatable {
        var folie: [String]
        var uebung: [String]
        var ausschluss: [String]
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