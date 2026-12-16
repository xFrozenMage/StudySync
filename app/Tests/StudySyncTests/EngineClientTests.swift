import XCTest
import Darwin
@testable import StudySync

final class EngineClientTests: XCTestCase {
    private func engineFixture(skript: String) throws -> (EngineClient, URL) {
        let ordner = FileManager.default.temporaryDirectory
            .appendingPathComponent("studysync-abbruch-\(UUID().uuidString)")
            .resolvingSymlinksInPath()
        let bin = ordner.appendingPathComponent("venv/bin")
        try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
        try Data("test".utf8).write(to: ordner.appendingPathComponent("venv/pyvenv.cfg"))
        try Data().write(to: ordner.appendingPathComponent("run.py"))
        let python = bin.appendingPathComponent("python")
        try Data(("#!/bin/sh\n" + skript).utf8).write(to: python)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: python.path)
        return (EngineClient(projectDir: ordner), ordner)
    }

    @MainActor
    func testAsyncAbschlussWartetAufAlleAusgabezeilen() async throws {
        let (engine, ordner) = try engineFixture(skript: "echo eins\necho zwei\necho drei\n")
        defer { try? FileManager.default.removeItem(at: ordner) }
        var zeilen: [String] = []
        try await engine.runAsync(["sync"]) { zeilen.append($0) }
        XCTAssertEqual(zeilen, ["eins", "zwei", "drei"])
    }

    func testAbbruchBeendetAuchEinenProzessDerSignaleIgnoriert() async throws {
        // Auch ein Kindprozess hält die Ausgabepipe offen und ignoriert TERM.
        // Nur den Elternprozess zu beenden würde readDataToEndOfFile aufhängen.
        let (engine, ordner) = try engineFixture(skript: """
        trap '' INT TERM
        /bin/sh -c 'trap "" INT TERM; /bin/sleep 15' &
        echo bereit
        while :; do :; done
        """)
        defer { try? FileManager.default.removeItem(at: ordner) }
        let bereit = expectation(description: "Engine gestartet")
        let token = EngineAbbruch()
        let lauf = Task.detached {
            try engine.run(["sync"], onLine: { zeile in
                if zeile == "bereit" { bereit.fulfill() }
            }, timeout: 10, abbruch: token)
        }
        await fulfillment(of: [bereit], timeout: 5)
        let start = Date()
        token.abbrechen()
        do {
            _ = try await lauf.value
            XCTFail("Abgebrochener Prozess darf keinen Erfolg melden")
        } catch { XCTAssertTrue(error is CancellationError, "\(error)") }
        XCTAssertLessThan(Date().timeIntervalSince(start), 8)
    }

    private let startFehler = """
    Fatal Python error: init_import_site: Failed to import the site module
    Python runtime state: initialized
    Traceback (most recent call last):
    PermissionError: [Errno 1] Operation not permitted: '/tmp/StudySync/venv/pyvenv.cfg'
    """

    func testPythonStartfehlerWirdBegrenztWiederholt() throws {
        var versuche = 0
        var pausen: [TimeInterval] = []
        let wert = try EngineClient.mitStartWiederholung(warte: { pausen.append($0) }) {
            versuche += 1
            if versuche < 3 { throw EngineError.nonZero(startFehler) }
            return "ok"
        }
        XCTAssertEqual(wert, "ok")
        XCTAssertEqual(versuche, 3)
        XCTAssertEqual(pausen, [0.5, 1])
    }

    func testDauerhafteZugriffssperreBrichtVerstaendlichAb() {
        var versuche = 0
        XCTAssertThrowsError(try EngineClient.mitStartWiederholung(warte: { _ in }) {
            versuche += 1
            throw EngineError.nonZero(startFehler)
        }) { error in
            guard case EngineError.projektZugriff = error else {
                return XCTFail("Erwartete Zugriffsmeldung, erhielt \(error)")
            }
            XCTAssertTrue(error.localizedDescription.contains("Dateien und Ordner"))
        }
        XCTAssertEqual(versuche, 4)
    }

    func testBereitsGestarteteEngineWirdNichtWiederholt() {
        // Auch ein späterer Subprozess kann denselben Python-Fehler ausgeben.
        // Sobald run.py selbst Ausgabe geliefert hat, ist Wiederholen unsicher.
        for ausgabe in ["Sync gestartet\n" + startFehler,
                        "PermissionError: [Errno 1] Operation not permitted: '/tmp/datei'",
                        startFehler.replacingOccurrences(of: "pyvenv.cfg", with: "anderes.cfg")] {
            var versuche = 0
            XCTAssertThrowsError(try EngineClient.mitStartWiederholung(warte: { _ in
                XCTFail("Laufender Sync darf nicht wiederholt werden")
            }) {
                versuche += 1
                throw EngineError.nonZero(ausgabe)
            })
            XCTAssertEqual(versuche, 1)
        }
    }

    func testNativeZugriffspruefungWirdWiederholt() throws {
        var versuche = 0
        let wert = try EngineClient.mitStartWiederholung(warte: { _ in }) {
            versuche += 1
            if versuche == 1 { throw EngineError.projektZugriff("/tmp/venv/pyvenv.cfg") }
            return 42
        }
        XCTAssertEqual(wert, 42)
        XCTAssertEqual(versuche, 2)
    }

    func testFehlendeUmgebungWirdNichtAlsBerechtigungsfehlerWiederholt() {
        var versuche = 0
        XCTAssertThrowsError(try EngineClient.mitStartWiederholung(warte: { _ in
            XCTFail("Fehlende Dateien sind kein vorübergehender Zugriffsfehler")
        }) {
            versuche += 1
            throw CocoaError(.fileReadNoSuchFile)
        })
        XCTAssertEqual(versuche, 1)
    }

    func testPlaywrightVerbindungsfehlerIstVerstaendlich() {
        let fehler = EngineError.nonZero("""
        Traceback (most recent call last):
        playwright._impl._errors.Error: Page.goto: net::ERR_CONNECTION_RESET at https://ilias.uni-freiburg.de/
        """)

        XCTAssertEqual(
            fehler.localizedDescription,
            "Verbindung zu ILIAS fehlgeschlagen. Prüfe deine Internetverbindung und ggf. das Uni-VPN und versuche es erneut."
        )
        XCTAssertFalse(fehler.localizedDescription.contains("Traceback"))
    }

    func testPlaywrightNavigationTimeoutWirdNichtAlsAbbruchBezeichnet() {
        let fehler = EngineError.nonZero("""
        Traceback (most recent call last):
        playwright._impl._errors.TimeoutError: Page.goto: Timeout 45000ms exceeded at https://ilias.uni-freiburg.de/
        """)

        XCTAssertTrue(fehler.localizedDescription.contains("nicht rechtzeitig geantwortet"))
        XCTAssertTrue(fehler.localizedDescription.contains("langsamen oder vorübergehend nicht erreichbaren Seite"))
        XCTAssertFalse(fehler.localizedDescription.contains("Verbindung zu ILIAS fehlgeschlagen"))
    }

    func testVerbindungsfehlerZuAnderemServerWirdNichtILIASZugeordnet() {
        let fehler = EngineError.nonZero(
            "playwright._impl._errors.Error: Page.goto: net::ERR_CONNECTION_RESET at https://example.org/"
        )

        XCTAssertEqual(
            fehler.localizedDescription,
            "Die Verbindung zu einem benötigten Server ist fehlgeschlagen. Prüfe deine Internetverbindung und versuche es erneut."
        )
    }

    func testUnbekannterEngineFehlerEnthaeltWeiterhinDiagnose() {
        let ausgabe = "Traceback (most recent call last):\nValueError: ungültige Antwort"
        let fehler = EngineError.nonZero(ausgabe)

        XCTAssertTrue(fehler.localizedDescription.contains(ausgabe))
    }

    func testTimeoutmeldungEnthaeltWeiterhinDiagnose() {
        let ausgabe = "Playwright TimeoutError: Page.wait_for_timeout"
        let fehler = EngineError.timeout(ausgabe)

        XCTAssertTrue(fehler.localizedDescription.contains("dauerte zu lange"))
        XCTAssertTrue(fehler.localizedDescription.contains(ausgabe))
    }
}
