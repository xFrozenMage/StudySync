import XCTest
@testable import StudySync

final class DynamicIslandAblageTests: XCTestCase {
    private func ordner() throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("studysync-ablage-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    @discardableResult
    private func datei(_ root: URL, _ name: String, inhalt: String = "Inhalt") throws -> URL {
        let url = root.appendingPathComponent(name)
        try Data(inhalt.utf8).write(to: url)
        return url
    }

    @MainActor
    func testAblegenKopiertDateiUndUeberlebtNeustart() throws {
        let root = try ordner()
        let quelleOrdner = try ordner()
        defer {
            try? FileManager.default.removeItem(at: root)
            try? FileManager.default.removeItem(at: quelleOrdner)
        }

        let quelle = try datei(quelleOrdner, "Skript.pdf", inhalt: "Folien")
        let store = AblageStore(ordner: root)
        store.hinzufuegen([quelle])

        XCTAssertEqual(store.eintraege.map(\.name), ["Skript.pdf"])
        XCTAssertEqual(store.eintraege.first?.groesse, 6)
        let kopie = try XCTUnwrap(store.eintraege.first.map { store.url(fuer: $0) })
        XCTAssertEqual(try String(contentsOf: kopie, encoding: .utf8), "Folien")
        // Das Original bleibt unangetastet – die Ablage arbeitet mit Kopien.
        XCTAssertTrue(FileManager.default.fileExists(atPath: quelle.path))

        let neuGeladen = AblageStore(ordner: root)
        XCTAssertEqual(neuGeladen.eintraege.map(\.name), ["Skript.pdf"])
    }

    @MainActor
    func testGleicherNameWirdNummeriertUndFehlendeDateiFaelltRaus() throws {
        let root = try ordner()
        let quelleOrdner = try ordner()
        defer {
            try? FileManager.default.removeItem(at: root)
            try? FileManager.default.removeItem(at: quelleOrdner)
        }

        let quelle = try datei(quelleOrdner, "Skript.pdf")
        let store = AblageStore(ordner: root)
        store.hinzufuegen([quelle, quelle])

        XCTAssertEqual(Set(store.eintraege.map(\.name)), ["Skript.pdf", "Skript 2.pdf"])
        XCTAssertEqual(store.eintraege.count, 2)

        let verloren = try XCTUnwrap(store.eintraege.first)
        try FileManager.default.removeItem(at: store.url(fuer: verloren))
        let neuGeladen = AblageStore(ordner: root)
        XCTAssertEqual(neuGeladen.eintraege.count, 1)
    }

    @MainActor
    func testEntfernenLoeschtEintragAusIndex() throws {
        let root = try ordner()
        let quelleOrdner = try ordner()
        defer {
            try? FileManager.default.removeItem(at: root)
            try? FileManager.default.removeItem(at: quelleOrdner)
        }

        let store = AblageStore(ordner: root)
        store.hinzufuegen([try datei(quelleOrdner, "A.pdf"), try datei(quelleOrdner, "B.pdf")])
        let eintrag = try XCTUnwrap(store.eintraege.first)
        store.entferne(eintrag)

        XCTAssertEqual(store.eintraege.count, 1)
        XCTAssertFalse(store.eintraege.contains { $0.id == eintrag.id })
        XCTAssertEqual(AblageStore(ordner: root).eintraege.count, 1)
    }

    @MainActor
    func testGeteilteDateiWirdAusEingangUebernommen() throws {
        let root = try ordner()
        let eingang = try ordner()
        defer {
            try? FileManager.default.removeItem(at: root)
            try? FileManager.default.removeItem(at: eingang)
        }

        // Die Teilen-Erweiterung legt jede Datei in einem eigenen Unterordner ab.
        let paket = eingang.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: paket, withIntermediateDirectories: true)
        try Data("Folien".utf8).write(to: paket.appendingPathComponent("Folie.pdf"))

        let store = AblageStore(ordner: root)
        XCTAssertEqual(store.importiere(eingang), 1)
        XCTAssertEqual(store.eintraege.map(\.name), ["Folie.pdf"])
        let kopie = try XCTUnwrap(store.eintraege.first.map { store.url(fuer: $0) })
        XCTAssertEqual(try String(contentsOf: kopie, encoding: .utf8), "Folien")
        // Der Eingang ist danach leer und kann wiederverwendet werden.
        XCTAssertFalse(FileManager.default.fileExists(atPath: paket.path))
        XCTAssertEqual(store.importiere(eingang), 0)
    }
}
