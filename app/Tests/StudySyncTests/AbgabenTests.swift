import XCTest
import CoreText
import PDFKit
@testable import StudySync

final class AbgabenTests: XCTestCase {
    private func datum(_ tag: Int, stunde: Int = 10, minute: Int = 0) -> Date {
        Calendar.autoupdatingCurrent.date(from: DateComponents(
            year: 2026, month: 11, day: tag, hour: stunde, minute: minute
        ))!
    }

    private func termin(_ quelle: String, tag: Int?, stunde: Int? = nil) -> Abgabetermin {
        Abgabetermin(blatt: 2, woche: 2,
                    datumKomponenten: tag.map {
                        DateComponents(year: 2026, month: 11, day: $0, hour: stunde,
                                       minute: stunde == nil ? nil : 0)
                    },
                    wochentag: nil, quelle: quelle, rohText: "")
    }

    func testVergangeneFristWirdNichtErneutVorgeschlagen() throws {
        let ordner = try temporaererOrdner()
        defer { try? FileManager.default.removeItem(at: ordner) }
        let speicher = AbgabenSpeicher(projektDir: ordner)
        let alt = termin("Woche 02/Blatt2.pdf", tag: 7, stunde: 12)
        let neu = termin("Woche 03/Blatt3.pdf", tag: 13, stunde: 12)
        let unbekannt = termin("Blatt4.pdf", tag: nil)

        XCTAssertEqual(speicher.ausstehende(fachId: 1, termine: [alt, neu, unbekannt],
                                           jetzt: datum(10)), [neu, unbekannt])
        speicher.markiereBestaetigt(fachId: 1, quelle: neu.quelle)
        XCTAssertEqual(speicher.ausstehende(fachId: 1, termine: [alt, neu], jetzt: datum(10)), [])
    }

    func testFristMitUhrzeitLaeuftExaktZurFristAb() {
        let abgabe = termin("Blatt2.pdf", tag: 10, stunde: 12)
        XCTAssertFalse(abgabe.istAbgelaufen(am: datum(10, stunde: 11, minute: 59)))
        XCTAssertTrue(abgabe.istAbgelaufen(am: datum(10, stunde: 12)))
    }

    func testGanztaegigeFristBleibtBisTagesendeOffen() {
        let abgabe = termin("Blatt2.pdf", tag: 10)
        XCTAssertFalse(abgabe.istAbgelaufen(am: datum(10, stunde: 23, minute: 59)))
        XCTAssertTrue(abgabe.istAbgelaufen(am: datum(11, stunde: 0)))
    }

    func testScanIgnoriertArchivkopienAberLiestNormaleUnterordner() async throws {
        let ordner = try temporaererOrdner()
        defer { try? FileManager.default.removeItem(at: ordner) }
        let pfade = ["Woche 02/Blatt2.pdf", "Woche 02/Archive/Blatt2.pdf",
                     "Woche 02/aRcHiV/Blatt2.pdf", "Woche 03/Unterordner/Blatt3.pdf"]
        for pfad in pfade { try schreibePDF(ordner.appendingPathComponent(pfad)) }

        let termine = await TerminExtraktor.extrahiereUebungen(in: ordner)
        XCTAssertEqual(Set(termine.map(\.quelle)),
                       Set(["Woche 02/Blatt2.pdf", "Woche 03/Unterordner/Blatt3.pdf"]))
        XCTAssertTrue(termine.allSatisfy { $0.datum != nil })
    }

    func testUebungsblattErkennungMitPraefixUndLoesungen() {
        XCTAssertTrue(TerminExtraktor.istUebungsBlatt("Woche 01/Logik Blatt 1.pdf"))
        XCTAssertTrue(TerminExtraktor.istUebungsBlatt("Woche 01/uebung01.pdf"))
        XCTAssertTrue(TerminExtraktor.istUebungsBlatt("Woche 01/Übungsblatt 2.pdf"))
        XCTAssertFalse(TerminExtraktor.istUebungsBlatt("Woche 01/uebung01_sol.pdf"))
        XCTAssertFalse(TerminExtraktor.istUebungsBlatt("Woche 03/Loesung_Blatt3.pdf"))
        XCTAssertFalse(TerminExtraktor.istUebungsBlatt("Folien/Kapitel1.pdf"))
    }

