import XCTest
@testable import StudySync

final class DynamicIslandEinstellungenTests: XCTestCase {
    func testTeilenArgumenteSchaltenDieErweiterung() {
        XCTAssertEqual(
            DynamicIslandTeilen.argumente(aktiv: true),
            ["-e", "use", "-i", "de.studysync.ablage-share"]
        )
        XCTAssertEqual(
            DynamicIslandTeilen.argumente(aktiv: false),
            ["-e", "ignore", "-i", "de.studysync.ablage-share"]
        )
    }

    func testKatalogEnthaeltDieBekanntenPlugins() {
        let ids = Set(DynamicIslandPluginKatalog.alle.map(\.id))
        XCTAssertEqual(ids, ["ablage", "dateien"])
        for plugin in DynamicIslandPluginKatalog.alle {
            XCTAssertFalse(plugin.titel.isEmpty)
            XCTAssertFalse(plugin.beschreibung.isEmpty)
            XCTAssertFalse(plugin.hilfe.isEmpty)
        }
    }

    func testHotkeyLaesstSichWiederAbmelden() {
        let hotkey = DynamicIslandHotkey()
        hotkey.registriere()
        hotkey.abmelde()
        XCTAssertFalse(hotkey.registriert)
    }
}
