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
}
