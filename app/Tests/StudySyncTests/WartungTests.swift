import XCTest
@testable import StudySync

final class WartungTests: XCTestCase {
    private func schreibe(_ inhalt: String, in ordner: URL) throws {
        try inhalt.write(to: WartungStore.url(projektDir: ordner),
                         atomically: true, encoding: .utf8)
    }

    func testLiestAktivesFensterUndIgnoriertAbgelaufenes() throws {
        let tmp = FileManager.default.temporaryDirectory
            .appendingPathComponent("wartung-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmp) }

        let json = """
        {
          "version": 1,
          "hosts": {
            "ilias.uni-freiburg.de": {
              "host": "ilias.uni-freiburg.de",
              "bis": "2026-12-21T15:02:00+01:00",
              "erkannt": "2026-12-21T14:20:00+01:00",
              "grund": "Es findet ein ILIAS-Sicherheitsupdate statt.",
              "text": "In dieser Zeit ist ILIAS nicht verfügbar"
            },
            "alt.example.org": {
              "host": "alt.example.org",
              "bis": "2026-12-21T10:00:00+01:00",
              "erkannt": "2026-12-21T09:00:00+01:00",
              "grund": "alt"
            }
          }
        }
        """
        try schreibe(json, in: tmp)
        let jetzt = WartungStore.datumAusISO("2026-12-21T14:30:00+01:00")!
        let fenster = WartungStore.lese(projektDir: tmp, jetzt: jetzt)

        XCTAssertEqual(fenster.count, 1)
        let ilias = try XCTUnwrap(fenster["ilias.uni-freiburg.de"])
        XCTAssertEqual(ilias.label, "ILIAS")
        XCTAssertEqual(ilias.grund, "Es findet ein ILIAS-Sicherheitsupdate statt.")
        XCTAssertEqual(ilias.bis, WartungStore.datumAusISO("2026-12-21T15:02:00+01:00")!)
        XCTAssertEqual(ilias.bisText(jetzt: jetzt), "15:02 Uhr")
        XCTAssertNil(Wartung.fenster(fuerHost: "alt.example.org", in: Array(fenster.values)))
        XCTAssertNotNil(Wartung.fenster(fuerHost: "ILIAS.uni-freiburg.de", in: Array(fenster.values)))
    }

    func testAbgelaufenesFensterLaesstSofortWiederZu() throws {
        let tmp = FileManager.default.temporaryDirectory
            .appendingPathComponent("wartung-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmp) }
        try schreibe("""
        {"version": 1, "hosts": {"ilias.uni-freiburg.de": {
          "bis": "2026-12-21T15:02:00+01:00",
          "erkannt": "2026-12-21T14:20:00+01:00",
          "grund": "Update"
        }}}
        """, in: tmp)
        let danach = WartungStore.datumAusISO("2026-12-21T15:03:00+01:00")!
        XCTAssertTrue(WartungStore.lese(projektDir: tmp, jetzt: danach).isEmpty)
    }

    func testFehlendeOderKaputteDateiIstLeer() throws {
        let tmp = FileManager.default.temporaryDirectory
            .appendingPathComponent("wartung-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmp) }
        XCTAssertTrue(WartungStore.lese(projektDir: tmp).isEmpty)
        try schreibe("{kaputt", in: tmp)
        XCTAssertTrue(WartungStore.lese(projektDir: tmp).isEmpty)
        try schreibe(#"{"hosts": {"x": {"bis": "nonsense"}}}"#, in: tmp)
        XCTAssertTrue(WartungStore.lese(projektDir: tmp).isEmpty)
    }

    func testEngineFehlerZeigtLesbareWartungsmeldung() {
        let ausgabe = """
        [i] 1 Fach wird geladen
        [wartung] ILIAS ist gerade in Wartung (Sicherheitsupdate). Voraussichtlich wieder ab 15:02 Uhr – StudySync versucht es dann erneut, sobald ein Sync fällig ist.
        [wartung-json] {"host":"ilias.uni-freiburg.de"}
        Traceback (most recent call last):
          ...
        """
        let text = EngineError.nonZero(ausgabe).errorDescription ?? ""
        XCTAssertEqual(text, "ILIAS ist gerade in Wartung (Sicherheitsupdate). Voraussichtlich wieder ab 15:02 Uhr – StudySync versucht es dann erneut, sobald ein Sync fällig ist.")
        XCTAssertFalse(text.contains("Traceback"))
        XCTAssertNil(Wartung.meldungAusAusgabe("[fehler] normaler Fehler"))
    }

    func testISOZeitMitOffsetUndSekundenbruchteilen() {
        XCTAssertNotNil(WartungStore.datumAusISO("2026-12-21T15:02:00+01:00"))
        XCTAssertNotNil(WartungStore.datumAusISO("2026-12-21T14:02:00.123Z"))
        XCTAssertNil(WartungStore.datumAusISO(""))
        XCTAssertNil(WartungStore.datumAusISO("gestern"))
    }
}
