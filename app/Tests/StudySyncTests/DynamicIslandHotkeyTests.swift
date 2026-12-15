import XCTest
@testable import StudySync

final class DynamicIslandHotkeyTests: XCTestCase {
    func testOptionDWirdGlobalRegistriert() {
        let hotkey = DynamicIslandHotkey()
        hotkey.registriere()
        XCTAssertTrue(hotkey.registriert,
                      "⌥D ließ sich nicht registrieren – vermutlich belegt eine andere App die Kombination.")
    }
}
