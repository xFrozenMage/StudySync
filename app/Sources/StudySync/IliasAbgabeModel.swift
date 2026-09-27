import Foundation

/// Eine gefundene ILIAS-Tutoratsgruppe (ilObjGroupGUI).
public struct IliasGroupEntry: Codable, Identifiable, Equatable {
    public var id: Int { refId }
    public let refId: Int
    public let title: String
    public let url: String
    public let isMember: Bool?

    enum CodingKeys: String, CodingKey {
        case refId = "ref_id"
        case title, url
        case isMember = "is_member"
    }
}

/// Eine wöchentliche ILIAS-Übungseinheit (ilExAssignment).
public struct IliasAssignmentEntry: Codable, Identifiable, Equatable {
    public var id: String { "\(week ?? 0)_\(assId ?? 0)_\(title)" }
    public let assId: Int?
    public let title: String
    public let week: Int?
    public let deadlineStr: String
    public let statusStr: String
    public let isOpen: Bool
    public let submittedFiles: [String]
    public let submissionUrl: String

    enum CodingKeys: String, CodingKey {
        case assId = "ass_id"
        case title, week
        case deadlineStr = "deadline_str"
        case statusStr = "status_str"
        case isOpen = "is_open"
        case submittedFiles = "submitted_files"
        case submissionUrl = "submission_url"
    }

    public var isAbgegeben: Bool {
        statusStr.lowercased().contains("abgegeben") && !statusStr.lowercased().contains("nicht abgegeben")
    }

    public var isFristAbgelaufen: Bool {
        !isOpen || statusStr.lowercased().contains("abgelaufen") || statusStr.lowercased().contains("beendet")
    }
}

/// Vollständige Antwort von `python run.py abgabe list --json`.
public struct IliasCourseAbgabeResponse: Codable {
    public let courseId: Int
    public let courseName: String
    public let groups: [IliasGroupEntry]
    public let selectedGroup: IliasGroupEntry?
    public let exerciseRefId: Int?
    public let exerciseTitle: String?
    public let assignments: [IliasAssignmentEntry]

    enum CodingKeys: String, CodingKey {
        case courseId = "course_id"
        case courseName = "course_name"
        case groups
        case selectedGroup = "selected_group"
        case exerciseRefId = "exercise_ref_id"
        case exerciseTitle = "exercise_title"
        case assignments
    }
}

/// Ergebnis eines Abgabe-Uploads oder Trockenlaufs.
public struct IliasUploadResult: Codable {
    public let status: String
    public let message: String
    public let screenshot: String?
}
