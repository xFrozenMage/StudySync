import XCTest
@testable import StudySync

final class SyncSchaetzungTests: XCTestCase {
    private let referenz = Date(timeIntervalSinceReferenceDate: 1_000_000)

    private func lauf(vor tage: Double, geprueft: Int = 100, geladen: Int = 0,
                      ende: Date = Date(timeIntervalSinceReferenceDate: 1_000_000)) -> SyncLauf {
        SyncLauf(ende: ende.addingTimeInterval(-tage * 86_400),
                 dauer: 60, geprueft: geprueft, geladen: geladen)
    }

    // MARK: - Erwartungswert

    func testErsterSyncHatNochKeineSchaetzung() {
        XCTAssertNil(SyncSchaetzung.erwartet(letzter: nil, rate: 3, jetzt: referenz))
        XCTAssertNil(SyncSchaetzung.fortschritt(letzter: nil, rate: 3, jetzt: referenz))
    }

    func testErwartungIstLetzterLaufPlusZuwachs() {
        // 5 neue Blätter pro Woche, letzter Lauf vor zwei Wochen: 100 + 10.
        let erwartet = SyncSchaetzung.erwartet(
            letzter: lauf(vor: 14, geprueft: 100),
            rate: 5,
            jetzt: referenz
        )
        XCTAssertEqual(erwartet, 110)
    }

    func testErwartungWaechstNichtOhneZeitabstand() {
        let erwartet = SyncSchaetzung.erwartet(
            letzter: lauf(vor: 0, geprueft: 100),
            rate: 40,
            jetzt: referenz
        )
        XCTAssertEqual(erwartet, 100)
    }

    // MARK: - Wochenrate

    func testRateIgnoriertDenErstenLauf() {
        // Der erste Lauf lädt den Bestand; nur die Zuwächse danach zählen.
        let laeufe = [
            lauf(vor: 14, geladen: 500),
            lauf(vor: 7, geladen: 2),
            lauf(vor: 0, geladen: 3),
        ]
        XCTAssertEqual(SyncSchaetzung.rate(laeufe), 2.5, accuracy: 0.001)
    }

    func testRateBrauchtMindestensEinenTag() {
        // Zwei Auto-Syncs im Minutentakt sind kein Wochenmaßstab.
        let laeufe = [
            lauf(vor: 0.01, geladen: 1),
            lauf(vor: 0, geladen: 1),
        ]
        XCTAssertEqual(SyncSchaetzung.rate(laeufe), 0)
    }

    func testRateOhneVergleichslaufIstNull() {
        XCTAssertEqual(SyncSchaetzung.rate([]), 0)
        XCTAssertEqual(SyncSchaetzung.rate([lauf(vor: 0, geladen: 7)]), 0)
    }

    // MARK: - Fortschritt

    func testRestzeitKommtOhneMessungAusDemLetztenLauf() {
        // 2 s je Datei aus dem letzten Lauf, 100 Dateien erwartet => 200 s.
        let fortschritt = SyncFortschritt(erwartet: 100, start: referenz, tempo: 2)
        XCTAssertEqual(try XCTUnwrap(fortschritt.restzeit(jetzt: referenz)), 200, accuracy: 0.5)
    }

    func testStartwertUebernimmtDasTempoDesLetztenLaufs() throws {
        let fortschritt = try XCTUnwrap(SyncSchaetzung.fortschritt(
            letzter: lauf(vor: 7, geprueft: 100),
            rate: 0,
            jetzt: referenz
        ))
        XCTAssertEqual(fortschritt.erwartet, 100)
        // Der letzte Lauf brauchte 60 s für 100 Dateien => 60 s Restzeit.
        XCTAssertEqual(try XCTUnwrap(fortschritt.restzeit(jetzt: referenz)), 60, accuracy: 0.5)
    }

    func testAnteilBleibtKurzVorEinsStehen() {
        var fortschritt = SyncFortschritt(erwartet: 10, start: referenz)
        for _ in 0..<20 { fortschritt.zaehle() }
        XCTAssertEqual(fortschritt.anteil, 0.999, accuracy: 0.0001)
    }

