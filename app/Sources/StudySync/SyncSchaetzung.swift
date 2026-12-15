import Foundation

/// Ein abgeschlossener Sync-Lauf – die Grundlage für die Schätzung des
/// nächsten. Bewusst klein gehalten: Der Verlauf ist kein Log, sondern nur
/// so viel, wie für Erwartungswert und Wochenrate nötig ist.
struct SyncLauf: Codable, Equatable {
    /// Ende des Laufs. Bezugspunkt für den Abstand zum nächsten Sync.
    let ende: Date
    let dauer: TimeInterval
    /// Abgearbeitete Datei-Zeilen der Engine (ok/neu/überspringen/version/
    /// fehler). Genau diese Zeilen prüft ein vergleichbarer Lauf wieder.
    let geprueft: Int
    /// Davon tatsächlich neu geladen – der Zuwachs an Blättern.
    let geladen: Int
}

/// Fortschritt eines laufenden Syncs, geschätzt aus dem letzten Lauf.
///
/// Die Engine meldet weder vorab die Zahl der Dateien noch einen Prozentwert.
/// Ein Ring, der nur dreht, sagt deshalb nichts über das Ende. Mit dem letzten
/// Lauf ist aber bekannt, wie viel Arbeit ein Sync dieses Fachs hat; die
/// bereits abgearbeiteten Zeilen füllen den Ring.
struct SyncFortschritt: Equatable {
    /// Erwartete Datei-Zeilen in diesem Lauf.
    let erwartet: Int
    private(set) var geprueft = 0

    /// Der Sync kann pausieren (Aufwachen, Netzwerk). Nach einer Pause zählt
    /// für die Restzeit nur das Tempo seit dem Neustart – sonst wäre sie um
    /// die Pausendauer zu groß.
    private var start: Date
    private var basis = 0
    /// Zeitpunkt der ersten abgearbeiteten Datei-Zeile. Anmeldung und
    /// Kursnavigation davor gehören nicht zum Tempo: Ohne diese Marke würde
    /// eine 20-Sekunden-Anmeldung die Restzeit in die Höhe treiben.
    private var ersteZeile: Date?
    /// Sekunden pro Datei aus dem letzten Lauf. Damit gibt es schon vor der
    /// ersten Zeile eine Restzeit-Schätzung; sobald genug Zeilen da sind,
    /// ersetzt das gemessene Tempo diesen Wert.
    private let tempo: TimeInterval?

    init(erwartet: Int, start: Date, tempo: TimeInterval? = nil) {
        self.erwartet = erwartet
        self.start = start
        self.tempo = tempo
    }

    /// Anteil der geschätzten Arbeit, gedeckelt knapp unter 1: Der Ring soll
    /// erst mit dem Ende des Syncs voll werden, nicht schon mittendrin.
    var anteil: Double {
        guard erwartet > 0 else { return 0 }
        return min(0.999, Double(geprueft) / Double(erwartet))
    }

    mutating func zaehle(jetzt: Date = Date()) {
        if ersteZeile == nil { ersteZeile = jetzt }
        geprueft += 1
    }

    mutating func pausiere(jetzt: Date = Date()) {
        basis = geprueft
        start = jetzt
        ersteZeile = nil
    }

    /// Restzeit aus dem gemessenen Tempo; solange das zu dünn wäre (wenige
    /// Zeilen, kaum Zeit verstrichen), aus dem Tempo des letzten Laufs.
    func restzeit(jetzt: Date = Date()) -> TimeInterval? {
        let messStart = max(start, ersteZeile ?? start)
        let seitStart = jetzt.timeIntervalSince(messStart)
        let erledigt = geprueft - basis
        guard erwartet > geprueft else { return nil }
        if erledigt >= 5, seitStart >= 3 {
            let proSekunde = Double(erledigt) / seitStart
            if proSekunde > 0 {
                return Double(erwartet - geprueft) / proSekunde
            }
        }
        if let tempo, tempo > 0 {
            return tempo * Double(erwartet - geprueft)
        }
        return nil
    }

