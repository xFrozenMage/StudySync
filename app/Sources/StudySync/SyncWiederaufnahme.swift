import Foundation

/// Ein Abbruch gehört zu genau einem Engine-Versuch, nie zu anderen Befehlen
/// wie Uploads oder dem Speichern von Einstellungen.
final class EngineAbbruch: @unchecked Sendable {
    private let lock = NSLock()
    private var abgebrochen = false

    var istAbgebrochen: Bool {
        lock.lock()
        defer { lock.unlock() }
        return abgebrochen
    }

    func abbrechen() {
        lock.lock()
        abgebrochen = true
        lock.unlock()
    }

    func pruefe() throws {
        if istAbgebrochen { throw CancellationError() }
    }
}

/// Behält denselben Sync-Auftrag einschließlich seiner Abschluss-Callbacks,
/// bis der unterbrochene Versuch beendet und der Mac wieder bereit ist.
@MainActor
final class SyncWiederaufnahme {
    private var generation = 0
    private var schlaeft = false
    private var online = true
    private var beendet = false
    private var bereitAb = Date.distantPast
    private var abbruch: EngineAbbruch?
    private let anlaufzeit: TimeInterval
    private let jetzt: () -> Date
    private let warte: (TimeInterval) async throws -> Void

    init(anlaufzeit: TimeInterval = 5, jetzt: @escaping () -> Date = Date.init,
         warte: @escaping (TimeInterval) async throws -> Void = {
             try await Task.sleep(nanoseconds: UInt64($0 * 1_000_000_000))
         }) {
        self.anlaufzeit = anlaufzeit
        self.jetzt = jetzt
        self.warte = warte
    }

    private func unterbreche() {
        generation += 1
        abbruch?.abbrechen()
    }

    func einschlafen() {
        schlaeft = true
        unterbreche()
    }

    func aufwachen() {
        // Auch ein Wake ohne vorher zugestelltes Sleep-Signal macht die alte
        // Verbindung unzuverlässig. Mehrfaches Zuklappen erneuert die Frist.
        unterbreche()
        schlaeft = false
        bereitAb = jetzt().addingTimeInterval(anlaufzeit)
    }

    func netzGeaendert(erreichbar: Bool) {
        if online && !erreichbar { unterbreche() }
        online = erreichbar
    }

    func beenden() {
        beendet = true
        unterbreche()
    }

    func ausfuehren(onWarten: () -> Void,
                    aktion: (EngineAbbruch) async throws -> Void) async throws {
        defer { abbruch = nil }
        var wiederaufnahme = false
        var netzVersuche = 0
        while true {
            var wartet = false
            while schlaeft || !online || jetzt() < bereitAb {
                try Task.checkCancellation()
                if beendet { throw CancellationError() }
                if !wartet { onWarten(); wartet = true }
                try await warte(0.2)
            }
            try Task.checkCancellation()
            if beendet { throw CancellationError() }
            let laufGeneration = generation
            let token = EngineAbbruch()
            abbruch = token
            var fehler: Error?
            do { try await aktion(token) }
            catch { fehler = error }
            abbruch = nil
            if beendet { throw CancellationError() }
            try Task.checkCancellation()
            if laufGeneration != generation {
                // Erst NACH Rückkehr der Engine erneut starten: Der alte
                // Prozess muss auch bei ignoriertem SIGTERM beendet sein.
                wiederaufnahme = true
                netzVersuche = 0
                onWarten()
                continue
            }
            if let fehler {
                if wiederaufnahme && netzVersuche < 3 && Self.istVoruebergehend(fehler) {
                    onWarten()
                    try await warte([1.0, 3.0, 10.0][netzVersuche])
                    netzVersuche += 1
                    continue
                }
                throw fehler
            }
            return
        }
    }

    private static func istVoruebergehend(_ error: Error) -> Bool {
        switch error {
        case EngineError.projektZugriff, EngineError.timeout: return true
        case EngineError.nonZero(let text):
            let t = text.lowercased()
            // Fehlende Anmeldung oder falsche Passwörter benötigen eine
            // Nutzeraktion und dürfen keine automatische Login-Schleife bilden.
            if ["anmeldung", "login", "session abgelaufen", "nicht eingeloggt"].contains(where: t.contains) {
                return false
            }
            return ["timeout", "timed out", "connection", "network", "net::",
                    "name resolution", "verbindung", "nicht erreichbar"].contains(where: t.contains)
        default: return false
        }
    }
}
