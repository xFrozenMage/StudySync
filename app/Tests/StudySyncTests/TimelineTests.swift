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

    func testLetzteFolieVerwendetNeuestesDatumImKonfiguriertenOrdner() throws {
        let root = try ordner()
        defer { try? FileManager.default.removeItem(at: root) }
        let ziel = "Vorlesungsfolien"
        let fach = Fach(id: 1, name: "Mathe", plan: [:], regeln: Fach.defaultRegeln,
                        ziel: ["folie": ziel], extraktion: nil)
        try datei(root, "\(ziel)/Woche 01/Einführung.pdf", 19)
        let erwartet = try datei(root, "\(ziel)/Woche 02/Ableitungen.pptx", 26)
        try datei(root, "Folien/Andere Vorlesung.pdf", 28)

        let gefunden = TimelineScanner.letzteFolie(fach: fach, fachOrdner: root)
        XCTAssertEqual(gefunden?.resolvingSymlinksInPath(), erwartet.resolvingSymlinksInPath())
    }

    func testLetzteFolieOhneFolienIstNil() throws {
        let root = try ordner()
        defer { try? FileManager.default.removeItem(at: root) }
        let fach = Fach(id: 1, name: "Mathe", plan: [:], regeln: Fach.defaultRegeln,
                        ziel: [:], extraktion: nil)

        XCTAssertNil(TimelineScanner.letzteFolie(fach: fach, fachOrdner: root))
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
    func testPaketeOrdnenEindeutigeBeilagenAuchUeberWochenHinwegZu() throws {
        let root = try ordner().resolvingSymlinksInPath()
        defer { try? FileManager.default.removeItem(at: root) }
        let blatt3 = try datei(root, "Uebungen/Woche 03/exercise3.pdf", 19)
        let blatt4 = try datei(root, "Uebungen/Woche 04/exercise4.pdf", 26)
        try datei(root, "Uebungen/Woche 04/exercise4.docx", 27)
        try datei(root, "Uebungen/Woche 04/schema.sql", 27)
        try datei(root, "Uebungen/Woche 04/Hinweise zu Blatt 04.pdf", 27)
        try datei(root, "Sonstiges/Musterlösung Blatt 03.pdf", 29)
        let mehrdeutig = try datei(root, "Sonstiges/Lösung Blatt 03 und Blatt 04.pdf", 29)
        let folien = try datei(root, "Folien/Vorlesung.pdf", 26)
        try datei(root, "Folien/Vorlesung.pptx", 26)

        let pakete = TimelinePaket.gruppiere(TimelineScanner.scan(root: root),
                                            uebungsordner: root.appendingPathComponent("Uebungen"))
        let uebungen = pakete.filter { $0.kategorie == .uebung }
        XCTAssertEqual(uebungen.map { $0.hauptdatei.id.resolvingSymlinksInPath() },
                       [blatt4, blatt3].map { $0.resolvingSymlinksInPath() })
        XCTAssertEqual(uebungen.map(\.titel), ["Blatt 4", "Blatt 3"])
        XCTAssertEqual(uebungen.first { $0.blatt == 4 }?.beilagen.map(\.datei.name),
                       ["exercise4.docx", "Hinweise zu Blatt 04.pdf", "schema.sql"])
        XCTAssertEqual(uebungen.first { $0.blatt == 3 }?.beilagen.map(\.datei.name), ["Musterlösung Blatt 03.pdf"])
        XCTAssertEqual(pakete.filter { $0.kategorie == .sonstiges }.map(\.hauptdatei.name), [mehrdeutig.lastPathComponent])
        XCTAssertEqual(pakete.first { $0.hauptdatei.name == folien.lastPathComponent }?.beilagen.map(\.datei.name),
                       ["Vorlesung.pptx"])
    }

    func testLokaleDateienWerdenBeilagenOhneDieBlattreihenfolgeZuAendern() throws {
        let root = try ordner().resolvingSymlinksInPath()
        defer { try? FileManager.default.removeItem(at: root) }
        let blatt2 = try datei(root, "Uebungen/Woche 02/Blatt2.pdf", 5)
        let variante2 = try datei(root, "Uebungen/Woche 02/Blatt2 (1).pdf", 12)
        let blatt3 = try datei(root, "Uebungen/Woche 03/Blatt3.pdf", 19)
        let blatt4 = try datei(root, "Uebungen/Woche 04/Blatt4.pdf", 26)
        let syncDateien = [blatt4, blatt3, variante2, blatt2]
        let hashes = Dictionary(uniqueKeysWithValues: syncDateien.map { ($0.path, "test-hash") })
        try JSONEncoder().encode(hashes).write(to: root.appendingPathComponent(".datei_hashes.json"))
        try datei(root, "Uebungen/Woche 02/Logik Blatt 2.pdf", 29)
        try datei(root, "Uebungen/Woche 03/Logik Blatt 3.pdf", 29)
        try datei(root, "Uebungen/Woche 03/Scan vom Mittwoch.pdf", 29)

        let engine = EngineClient(projectDir: root)
        let pakete = TimelinePaket.gruppiere(TimelineScanner.scan(root: root),
                                            uebungsordner: root.appendingPathComponent("Uebungen"),
                                            syncDateipfade: engine.synchronisierteDateipfade())
        XCTAssertEqual(pakete.map(\.hauptdatei.url.standardizedFileURL.path), syncDateien.map(\.standardizedFileURL.path))
        XCTAssertEqual(pakete.map(\.kalenderwoche), [44, 43, 42, 41])
        XCTAssertEqual(pakete.map(\.blattAnzahl), [1, 1, 1, 1])
        XCTAssertEqual(pakete.map { $0.beilagen.map(\.datei.name) },
                       [[], ["Logik Blatt 3.pdf", "Scan vom Mittwoch.pdf"], [], ["Logik Blatt 2.pdf"]])
    }

    func testJeWocheUndKategorieEntstehtEinPaket() throws {
        let root = try ordner()
        defer { try? FileManager.default.removeItem(at: root) }
        try datei(root, "Uebungen/Woche 03/exercise3.pdf", 19)
        try datei(root, "Uebungen/Woche 04/exercise4.pdf", 21)
        try datei(root, "Uebungen/Woche 04/schema.sql", 22)
        try datei(root, "Folien/Vorlesung 1.pdf", 19)
        try datei(root, "Folien/Vorlesung 2.pdf", 21)
        try datei(root, "Folien/Vorlesung 3.pdf", 26)
        try datei(root, "Sonstiges/Glossar.txt", 19)
        try datei(root, "Sonstiges/Skript.pdf", 20)

        let pakete = TimelinePaket.gruppiere(TimelineScanner.scan(root: root),
                                            uebungsordner: root.appendingPathComponent("Uebungen"))
        let uebungen = pakete.filter { $0.kategorie == .uebung }
        XCTAssertEqual(uebungen.map(\.id), [.woche(.uebung, 202643)])
        let uebung = try XCTUnwrap(uebungen.first)
        XCTAssertEqual(uebung.blattAnzahl, 2)
        XCTAssertEqual(uebung.hauptdatei.name, "exercise4.pdf")
        XCTAssertEqual(uebung.beilagen.map(\.datei.name), ["exercise3.pdf", "schema.sql"])
        XCTAssertEqual(pakete.filter { $0.kategorie == .folie }.map(\.id),
                       [.woche(.folie, 202644), .woche(.folie, 202643)])
        let sonstiges = try XCTUnwrap(pakete.first { $0.kategorie == .sonstiges })
        XCTAssertEqual(sonstiges.hauptdatei.name, "Skript.pdf")
        XCTAssertEqual(sonstiges.beilagen.map(\.datei.name), ["Glossar.txt"])
    }

    func testKapitelGruppierenTeilfolienUndAnnotationenUeberWochenHinweg() throws {
        let root = try ordner()
        defer { try? FileManager.default.removeItem(at: root) }
        try datei(root, "Folien/Kapitel 10 Sicherheit.pdf", 19)
        try datei(root, "Folien/Kapitel2.pdf", 20)
        try datei(root, "Folien/Kapitel2.1.pdf", 21)
        try datei(root, "Folien/Kapitel2.1Annotiert_Teil2.pdf", 26)
        try datei(root, "Folien/Kapitel2.1_Annotiert_Teil1.pdf", 27)
        try datei(root, "Folien/Kapitel2.3.pdf", 26)
        try datei(root, "Folien/Kapitel2.3 (1).pdf", 26)
        try datei(root, "Folien/Kapitel3.pdf", 28)
        let hinweis = try datei(root, "Folien/Organisatorisches.pdf", 28)

        let wochen = TimelineScanner.scan(root: root)
        let uebungsordner = root.appendingPathComponent("Uebungen")
        let kapitel = TimelinePaket.gruppiere(wochen, uebungsordner: uebungsordner)
        XCTAssertEqual(kapitel.filter { $0.kalenderwoche == nil }.map(\.id), [.kapitel(2), .kapitel(3), .kapitel(10)])
        let paket = try XCTUnwrap(kapitel.first { $0.id == .kapitel(2) })
        XCTAssertEqual(paket.hauptdatei.name, "Kapitel2.pdf")
        XCTAssertEqual(paket.beilagen.map(\.datei.name), [
            "Kapitel2.1.pdf", "Kapitel2.1_Annotiert_Teil1.pdf", "Kapitel2.1Annotiert_Teil2.pdf",
            "Kapitel2.3.pdf", "Kapitel2.3 (1).pdf"
        ])
        XCTAssertEqual(kapitel.first { $0.id == .woche(.folie, 202644) }?.hauptdatei.name, hinweis.lastPathComponent)
        XCTAssertEqual(TimelinePaket.gruppiere(wochen, uebungsordner: uebungsordner, folienNachKapitel: false).map(\.id),
                       [.woche(.folie, 202644), .woche(.folie, 202643)])
    }

    func testFolienauswahlFiltertAuchVorschauUndGruppiertUnbenannteKapitelWeiterNachWoche() throws {
        let root = try ordner()
        defer { try? FileManager.default.removeItem(at: root) }
        try datei(root, "Folien/Kapitel2.pdf", 19)
        try datei(root, "Folien/Kapitel2.1_Annotiert_Teil1.pdf", 21)
        try datei(root, "Folien/Kapitel2.1Annotiert_Teil2.pdf", 26)
        try datei(root, "Folien/Kapitel2.2 nicht annotiert.pdf", 26)
        try datei(root, "Folien/Kapitel3 annotated.pdf", 27)
        try datei(root, "Folien/Vorlesung mit Anmerkungen.pdf", 27)

        let pakete = TimelinePaket.gruppiere(TimelineScanner.scan(root: root),
                                            uebungsordner: root.appendingPathComponent("Uebungen"))
        let kapitel2 = try XCTUnwrap(pakete.first { $0.id == .kapitel(2) })
        let mit = try XCTUnwrap(kapitel2.mitFolienauswahl(.annotiert))
        let ohne = try XCTUnwrap(kapitel2.mitFolienauswahl(.unannotiert))
        XCTAssertEqual(mit.id, kapitel2.id)
        XCTAssertEqual(mit.hauptdatei.name, "Kapitel2.1_Annotiert_Teil1.pdf")
        XCTAssertEqual(mit.beilagen.map(\.datei.name), ["Kapitel2.1Annotiert_Teil2.pdf"])
        XCTAssertEqual(ohne.hauptdatei.name, "Kapitel2.pdf")
        XCTAssertEqual(ohne.beilagen.map(\.datei.name), ["Kapitel2.2 nicht annotiert.pdf"])
        XCTAssertEqual(kapitel2.mitFolienauswahl(.alle)?.beilagen.count, 3)
        XCTAssertNil(pakete.first { $0.id == .kapitel(3) }?.mitFolienauswahl(.unannotiert))
        XCTAssertTrue(pakete.first { $0.id == .woche(.folie, 202644) }?.hatAnnotierteFolien == true)
    }

    func testPdfFristWirdDemBlattZugeordnetUndBehaeltUhrzeit() throws {
        let root = try ordner().resolvingSymlinksInPath()
        defer { try? FileManager.default.removeItem(at: root) }
        try datei(root, "Uebungen/Woche 04/exercise4.pdf", 26)
        let pakete = TimelinePaket.gruppiere(TimelineScanner.scan(root: root),
                                            uebungsordner: root.appendingPathComponent("Uebungen"))
        let kalender = Calendar.current
        let datum = try XCTUnwrap(kalender.date(from: DateComponents(year: 2026, month: 11, day: 27, hour: 14)))
        let termin = DashboardTermin(fachName: "Testfach", datum: datum, ganztags: false,
                                    titel: "Übungsblatt 4", hinweis: "", quelle: "Woche 04/exercise4.pdf")
        let blatt = try XCTUnwrap(pakete.first)
        let frist = try XCTUnwrap(TimelineFrist.zuordnen(pakete: pakete, termine: [termin])[blatt.id])
        XCTAssertFalse(frist.ganztags)
        XCTAssertEqual(frist.datum, datum)
    }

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
