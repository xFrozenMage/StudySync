import Foundation

/// Ein einzelner Kurs aus dem KlaDaBa-Katalog (für die Suche / Picker-UI).
public struct KlaDaBaKurs: Codable, Identifiable, Equatable {
    public let id: Int
    public let name: String
}

/// Antwort des `altklausuren search --json` Befehls.
public struct KlaDaBaSucheAntwort: Codable {
    public let courses: [KlaDaBaKurs]
    public let lecturers: [KlaDaBaKurs]
}

public struct KlaDaBaAntwort: Codable {
    public let courseId: Int
    public let courseName: String
    public let lecturerId: Int?
    public let lecturerName: String?
    public let count: Int
    public let submissions: [KlaDaBaSubmission]

    enum CodingKeys: String, CodingKey {
        case courseId = "course_id"
        case courseName = "course_name"
        case lecturerId = "lecturer_id"
        case lecturerName = "lecturer_name"
        case count
        case submissions
    }
}

public struct KlaDaBaFileEntry: Codable, Identifiable {
    public var id: Int { fileId }
    public let fileId: Int
    public let url: String
    public let filename: String
    public let sizeStr: String

    enum CodingKeys: String, CodingKey {
        case fileId = "file_id"
        case url
        case filename
        case sizeStr = "size_str"
    }

    /// Lesbare Größe. Die KlaDaBa liefert sie als Text („4,8 MB“); passt da
    /// keine Zahl, steht im Listenfeld einfach der Originalwert.
    public var groesseText: String {
        let roh = sizeStr.trimmingCharacters(in: .whitespaces)
        if roh.isEmpty { return "" }
        return roh.replacingOccurrences(of: ",", with: ".")
    }
}

public struct KlaDaBaSubmission: Codable, Identifiable {
    public let id: Int
    public let semester: String
    public let typeName: String
    public let courseName: String
    public let lecturerName: String
    public let detailUrl: String
    public let subtype: String?
    public let files: [KlaDaBaFileEntry]?
    public let comment: String?
    public let category: String
    public let semesterFolder: String

    enum CodingKeys: String, CodingKey {
        case id, semester
        case typeName = "type_name"
        case courseName = "course_name"
        case lecturerName = "lecturer_name"
        case detailUrl = "detail_url"
        case subtype, files, comment, category
        case semesterFolder = "semester_folder"
    }

    public var isKlausur: Bool {
        category == "Altklausuren"
    }

    public var isProtokoll: Bool {
        category == "Gedaechtnisprotokolle"
    }

    public var isMaterial: Bool {
        category == "Zusammenfassungen & Material"
    }

    /// Die einzelnen Dozenten des Eintrags – das Feld kann mehrere enthalten
    /// („Prof. A, Prof. B“).
    public var dozenten: [String] {
        lecturerName
            .components(separatedBy: CharacterSet(charactersIn: ",&"))
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
    }

    public var dateiAnzahl: Int { files?.count ?? 0 }
    public var istLeer: Bool { dateiAnzahl == 0 }

    /// Kurzform fürs Suchfeld: Semester, Typ und Dozenten zusammen.
    var suchbegriff: String {
        [semester, typeName, lecturerName, category]
            .joined(separator: " ")
            .lowercased()
    }
}

/// Ein Ereignis aus `run.py altklausuren download --progress-json`.
///
/// Statt die Textausgabe des Engines zu parsen, liest die Oberfläche diese
/// strukturierten Zeilen. Jede Zeile ist ein eigenständiges JSON-Objekt mit
/// `event`; die Oberfläche leitet daraus Zähler und Liste ab.
public struct AltklausurEreignis: Decodable, Identifiable {
    public enum Art: String, Decodable {
        case kurs, katalog, gefiltert, auswahl, start
        case laedt, neu, vorhanden, leer, fehler
        case fertig, abbruch
    }

    public let event: Art
    public let kursName: String?
    public let ziel: String?
    public let auswahl: Int?

    public let gefunden: Int?
    public let vorher: Int?
    public let nachher: Int?
    public let gewaehlt: Int?
    public let verfuegbar: Int?
    public let fehlend: [Int]?

    public let gesamt: Int?
    public let neu: Int?
    public let vorhanden: Int?
    public let fehler: Int?
    public let ordner: String?

    public let submissionId: Int?
    public let datei: String?
    public let pfad: String?
    public let semester: String?
    public let typ: String?
    public let dozent: String?
    public let kategorie: String?
    public let groesse: Int?
    public let text: String?
    public let grund: String?

    enum CodingKeys: String, CodingKey {
        case event
        case kursName = "kurs_name"
        case ziel, auswahl, gefunden, vorher, nachher
        case gewaehlt, verfuegbar, fehlend
        case gesamt, neu, vorhanden, fehler, ordner
        case submissionId = "submission_id"
        case datei, pfad, semester, typ, dozent, kategorie, groesse, text, grund
    }

    public var id: String {
        "\(event.rawValue)-\(submissionId.map(String.init) ?? "-")-\(datei ?? "")-\(text ?? "")"
    }

    /// Menschlich lesbare Kurzzeile für die Fortschrittsliste.
    public var beschriftung: String {
        switch event {
        case .neu: return datei ?? "?"
        case .vorhanden: return datei ?? "?"
        case .laedt: return "lädt \(datei ?? "?") …"
        case .fehler: return "\(datei ?? "Eintrag"): \(text ?? "")"
        case .leer: return "\(semester ?? "") / \(typ ?? "") – keine Datei"
        case .abbruch: return grund ?? text ?? "Abgebrochen"
        case .auswahl where !(fehlend ?? []).isEmpty:
            return "\(fehlend!.count) ausgewählte Einträge nicht mehr verfügbar"
        default: return text ?? ""
        }
    }
}
