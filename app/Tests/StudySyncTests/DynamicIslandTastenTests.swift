import XCTest
@testable import StudySync

final class DynamicIslandTastenTests: XCTestCase {
    func testZiffernWaehlenDasPassendePlugin() {
        XCTAssertEqual(DynamicIslandTasten.pluginIndex(fuer: "1", anzahl: 2), 0)
        XCTAssertEqual(DynamicIslandTasten.pluginIndex(fuer: "2", anzahl: 2), 1)
        XCTAssertEqual(DynamicIslandTasten.pluginIndex(fuer: "4", anzahl: 4), 3)
    }

    func testZiffernAusserhalbDerPluginZahlWerdenIgnoriert() {
        XCTAssertNil(DynamicIslandTasten.pluginIndex(fuer: "0", anzahl: 4))
        XCTAssertNil(DynamicIslandTasten.pluginIndex(fuer: "5", anzahl: 4))
        XCTAssertNil(DynamicIslandTasten.pluginIndex(fuer: "1", anzahl: 0))
    }

    func testNichtZiffernWerdenNichtAbgefangen() {
        XCTAssertNil(DynamicIslandTasten.pluginIndex(fuer: "a", anzahl: 4))
        XCTAssertNil(DynamicIslandTasten.pluginIndex(fuer: "12", anzahl: 4))
        XCTAssertNil(DynamicIslandTasten.pluginIndex(fuer: nil, anzahl: 4))
    }
}
