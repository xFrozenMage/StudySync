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
}
