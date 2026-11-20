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

    func testLetztesUebungsblattFindetHoechsteBlattnummerImKonfiguriertenOrdner() throws {
        let root = try ordner()
        defer { try? FileManager.default.removeItem(at: root) }
        let ziel = "Übungen und Lösungen"
        let fach = Fach(id: 1, name: "Mathe", plan: [:], regeln: Fach.defaultRegeln,
                        ziel: ["uebung": ziel], extraktion: nil)
        let erwartet = try datei(root, "\(ziel)/Woche 10/Übungsblatt 10.PDF", 19)
        try datei(root, "\(ziel)/uebung09.pdf", 26)
        try datei(root, "\(ziel)/Woche 10/Übungsblatt 10_sol.pdf", 26)
        try datei(root, "\(ziel)/Woche 11/Lösungen/Blatt11.pdf", 27)
        try datei(root, "\(ziel)/Woche 11/Abgabe_Blatt11.pdf", 27)
        try datei(root, "\(ziel)/Woche 11/Archiv/Blatt11.pdf", 27)
        try datei(root, "\(ziel)/Woche 11/Blatt11.v1.pdf", 27)
        try datei(root, "\(ziel)/Woche 11/Blatt11.zip", 27)
        try datei(root, "Uebungen/Blatt12.pdf", 28)

        let gefunden = TimelineScanner.letztesUebungsblatt(fach: fach, fachOrdner: root)
        XCTAssertEqual(gefunden?.resolvingSymlinksInPath(), erwartet.resolvingSymlinksInPath())
    }

    func testLetztesUebungsblattOhneNummerVerwendetDateidatum() throws {
        let root = try ordner()
        defer { try? FileManager.default.removeItem(at: root) }
        let fach = Fach(id: 1, name: "Mathe", plan: [:], regeln: Fach.defaultRegeln,
                        ziel: [:], extraktion: nil)
        try datei(root, "Uebungen/Musterlösung Übungsblatt.pdf", 27)
        try datei(root, "Uebungen/Informationen.pdf", 27)
        XCTAssertNil(TimelineScanner.letztesUebungsblatt(fach: fach, fachOrdner: root))

        try datei(root, "Uebungen/Übungsblatt Einstieg.pdf", 19)
        let erwartet = try datei(root, "Uebungen/Übungsblatt Ableitungen.docx", 26)
        let gefunden = TimelineScanner.letztesUebungsblatt(fach: fach, fachOrdner: root)
        XCTAssertEqual(gefunden?.resolvingSymlinksInPath(), erwartet.resolvingSymlinksInPath())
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

extension TimelineTests {
    func testRegelordnerUndEigenstaendigerVersionsnameErscheinen() throws {
        let root = try ordner()
        defer { try? FileManager.default.removeItem(at: root) }
        try datei(root, "Formeln/Formelsammlung.v2.pdf", 19)
        try datei(root, "Formeln/Woche 1/Integral.pdf", 19)
        try datei(root, "Formeln/Woche 1/Integral.v1.pdf", 19)
        let dateien = TimelineScanner.scan(root: root, zusatzOrdner: ["Formeln"]).flatMap(\.sonstiges)
        XCTAssertEqual(Set(dateien.map(\.name)), ["Formelsammlung.v2.pdf", "Integral.pdf"])
        XCTAssertEqual(dateien.first(where: { $0.name == "Integral.pdf" })?.backups.count, 1)
    }

    func testNeuesFachUebernimmtKeinAltesDatum() throws {
        let root = try ordner()
        defer { try? FileManager.default.removeItem(at: root) }
        let speicher = root.appendingPathComponent(".timeline.json")
        let alt = try datei(root, "Folien/A.pdf", 19)
        XCTAssertEqual(TimelineScanner.scan(root: root, datumSpeicher: speicher).map(\.id), [202643])
        TimelineDatumsSpeicher.entferne(ordner: root, speicher: speicher)
        try FileManager.default.removeItem(at: alt)
        try datei(root, "Folien/A.pdf", 27)
        XCTAssertEqual(TimelineScanner.scan(root: root, datumSpeicher: speicher).map(\.id), [202644])
    }
}