    func testRestzeitErstAbGenugZeilen() {
        var fortschritt = SyncFortschritt(erwartet: 100, start: referenz.addingTimeInterval(-10))
        for _ in 0..<3 { fortschritt.zaehle(jetzt: referenz.addingTimeInterval(-5)) }
        XCTAssertNil(fortschritt.restzeit(jetzt: referenz))
        XCTAssertNil(fortschritt.restzeitText(jetzt: referenz))
    }

    func testRestzeitFolgtDemBisherigenTempo() {
        var fortschritt = SyncFortschritt(erwartet: 100, start: referenz.addingTimeInterval(-10))
        fortschritt.zaehle(jetzt: referenz.addingTimeInterval(-10))
        for _ in 1..<20 { fortschritt.zaehle(jetzt: referenz) }
        // 20 Zeilen in 10 s, 80 übrig => 40 s.
        XCTAssertEqual(try XCTUnwrap(fortschritt.restzeit(jetzt: referenz)), 40, accuracy: 0.5)
    }

    func testPauseSetztDasTempoZurueck() {
        var fortschritt = SyncFortschritt(erwartet: 100, start: referenz.addingTimeInterval(-100))
        for _ in 0..<50 { fortschritt.zaehle(jetzt: referenz.addingTimeInterval(-100)) }
        fortschritt.pausiere(jetzt: referenz.addingTimeInterval(-10))
        fortschritt.zaehle(jetzt: referenz.addingTimeInterval(-10))
        for _ in 1..<10 { fortschritt.zaehle(jetzt: referenz) }
        // Seit dem Aufwachen 10 Zeilen in 10 s, 40 übrig => 40 s – nicht 67 s
        // aus der Zeit vor der Pause.
        XCTAssertEqual(try XCTUnwrap(fortschritt.restzeit(jetzt: referenz)), 40, accuracy: 0.5)
    }

    func testFastFertigWirdKurzBenannt() {
        var fortschritt = SyncFortschritt(erwartet: 6, start: referenz.addingTimeInterval(-3.2))
        fortschritt.zaehle(jetzt: referenz.addingTimeInterval(-3.2))
        for _ in 1..<5 { fortschritt.zaehle(jetzt: referenz) }
        XCTAssertEqual(fortschritt.restzeitText(jetzt: referenz), "gleich fertig")
    }

    // MARK: - Laufsteuerung

    func testErsterSyncZaehltUebersprungeneDateienFuerDenZweitenSync() throws {
        // Der erste Sync hat noch keinen Vergleichslauf (`fortschritt == nil`).
        // Trotzdem muss er seine Datei-Zeilen zählen, sonst bleibt der Ring
        // auch beim zweiten Sync beim drehenden Indikator.
        var steuerung = SyncLaufSteuerung(fachId: 7, fortschritt: nil, start: referenz)
        XCTAssertNil(steuerung.anteil)

        XCTAssertFalse(steuerung.zaehle("[ok] Anmeldung erfolgreich", jetzt: referenz))
        for i in 0..<11 {
            XCTAssertTrue(steuerung.zaehle("  [überspringen] unverändert: Blatt\(i).pdf",
                                           jetzt: referenz.addingTimeInterval(1)))
        }
        XCTAssertEqual(steuerung.geprueft, 11)

        let ende = referenz.addingTimeInterval(120)
        let eintrag = try XCTUnwrap(steuerung.lauf(ende: ende, geladen: 0))
        XCTAssertEqual(eintrag.geprueft, 11)
        XCTAssertEqual(eintrag.dauer, 120, accuracy: 0.001)
        XCTAssertEqual(eintrag.geladen, 0)

        let naechster = try XCTUnwrap(SyncSchaetzung.fortschritt(
            letzter: eintrag, rate: 0, jetzt: ende
        ))
        XCTAssertEqual(naechster.erwartet, 11)
        XCTAssertEqual(naechster.anteil, 0)
        XCTAssertEqual(try XCTUnwrap(naechster.restzeit(jetzt: ende)), 120, accuracy: 0.5)
    }

