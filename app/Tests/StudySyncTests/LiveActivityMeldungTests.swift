import SQLite3
import XCTest
@testable import StudySync

final class LiveActivityMeldungTests: XCTestCase {
    // MARK: - Download-Fortschritt

    func testDownloadStandFuelltSichBeiBekannterZielgroesse() {
        let stand = DynamicIslandDownloadStand(
            anzahl: 1, name: "Skript.pdf", groesse: 250, gesamt: 1000
        )
        XCTAssertEqual(stand.anteil, 0.25)
        XCTAssertEqual(stand.titel, "Skript.pdf")
        XCTAssertTrue(stand.groesseText.contains("von"))
    }

    func testDownloadStandKapptAnteilKnappUnterEins() {
        let stand = DynamicIslandDownloadStand(
            anzahl: 1, name: "Skript.pdf", groesse: 1000, gesamt: 1000
        )
        XCTAssertEqual(stand.anteil, 0.999)
    }

    func testDownloadStandOhneZielgroesseBleibtDrehend() {
        let stand = DynamicIslandDownloadStand(
            anzahl: 1, name: "Skript.pdf", groesse: 250, gesamt: nil
        )
        XCTAssertNil(stand.anteil)
        XCTAssertFalse(stand.groesseText.contains("von"))
    }

    func testDownloadStandSummiertBekannteZielgroessen() throws {
        let ordner = FileManager.default.temporaryDirectory
            .appendingPathComponent("studysync-download-ziel-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: ordner, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: ordner) }
        try Data(repeating: 0, count: 100).write(to: ordner.appendingPathComponent("A.pdf.crdownload"))
        try Data(repeating: 0, count: 50).write(to: ordner.appendingPathComponent("B.pdf.part"))

        let ziele: [String: Int64] = ["A.pdf": 400, "B.pdf": 200]
        let stand = try XCTUnwrap(DynamicIslandDownloads.ermittle(in: ordner) { _, name in
            ziele[name]
        })
        XCTAssertEqual(stand.anzahl, 2)
        XCTAssertEqual(stand.groesse, 150)
        XCTAssertEqual(stand.gesamt, 600)
        XCTAssertEqual(stand.anteil ?? 0, 0.25, accuracy: 0.0001)
    }

    func testDownloadStandDrehtWennEinZielUnbekanntIst() throws {
        let ordner = FileManager.default.temporaryDirectory
            .appendingPathComponent("studysync-download-unbekannt-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: ordner, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: ordner) }
        try Data(repeating: 0, count: 100).write(to: ordner.appendingPathComponent("A.pdf.crdownload"))
        try Data(repeating: 0, count: 50).write(to: ordner.appendingPathComponent("B.pdf.part"))

        let stand = try XCTUnwrap(DynamicIslandDownloads.ermittle(in: ordner) { _, name in
            name == "A.pdf" ? 400 : nil
        })
        XCTAssertNil(stand.gesamt)
        XCTAssertNil(stand.anteil)
    }

    func testSafariPlistLiefertZielgroesse() {
        let plist: [String: Any] = [
            "DownloadEntry": [
                "DestinationName": "Skript.pdf",
                "TotalBytes": 4096,
                "CurrentBytes": 1024,
            ],
        ]
        XCTAssertEqual(
            DynamicIslandDownloadMetadaten.gesamtgroesseAusPlist(plist, anzeigeName: "Skript.pdf"),
            4096
        )
    }

    func testFirefoxMetaDataLiefertZielgroesse() {
        XCTAssertEqual(
            DynamicIslandDownloadMetadaten.firefoxGesamtgroesse(
                ausMetaData: #"{"fileSize": 8192, "receivedBytes": 512}"#
            ),
            8192
        )
        XCTAssertNil(
            DynamicIslandDownloadMetadaten.firefoxGesamtgroesse(ausMetaData: "kein json")
        )
    }

    func testChromiumHistoryLiefertOffeneZielgroesse() throws {
        let db = FileManager.default.temporaryDirectory
            .appendingPathComponent("studysync-history-\(UUID().uuidString).sqlite")
        defer { try? FileManager.default.removeItem(at: db) }

        var handle: OpaquePointer?
        XCTAssertEqual(sqlite3_open(db.path, &handle), SQLITE_OK)
        let dbHandle = try XCTUnwrap(handle)
        defer { sqlite3_close(dbHandle) }
        XCTAssertEqual(sqlite3_exec(dbHandle, """
            CREATE TABLE downloads (target_path TEXT, total_bytes INTEGER, state INTEGER, start_time INTEGER);
            INSERT INTO downloads VALUES ('/Downloads/Fertig.pdf', 999, 1, 20);
            INSERT INTO downloads VALUES ('/Downloads/Alt.pdf', 111, 0, 10);
            INSERT INTO downloads VALUES ('/Downloads/Neu.pdf', 4096, 0, 30);
            """, nil, nil, nil), SQLITE_OK)

        XCTAssertEqual(
            DynamicIslandDownloadMetadaten.chromiumGesamtgroesse(
                history: db, anzeigeName: "Alt.pdf"
            ),
            111
        )
        XCTAssertEqual(
            DynamicIslandDownloadMetadaten.chromiumGesamtgroesse(
                history: db, anzeigeName: "Neu.pdf"
            ),
            4096
        )
        XCTAssertNil(
            DynamicIslandDownloadMetadaten.chromiumGesamtgroesse(
                history: db, anzeigeName: "Fertig.pdf"
            )
        )
    }

    // MARK: - Sync-Meldung

    func testDateiMeldungFasstNeueUndAktualisierteDateienZusammen() {
        let meldung = SyncDateiMeldung(
            fachName: "Mathe II",
            neueDateien: ["Blatt 1.pdf", "Ordner/Blatt 2.pdf", "Blatt 1.pdf"],
            aktualisierteDateien: ["Alt.pdf", "Alt.pdf"]
        )
        XCTAssertEqual(meldung.neueDateien, ["Blatt 1.pdf", "Blatt 2.pdf"])
        XCTAssertEqual(meldung.aktualisierteDateien, ["Alt.pdf"])
        XCTAssertEqual(meldung.titel, "2 neue Dateien · 1 Blatt aktualisiert")
        XCTAssertTrue(meldung.beschreibung.contains("Mathe II"))
        XCTAssertTrue(meldung.beschreibung.contains("Neu: Blatt 1.pdf, Blatt 2.pdf"))
        XCTAssertTrue(meldung.beschreibung.contains("Aktualisiert: Alt.pdf"))
    }

    func testDateiMeldungOhneNeueDateienZeigtNurAktualisiertes() {
        let meldung = SyncDateiMeldung(
            fachName: "Logik",
            neueDateien: [],
            aktualisierteDateien: ["Korrektur.pdf"]
        )
        XCTAssertEqual(meldung.titel, "1 Blatt aktualisiert")
        XCTAssertFalse(meldung.istLeer)
    }
}
