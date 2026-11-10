import XCTest
@testable import StudySync

final class TimelineTests: XCTestCase {
    private func ordner() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    @discardableResult
    private func datei(_ root: URL, _ pfad: String, _ tag: Int, inhalt: String = "Inhalt") throws -> URL {
        let url = root.appendingPathComponent(pfad)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(inhalt.utf8).write(to: url)
        let datum = Calendar(identifier: .iso8601).date(from: DateComponents(year: 2026, month: 10, day: tag, hour: 12))!
        try FileManager.default.setAttributes([.creationDate: datum, .modificationDate: datum], ofItemAtPath: url.path)
        return url
    }

    func testWochenZeigenNurNeuzugaengeUndIgnorierenArchivkopien() throws {
        let root = try ordner()
        defer { try? FileManager.default.removeItem(at: root) }
        try datei(root, "Uebungen/Woche 01/Blatt1.pdf", 19)
        try datei(root, "Uebungen/Woche 02/Blatt2.pdf", 26)
        try datei(root, "Uebungen/Woche 02/Archive/Blatt1.pdf", 27)
        try datei(root, "Uebungen/Woche 02/aRcHiV/Abgabe.pdf", 27)
        try datei(root, "Uebungen/Blatt1.pdf", 26) // dieselbe Datei nochmals abgelegt
        try datei(root, "Folien/Neu.pdf", 26)
        let wochen = TimelineScanner.scan(root: root)
        XCTAssertEqual(wochen.map(\.id), [202643, 202644])
        XCTAssertEqual(wochen.map { $0.uebungen.map(\.name) }, [["Blatt1.pdf"], ["Blatt2.pdf"]])
        XCTAssertEqual(wochen.map { $0.folien.count }, [0, 1])
    }

    func testBestehendeVersionBleibtInUrsprungswoche() throws {
        let root = try ordner()
        defer { try? FileManager.default.removeItem(at: root) }
        try datei(root, "Folien/Vorlesung.pdf", 26, inhalt: "korrigiert")
        try datei(root, "Folien/Vorlesung.v1.pdf", 19)
        // Gleiche Namen in anderen Ordnern/Dateitypen dürfen keine Backups erben.
        try datei(root, "Folien/Extra/Vorlesung.pdf", 26, inhalt: "andere Vorlesung")
        try datei(root, "Folien/Vorlesung.txt", 26)
        let wochen = TimelineScanner.scan(root: root)
        XCTAssertEqual(wochen.map(\.id), [202643, 202644])
        XCTAssertEqual(wochen[0].folien.count, 1)
        XCTAssertEqual(wochen[0].folien[0].backups.count, 1)
        XCTAssertEqual(wochen[1].folien.count, 2)
        XCTAssertTrue(wochen[1].folien.allSatisfy { $0.backups.isEmpty })
    }

    func testErsterZeitpunktUeberlebtErsetzenUndGiltFuerMehrereFaecher() throws {
        let root = try ordner()
        defer { try? FileManager.default.removeItem(at: root) }
        let speicher = root.appendingPathComponent(".timeline.json")
        let fach1 = root.appendingPathComponent("Mathe")
        let fach2 = root.appendingPathComponent("Logik")
        let alt = try datei(fach1, "Folien/A.pdf", 19)
        try datei(fach2, "Folien/A.pdf", 26)
        XCTAssertEqual(TimelineScanner.scan(root: fach1, datumSpeicher: speicher).map(\.id), [202643])
        XCTAssertEqual(TimelineScanner.scan(root: fach2, datumSpeicher: speicher).map(\.id), [202644])
        try FileManager.default.removeItem(at: alt)
        try datei(fach1, "Folien/A.pdf", 27, inhalt: "neuer Inhalt")
        XCTAssertEqual(TimelineScanner.scan(root: fach1, datumSpeicher: speicher).map(\.id), [202643])
        XCTAssertEqual(TimelineScanner.scan(root: fach2, datumSpeicher: speicher).map(\.id), [202644])
    }
}