    func testWocheUndBlattAusPfad() {
        XCTAssertEqual(TerminExtraktor.wocheAus(quelle: "Woche 0 / Woche 03/Blatt.pdf"), 3)
        XCTAssertEqual(TerminExtraktor.wocheAus(quelle: "Woche0/Blatt0.pdf"), 0)
        XCTAssertEqual(TerminExtraktor.wocheAus(quelle: "KW 07/Blatt1.pdf"), 7)
        XCTAssertEqual(TerminExtraktor.blattAus(quelle: "Übung 2 Blatt 3.pdf"), 3)
        XCTAssertEqual(TerminExtraktor.blattAus(quelle: "Logik Blatt 1.pdf"), 1)
    }

    func testDatumUndUhrzeitAuchOhneFachStichworte() {
        let bs = TerminExtraktor.parse(
            "Dr. Tim Welschehold Freiburg, 23.10.2026 Betriebssysteme Ubungsblatt 1 Abgabe: als PDF auf ILIAS bis 30.10.2026, 12:00 Uhr.",
            quelle: "Woche 01/Blatt1.pdf"
        )
        XCTAssertEqual(bs?.datumKurz, "30.10.2026")
        XCTAssertEqual(bs?.zeitKurz, "12:00")

        let logik = TerminExtraktor.parse(
            "Logik fur Studierende der Informatik BLATT 1 Abgabe 02.11.2026 um 14 Uhr",
            quelle: "Woche 01/Blatt1.pdf"
        )
        XCTAssertEqual(logik?.datumKurz, "02.11.2026")
        XCTAssertEqual(logik?.zeitKurz, "14:00")

        XCTAssertNil(TerminExtraktor.parse(
            "Keine Abgabe, dieses Ubungsblatt dient nur zum Selbststudium. Abgabe: Keine Besprechung 2",
            quelle: "Woche 00/Blatt0.pdf"
        ))
    }

    func testDublettenUndLoesungenErzeugenNurEinenTermin() async throws {
        let ordner = try temporaererOrdner()
        defer { try? FileManager.default.removeItem(at: ordner) }
        let pfade = [
            "Woche 01/Blatt1.pdf",
            "Woche 01/Logik Blatt 1.pdf",
            "Woche 01/Blatt1 (1).pdf",
            "Woche 01/Blatt1.v1.pdf",
            "Woche 01/Blatt1_sol.pdf",
        ]
        for pfad in pfade { try schreibePDF(ordner.appendingPathComponent(pfad)) }

        let termine = await TerminExtraktor.extrahiereUebungen(in: ordner)
        XCTAssertEqual(termine.map(\.quelle), ["Woche 01/Blatt1.pdf"])
        XCTAssertEqual(termine.first?.datumKurz, "07.11.2026")
        XCTAssertEqual(termine.first?.zeitKurz, "12:00")
    }

    private func temporaererOrdner() throws -> URL {
        let ordner = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: ordner, withIntermediateDirectories: true)
        return ordner.resolvingSymlinksInPath()
    }

    private func schreibePDF(_ url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(),
                                               withIntermediateDirectories: true)
        var seite = CGRect(x: 0, y: 0, width: 600, height: 800)
        let kontext = try XCTUnwrap(CGContext(url as CFURL, mediaBox: &seite, nil))
        kontext.beginPDFPage(nil)
        kontext.textPosition = CGPoint(x: 40, y: 700)
        let text = NSAttributedString(string: "Abgabe: 07.11.2026, 12:00 Uhr",
                                      attributes: [.font: CTFontCreateWithName("Helvetica" as CFString, 14, nil)])
        CTLineDraw(CTLineCreateWithAttributedString(text), kontext)
        kontext.endPDFPage()
        kontext.closePDF()
    }
}
