import XCTest
@testable import StudySync

@MainActor
final class SyncWiederaufnahmeTests: XCTestCase {
    private enum TestFehler: Error { case normal }

    func testNormalerSyncLaeuftGenauEinmal() async throws {
        let steuerung = SyncWiederaufnahme(anlaufzeit: 0)
        var versuche = 0
        try await steuerung.ausfuehren(onWarten: { XCTFail("Kein Warten nötig") }) { _ in
            versuche += 1
        }
        XCTAssertEqual(versuche, 1)
    }

    func testUnterbrochenerSyncWirdErstNachEndeDesAltenVersuchsWiederholt() async throws {
        let steuerung = SyncWiederaufnahme(anlaufzeit: 0)
        var versuche = 0
        var aktiv = false
        try await steuerung.ausfuehren(onWarten: {}) { token in
            XCTAssertFalse(aktiv, "Zwei Versuche dürfen sich nicht überlappen")
            aktiv = true
            defer { aktiv = false }
            versuche += 1
            if versuche == 1 {
                steuerung.einschlafen()
                XCTAssertTrue(token.istAbgebrochen)
                steuerung.aufwachen()
                await Task.yield()
                throw CancellationError()
            }
            XCTAssertFalse(token.istAbgebrochen)
        }
        XCTAssertEqual(versuche, 2)
    }

    func testAuchErfolgreichBeendeterAlterVersuchWirdNachUnterbrechungGeprueft() async throws {
        let steuerung = SyncWiederaufnahme(anlaufzeit: 0)
        var versuche = 0
        try await steuerung.ausfuehren(onWarten: {}) { _ in
            versuche += 1
            if versuche == 1 { steuerung.aufwachen() }
        }
        XCTAssertEqual(versuche, 2)
    }

    func testMehrfachesZuklappenVerliertDenAuftragNicht() async throws {
        let steuerung = SyncWiederaufnahme(anlaufzeit: 0)
        var versuche = 0
        try await steuerung.ausfuehren(onWarten: {}) { token in
            versuche += 1
            if versuche <= 3 {
                steuerung.einschlafen()
                steuerung.aufwachen()
                try token.pruefe()
            }
        }
        XCTAssertEqual(versuche, 4)
    }

    func testVorDemStartZuklappenWartetBisAufwachfristAbgelaufenIst() async throws {
        var zeit = Date(timeIntervalSince1970: 100)
        var warteAufrufe = 0
        var steuerung: SyncWiederaufnahme!
        steuerung = SyncWiederaufnahme(anlaufzeit: 5, jetzt: { zeit }, warte: { _ in
            warteAufrufe += 1
            if warteAufrufe == 1 {
                steuerung.aufwachen()
            } else if warteAufrufe == 2 {
                zeit = zeit.addingTimeInterval(4)
                // Erneutes Zuklappen muss die alte Aufwachfrist ersetzen.
                steuerung.einschlafen()
                steuerung.aufwachen()
            } else {
                zeit = zeit.addingTimeInterval(5)
            }
        })
        steuerung.einschlafen()
        var versuche = 0
        try await steuerung.ausfuehren(onWarten: {}) { _ in
            XCTAssertEqual(warteAufrufe, 3)
            versuche += 1
        }
        XCTAssertEqual(versuche, 1)
    }

    func testNetzverlustWartetAufRueckkehrAuchOhneAutoSync() async throws {
        var steuerung: SyncWiederaufnahme!
        var warteAufrufe = 0
        steuerung = SyncWiederaufnahme(anlaufzeit: 0, warte: { _ in
            warteAufrufe += 1
            steuerung.netzGeaendert(erreichbar: true)
        })
        var versuche = 0
        try await steuerung.ausfuehren(onWarten: {}) { token in
            versuche += 1
            if versuche == 1 {
                steuerung.netzGeaendert(erreichbar: false)
                try token.pruefe()
            }
        }
        XCTAssertEqual(versuche, 2)
        XCTAssertEqual(warteAufrufe, 1)
    }

    func testAppBeendenStartetKeinenNeuenVersuch() async {
        let steuerung = SyncWiederaufnahme(anlaufzeit: 0)
        var versuche = 0
        do {
            try await steuerung.ausfuehren(onWarten: {}) { token in
                versuche += 1
                steuerung.beenden()
                XCTAssertTrue(token.istAbgebrochen)
            }
            XCTFail("Beenden muss den Auftrag abbrechen")
        } catch { XCTAssertTrue(error is CancellationError) }
        XCTAssertEqual(versuche, 1)
    }

    func testBeendenWaehrendDesWartens() async {
        var steuerung: SyncWiederaufnahme!
        steuerung = SyncWiederaufnahme(warte: { _ in steuerung.beenden() })
        steuerung.einschlafen()
        do {
            try await steuerung.ausfuehren(onWarten: {}) { _ in XCTFail("Kein neuer Prozess beim Beenden") }
            XCTFail("Abbruch erwartet")
        } catch { XCTAssertTrue(error is CancellationError) }
    }

    func testNormalerFehlerWirdNichtEndlosWiederholt() async {
        let steuerung = SyncWiederaufnahme(anlaufzeit: 0)
        var versuche = 0
        do {
            try await steuerung.ausfuehren(onWarten: {}) { _ in
                versuche += 1
                throw TestFehler.normal
            }
            XCTFail("Fehler erwartet")
        } catch { XCTAssertTrue(error is TestFehler) }
        XCTAssertEqual(versuche, 1)
    }

    func testNetzNochNichtBereitNachAufwachenWirdBegrenztWiederholt() async {
        let steuerung = SyncWiederaufnahme(anlaufzeit: 0, warte: { _ in })
        var versuche = 0
        do {
            try await steuerung.ausfuehren(onWarten: {}) { _ in
                versuche += 1
                if versuche == 1 { steuerung.aufwachen() }
                throw EngineError.timeout("connection timed out")
            }
            XCTFail("Dauerhafter Fehler muss gemeldet werden")
        } catch { }
        XCTAssertEqual(versuche, 5) // unterbrochen + Wiederaufnahme + 3 Netz-Neuversuche
    }

    func testAnmeldeFehlerNachAufwachenWirdNichtWiederholt() async {
        let steuerung = SyncWiederaufnahme(anlaufzeit: 0, warte: { _ in XCTFail("Kein Login-Retry") })
        var versuche = 0
        do {
            try await steuerung.ausfuehren(onWarten: {}) { _ in
                versuche += 1
                if versuche == 1 { steuerung.aufwachen() }
                throw EngineError.nonZero("Auto-Login fehlgeschlagen: connection timeout")
            }
            XCTFail("Anmeldefehler erwartet")
        } catch { }
        XCTAssertEqual(versuche, 2)
    }
}