    /// „noch ca. 2 Min.“ – oder `nil`, solange keine Schätzung möglich ist.
    func restzeitText(jetzt: Date = Date()) -> String? {
        guard let rest = restzeit(jetzt: jetzt) else { return nil }
        if rest < 5 { return "gleich fertig" }
        if rest < 60 { return "noch ca. \(max(5, Int((rest / 5).rounded()) * 5)) s" }
        if rest < 3600 { return "noch ca. \(max(1, Int((rest / 60).rounded()))) Min." }
        let stunden = Int(rest / 3600)
        let minuten = Int((rest.truncatingRemainder(dividingBy: 3600) / 60).rounded())
        return "noch ca. \(stunden) Std. \(minuten) Min."
    }
}

/// Rechnet aus dem Verlauf die erwartete Arbeit des nächsten Laufs.
enum SyncSchaetzung {
    /// Höchstens so viele Einträge je Fach. Mit dem Verschmelzungsabstand
    /// unten deckt der Verlauf damit rund drei Wochen ab – genug, um eine
    /// Wochenrate zu bilden. Ältere Läufe sagen über das aktuelle Semester
    /// nichts mehr und würden die Rate nur verwässern.
    static let maxLaeufe = 84

    /// Abstand, unter dem ein neuer Lauf mit dem letzten Eintrag verschmilzt.
    /// Der Auto-Sync läuft alle 30 Sekunden; ohne diese Grenze bestünde der
    /// Verlauf aus den letzten Minuten und die Wochenrate bliebe für immer 0.
    static let verschmelzungsAbstand: TimeInterval = 6 * 3600

    /// Erwartete Datei-Zeilen des kommenden Laufs.
    ///
    /// Grundlage ist der letzte Lauf: Er prüft wieder alles, was schon im
    /// Ordner liegt. Dazu kommen die Blätter, die seitdem hinzugekommen sind –
    /// geschätzt aus der Wochenrate der bisherigen Läufe. `nil` beim ersten
    /// Sync eines Fachs: Ohne Vergleichslauf gibt es keinen Erwartungswert.
    static func erwartet(letzter: SyncLauf?, rate: Double, jetzt: Date) -> Int? {
        guard let letzter, letzter.geprueft > 0 else { return nil }
        let wochen = max(0, jetzt.timeIntervalSince(letzter.ende)) / 604_800
        let neue = Int((max(0, rate) * wochen).rounded())
        return letzter.geprueft + max(0, neue)
    }

    /// Neue Blätter pro Woche aus dem Verlauf.
    ///
    /// Der erste Lauf eines Fachs lädt den ganzen Bestand – er ist Ausgangs-
    /// punkt, nicht Zuwachs, und bleibt deshalb außen vor. Unter einem Tag
    /// Beobachtungszeitraum gibt es keine Rate: Ein 30-Sekunden-Auto-Sync
    /// würde sonst aus einem einzelnen neuen Blatt Hunderte pro Woche machen.
    static func rate(_ laeufe: [SyncLauf]) -> Double {
        let sortiert = laeufe.sorted { $0.ende < $1.ende }
        guard sortiert.count >= 2,
              let erster = sortiert.first,
              let letzter = sortiert.last else { return 0 }
        let tage = letzter.ende.timeIntervalSince(erster.ende) / 86_400
        guard tage >= 1 else { return 0 }
        let neu = sortiert.dropFirst().reduce(0) { $0 + $1.geladen }
        return Double(neu) * 7 / tage
    }

    /// Startwert für einen laufenden Sync – `nil`, solange es keinen
    /// Vergleichslauf gibt (erster Sync des Fachs).
    static func fortschritt(letzter: SyncLauf?, rate: Double, jetzt: Date) -> SyncFortschritt? {
        guard let erwartet = erwartet(letzter: letzter, rate: rate, jetzt: jetzt) else { return nil }
        let tempo = letzter.flatMap { lauf -> TimeInterval? in
            guard lauf.geprueft > 0, lauf.dauer > 0 else { return nil }
            return lauf.dauer / Double(lauf.geprueft)
        }
        return SyncFortschritt(erwartet: erwartet, start: jetzt, tempo: tempo)
    }
}

/// Zählt die Ergebniszeilen eines laufenden Syncs für Verlauf und Schätzung.
///
/// Der Zähler darf nicht davon abhängen, ob es schon eine Schätzung gibt:
/// Genau der erste Sync eines Fachs hat noch keinen Vergleichslauf – er muss
/// aber trotzdem die Zahl seiner Datei-Zeilen festhalten, damit der zweite
/// Sync schätzen kann. Deshalb zählt `geprueft` unabhängig vom `fortschritt`.
struct SyncLaufSteuerung {
    let fachId: Int?
    let start: Date
    private(set) var fortschritt: SyncFortschritt?
    private(set) var geprueft = 0