    func testLaufsteuerungZaehltAuchMitVorhandenerSchaetzungGenauEinmal() throws {
        let fortschritt = SyncFortschritt(erwartet: 2, start: referenz)
        var steuerung = SyncLaufSteuerung(fachId: nil, fortschritt: fortschritt, start: referenz)
        XCTAssertEqual(steuerung.anteil, 0)

        XCTAssertTrue(steuerung.zaehle("  [ok] A.pdf", jetzt: referenz))
        XCTAssertTrue(steuerung.zaehle("  [neu] B.pdf -> Folien/B.pdf", jetzt: referenz))
        XCTAssertFalse(steuerung.zaehle("  [i] 2 Dateien geladen", jetzt: referenz))

        XCTAssertEqual(steuerung.geprueft, 2)
        XCTAssertEqual(try XCTUnwrap(steuerung.anteil), 0.999, accuracy: 0.0001)
        let eintrag = try XCTUnwrap(steuerung.lauf(ende: referenz.addingTimeInterval(10), geladen: 1))
        XCTAssertEqual(eintrag.geprueft, 2)
        XCTAssertEqual(eintrag.geladen, 1)
    }

    func testLaufOhneDateizeilenWirdNichtGespeichert() {
        let steuerung = SyncLaufSteuerung(fachId: 1, fortschritt: nil, start: referenz)
        XCTAssertNil(steuerung.lauf(ende: referenz.addingTimeInterval(5), geladen: 0))
    }

    // MARK: - Verlauf

    func testVerlaufSpeichertProFach() throws {
        let name = "StudySyncTests.SyncVerlauf.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }

        XCTAssertTrue(SyncVerlaufSpeicher.laeufe(fuer: 7, defaults: defaults).isEmpty)

        let eintrag = SyncLauf(ende: referenz, dauer: 12, geprueft: 40, geladen: 3)
        SyncVerlaufSpeicher.merke(eintrag, fuer: 7, defaults: defaults)

        XCTAssertEqual(SyncVerlaufSpeicher.laeufe(fuer: 7, defaults: defaults), [eintrag])
        XCTAssertTrue(SyncVerlaufSpeicher.laeufe(fuer: 8, defaults: defaults).isEmpty)
        XCTAssertTrue(SyncVerlaufSpeicher.laeufe(fuer: nil, defaults: defaults).isEmpty)
    }

    func testVerlaufWaechstNichtUnbegrenzt() throws {
        let name = "StudySyncTests.SyncVerlauf.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }

        for i in 0..<(SyncSchaetzung.maxLaeufe + 5) {
            SyncVerlaufSpeicher.merke(
                SyncLauf(ende: referenz.addingTimeInterval(Double(i)), dauer: 1,
                         geprueft: i, geladen: 0),
                fuer: nil,
                defaults: defaults,
                verschmelzenAb: 0
            )
        }

        let laeufe = SyncVerlaufSpeicher.laeufe(fuer: nil, defaults: defaults)
        XCTAssertEqual(laeufe.count, SyncSchaetzung.maxLaeufe)
        XCTAssertEqual(laeufe.last?.geprueft, SyncSchaetzung.maxLaeufe + 4)
    }

    func testSchnelleFolgelaeufeVerschmelzen() throws {
        let name = "StudySyncTests.SyncVerlauf.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }

        SyncVerlaufSpeicher.merke(
            SyncLauf(ende: referenz, dauer: 10, geprueft: 40, geladen: 2),
            fuer: 3, defaults: defaults
        )
        SyncVerlaufSpeicher.merke(
            SyncLauf(ende: referenz.addingTimeInterval(3600), dauer: 12, geprueft: 42, geladen: 1),
            fuer: 3, defaults: defaults
        )

        let laeufe = SyncVerlaufSpeicher.laeufe(fuer: 3, defaults: defaults)
        XCTAssertEqual(laeufe.count, 1)
        // Der jüngste Lauf bestimmt Erwartungswert und Tempo, die Neuzugänge
        // werden für die Wochenrate aufsummiert.
        XCTAssertEqual(laeufe.first?.geprueft, 42)
        XCTAssertEqual(laeufe.first?.geladen, 3)
    }
}
