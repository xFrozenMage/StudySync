import XCTest
@testable import StudySync

final class DropFlowTests: XCTestCase {
    private func vorschlag(_ kategorie: String, woche: Int? = nil,
                           pfad: String = "/tmp/Analysis/Uebungen/Woche 3/Blatt.pdf")
        -> DropVorschlag {
        DropVorschlag(kategorie: kategorie, woche: woche, zielPfad: pfad,
                      dateiName: "Blatt.pdf")
    }

    // MARK: - Kategorieauswahl

    func testStandardVorschlagMarkiertGenauEineKategorie() {
        let optionen = vorschlag("uebung", woche: 3).wahlOptionen
        XCTAssertEqual(optionen.map(\.kategorie), ["folie", "uebung", "sonstiges"])
        XCTAssertEqual(optionen.filter(\.istVorschlag).map(\.kategorie), ["uebung"])
        XCTAssertEqual(optionen.map(\.titel), ["Folien", "Übungen", "Sonstiges"])
    }

    func testJedeKategorieKannVorgeschlagenWerden() {
        for kategorie in DropVorschlag.standardKategorien {
            let optionen = vorschlag(kategorie).wahlOptionen
            XCTAssertEqual(optionen.filter(\.istVorschlag).map(\.kategorie), [kategorie])
        }
    }

    func testEigenerOrdnerStehtVorDenStandardzielen() {
        let v = DropVorschlag(kategorie: "eigen", woche: nil,
                              zielPfad: "/tmp/Analysis/Meine Muster/Blatt.pdf",
                              dateiName: "Blatt.pdf")
        XCTAssertEqual(v.wahlOptionen.map(\.kategorie),
                       ["eigen", "folie", "uebung", "sonstiges"])
        XCTAssertEqual(v.wahlOptionen.first?.titel, "In Meine Muster")
        XCTAssertEqual(v.wahlOptionen.first?.istVorschlag, true)
        XCTAssertEqual(v.wahlOptionen.dropFirst().filter(\.istVorschlag).count, 0)
        XCTAssertEqual(v.hinweis, "In Meine Muster")
    }

    func testHinweisNenntDieWoche() {
        XCTAssertEqual(vorschlag("uebung", woche: 3).hinweis, "Übungen · Woche 3")
        XCTAssertEqual(vorschlag("uebung").hinweis, "Übungen")
        XCTAssertEqual(vorschlag("folie").hinweis, "Folien")
        XCTAssertEqual(vorschlag("sonstiges").hinweis, "Sonstiges")
    }

    func testKategoriesText() {
        XCTAssertEqual(DropVorschlag.kategoriesText("folie"), "Folien")
        XCTAssertEqual(DropVorschlag.kategoriesText("uebung"), "Übungen")
        XCTAssertEqual(DropVorschlag.kategoriesText("sonstiges"), "Sonstiges")
    }

    // MARK: - Prüfung vor dem Dialog

    @MainActor
    func testOrdnerWirdVorDemDialogAbgelehnt() throws {
        let ordner = FileManager.default.temporaryDirectory
            .appendingPathComponent("StudySyncTests.DropFlow.\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: ordner, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: ordner) }

        let flow = DropFlowModel(engine: EngineClient(projectDir: ordner))
        flow.starteMitDatei(ordner)

        guard case .fehler(let meldung) = flow.zustand else {
            return XCTFail("Ordner dürfen keinen Einlagern-Dialog öffnen")
        }
        XCTAssertTrue(meldung.contains("Ordner"))
        XCTAssertNil(flow.wartendeDatei)
    }

    @MainActor
    func testFehlendeDateiWirdAbgelehnt() {
        let flow = DropFlowModel(engine: EngineClient(projectDir: URL(fileURLWithPath: "/tmp")))
        flow.starteMitDatei(URL(fileURLWithPath: "/tmp/gibt-es-sicher-nicht-\(UUID()).pdf"))

        guard case .fehler = flow.zustand else {
            return XCTFail("Fehlende Datei darf keinen Dialog öffnen")
        }
    }

    @MainActor
    func testEinzelneDateiOeffnetDieFachauswahl() throws {
        let datei = FileManager.default.temporaryDirectory
            .appendingPathComponent("StudySyncTests.DropFlow.\(UUID().uuidString).pdf")
        try Data("%PDF-1.4".utf8).write(to: datei)
        defer { try? FileManager.default.removeItem(at: datei) }

        let flow = DropFlowModel(engine: EngineClient(projectDir: datei.deletingLastPathComponent()))
        flow.starteMitDatei(datei)

        guard case .auswahlFach = flow.zustand else {
            return XCTFail("Eine Datei muss zur Fachauswahl führen")
        }
        XCTAssertEqual(flow.wartendeDatei, datei)
        XCTAssertTrue(flow.zeigtFlow)
    }

    @MainActor
    func testAbbrechenBlendetDieKarteAus() throws {
        let datei = FileManager.default.temporaryDirectory
            .appendingPathComponent("StudySyncTests.DropFlow.\(UUID().uuidString).pdf")
        try Data("%PDF-1.4".utf8).write(to: datei)
        defer { try? FileManager.default.removeItem(at: datei) }

        let flow = DropFlowModel(engine: EngineClient(projectDir: datei.deletingLastPathComponent()))
        flow.starteMitDatei(datei)
        flow.abbrechen()

        guard case .inaktiv = flow.zustand else {
            return XCTFail("Abbrechen muss die Karte ausblenden")
        }
        XCTAssertFalse(flow.zeigtFlow)
        XCTAssertNil(flow.wartendeDatei)
    }
}