    var anteil: Double? { fortschritt?.anteil }
    var restzeitText: String? { fortschritt?.restzeitText() }

    init(fachId: Int?, fortschritt: SyncFortschritt?, start: Date) {
        self.fachId = fachId
        self.fortschritt = fortschritt
        self.start = start
    }

    /// Zeilen, mit denen die Engine eine Datei abschließt – egal ob geladen,
    /// übersprungen oder ersetzt. Unindentierte `[ok]`-Zeilen (z. B. der
    /// Auto-Login) sind keine Dateien und zählen nicht.
    static let ergebnisMarker = ["  [ok] ", "  [neu] ", "  [überspringen] ",
                                 "  [version] ", "  [fehler] "]

    static func istErgebnisZeile(_ zeile: String) -> Bool {
        ergebnisMarker.contains(where: zeile.hasPrefix)
    }

    /// Nimmt eine Engine-Zeile auf. Gibt zurück, ob sie eine Ergebniszeile war.
    @discardableResult
    mutating func zaehle(_ zeile: String, jetzt: Date = Date()) -> Bool {
        guard Self.istErgebnisZeile(zeile) else { return false }
        geprueft += 1
        if fortschritt != nil {
            fortschritt?.zaehle(jetzt: jetzt)
        }
        return true
    }

    mutating func pausiere(jetzt: Date = Date()) {
        fortschritt?.pausiere(jetzt: jetzt)
    }

    /// Vergleichslauf für den nächsten Sync – auch ohne Schätzung in diesem.
    func lauf(ende: Date = Date(), geladen: Int) -> SyncLauf? {
        guard geprueft > 0 else { return nil }
        return SyncLauf(
            ende: ende,
            dauer: max(0, ende.timeIntervalSince(start)),
            geprueft: geprueft,
            geladen: geladen
        )
    }
}

/// Verlauf der letzten Syncs je Fach, gespeichert in `UserDefaults`.
///
/// Die Schlüssel sind bewusst grob: ein einzelnes Fach (`fach-<id>`) oder
/// „alle“ für einen Sammel-Sync. Eine Zuordnung der Engine-Zeilen zu Fächern
/// wäre nicht für jede Quelle möglich; der Sammel-Sync bekommt deshalb seine
/// eigene Historie statt einer geratenen Aufteilung.
enum SyncVerlaufSpeicher {
    static let schluessel = "sync.verlauf"

    static func schluessel(fuer fachId: Int?) -> String {
        fachId.map { "fach-\($0)" } ?? "alle"
    }

    static func laeufe(fuer fachId: Int?, defaults: UserDefaults = .standard) -> [SyncLauf] {
        alleLaeufe(defaults)[schluessel(fuer: fachId)] ?? []
    }

    static func merke(_ lauf: SyncLauf, fuer fachId: Int?,
                      defaults: UserDefaults = .standard,
                      verschmelzenAb: TimeInterval = SyncSchaetzung.verschmelzungsAbstand) {
        var alle = alleLaeufe(defaults)
        let key = schluessel(fuer: fachId)
        var liste = alle[key] ?? []
        if let letzter = liste.last,
           lauf.ende >= letzter.ende,
           lauf.ende.timeIntervalSince(letzter.ende) < verschmelzenAb {
            // Innerhalb des Fensters bleibt ein Eintrag: `geprueft` und `dauer`
            // des jüngsten Laufs, die Neuzugänge werden aufsummiert. So bleibt
            // der Erwartungswert aktuell, ohne den Verlauf zu fluten.
            liste[liste.count - 1] = SyncLauf(
                ende: lauf.ende,
                dauer: lauf.dauer,
                geprueft: lauf.geprueft,
                geladen: letzter.geladen + lauf.geladen
            )
        } else {
            liste.append(lauf)
        }
        alle[key] = Array(liste.suffix(SyncSchaetzung.maxLaeufe))
        if let daten = try? JSONEncoder().encode(alle) {
            defaults.set(daten, forKey: schluessel)
        }
    }

    static func alleLaeufe(_ defaults: UserDefaults = .standard) -> [String: [SyncLauf]] {
        guard let daten = defaults.data(forKey: schluessel),
              let alle = try? JSONDecoder().decode([String: [SyncLauf]].self, from: daten)
        else { return [:] }
        return alle
    }
}
