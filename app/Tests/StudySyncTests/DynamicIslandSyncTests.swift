import AppKit
import XCTest
@testable import StudySync

final class DynamicIslandSyncTests: XCTestCase {
    func testRahmenLiegtMittigAnDerOberkante() throws {
        let bildschirm = NSRect(x: 0, y: 0, width: 1512, height: 982)
        let rahmen = try XCTUnwrap(DynamicIslandSyncGeometrie.rahmen(
            bildschirmRahmen: bildschirm,
            notchBreite: 180,
            notchHoehe: 32,
            erweiterung: 56
        ))

        XCTAssertEqual(rahmen.midX, bildschirm.midX)
        XCTAssertEqual(rahmen.maxY, bildschirm.maxY)
        XCTAssertEqual(rahmen.width, 420)
        XCTAssertEqual(rahmen.height, 32 + 4 + 3 + 34)
    }

    func testRahmenIstBreitGenugFuerDenFachnamen() {
        let rahmen = DynamicIslandSyncGeometrie.rahmen(
            bildschirmRahmen: NSRect(x: 0, y: 0, width: 1512, height: 982),
            notchBreite: 180,
            notchHoehe: 32,
            erweiterung: 56
        )
        XCTAssertEqual(rahmen?.width, 420)
    }

    func testOhneNotchGibtEsKeineErweiterung() {
        XCTAssertNil(DynamicIslandSyncGeometrie.rahmen(
            bildschirmRahmen: NSRect(x: 0, y: 0, width: 1920, height: 1080),
            notchBreite: 0,
            notchHoehe: 0,
            erweiterung: 56
        ))
    }

    func testDownloadNameEntferntTeilEndungDesBrowsers() {
        XCTAssertEqual(DynamicIslandDownloads.anzeigeName("Skript.pdf.crdownload"), "Skript.pdf")
        XCTAssertEqual(DynamicIslandDownloads.anzeigeName("Bild.png.download"), "Bild.png")
        XCTAssertEqual(DynamicIslandDownloads.anzeigeName("Video.mp4.part"), "Video.mp4")
        XCTAssertNil(DynamicIslandDownloads.anzeigeName("Fertig.pdf"))
    }

    func testDownloadStandFasstLaufendeDownloadsZusammen() throws {
        let ordner = FileManager.default.temporaryDirectory
            .appendingPathComponent("studysync-download-test-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: ordner, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: ordner) }
        try Data(repeating: 0, count: 100).write(to: ordner.appendingPathComponent("A.pdf.crdownload"))
        try Data(repeating: 0, count: 50).write(to: ordner.appendingPathComponent("B.pdf.part"))
        try Data(repeating: 0, count: 10).write(to: ordner.appendingPathComponent("Fertig.pdf"))

        let stand = try XCTUnwrap(DynamicIslandDownloads.ermittle(in: ordner))
        XCTAssertEqual(stand.anzahl, 2)
        XCTAssertEqual(stand.groesse, 150)
        XCTAssertEqual(stand.titel, "2 Downloads")
    }
}
