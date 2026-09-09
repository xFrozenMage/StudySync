import Foundation

/// Persistiert pro Fach, welche Abgabetermine schon vorgeschlagen (benachrichtigt),
/// bestätigt (→ Erinnerungen) bzw. verworfen ("Löschen") wurden. Liegt im
/// Projektordner (.abgaben_bestaetigt.json).
struct AbgabenSpeicher {
    let url: URL

    init(projektDir: URL) {
        url = projektDir.appendingPathComponent(".abgaben_bestaetigt.json")
    }

    /// Schützt alle Lese-Schreib-Zugriffe. Vorschläge/Abgaben können vom Main-
    /// und von Hintergrund-Tasks zeitgleich markiert werden; ohne Lock wären
    /// Read-Modify-Write-Verluste möglich (doppelte Vorschläge, verwaiste
    /// Einträge). NSLock ist nicht reentrant → innere Helfer (laden/speichern)
    /// dürfen niemals selbst synchron aufrufen.
    private static let lock = NSLock()

    private func synchron<T>(_ body: () -> T) -> T {
        Self.lock.lock()
        defer { Self.lock.unlock() }
        return body()
    }

    private struct Inhalt: Codable {
        var bestaetigt: [String: [String]] = [:]
        var vorgeschlagen: [String: [String]] = [:]
        var verworfen: [String: [String]] = [:]
    }

    private func laden() -> Inhalt {
        guard let data = try? Data(contentsOf: url),
              let inhalt = try? JSONDecoder().decode(Inhalt.self, from: data) else {
            return Inhalt()
        }
        return inhalt
    }

    private func speichern(_ inhalt: Inhalt) {
        if let data = try? JSONEncoder().encode(inhalt) {
            try? data.write(to: url, options: .atomic)
        }
    }

    private func anhaengen(_ liste: inout [String], quelle: String) {
        if !liste.contains(quelle) { liste.append(quelle) }
    }

    func bestaetigteQuellen(fachId: Int) -> Set<String> {
        synchron { Set(laden().bestaetigt[String(fachId)] ?? []) }
    }

    func vorgeschlageneQuellen(fachId: Int) -> Set<String> {
        synchron { Set(laden().vorgeschlagen[String(fachId)] ?? []) }
    }

    func verworfenQuellen(fachId: Int) -> Set<String> {
        synchron { Set(laden().verworfen[String(fachId)] ?? []) }
    }

    /// Termine, die noch nicht vorgeschlagen, bestätigt oder verworfen wurden.
    func ausstehende(fachId: Int, termine: [Abgabetermin]) -> [Abgabetermin] {
        synchron {
            let bestaetigt = Set(laden().bestaetigt[String(fachId)] ?? [])
            let vorgeschlagen = Set(laden().vorgeschlagen[String(fachId)] ?? [])
            let verworfen = Set(laden().verworfen[String(fachId)] ?? [])
            return termine.filter {
                !bestaetigt.contains($0.quelle)
                    && !vorgeschlagen.contains($0.quelle)
                    && !verworfen.contains($0.quelle)
            }
        }
    }

    func markiereBestaetigt(fachId: Int, quelle: String) {
        synchron {
            var inhalt = laden()
            let key = String(fachId)
            anhaengen(&inhalt.bestaetigt[key, default: []], quelle: quelle)
            if let i = inhalt.vorgeschlagen[key]?.firstIndex(of: quelle) {
                inhalt.vorgeschlagen[key]?.remove(at: i)
            }
            speichern(inhalt)
        }
    }

    /// Merkt sich, dass diese Quelle benachrichtigt wurde (nur einmal).
    func markiereVorgeschlagen(fachId: Int, quelle: String) -> Bool {
        synchron {
            var inhalt = laden()
            let key = String(fachId)
            let liste = inhalt.vorgeschlagen[key] ?? []
            guard !liste.contains(quelle) else { return false }
            anhaengen(&inhalt.vorgeschlagen[key, default: []], quelle: quelle)
            speichern(inhalt)
            return true
        }
    }

    /// "Löschen": Quelle wird verworfen und nie wieder vorgeschlagen.
    func markiereVerworfen(fachId: Int, quelle: String) {
        synchron {
            var inhalt = laden()
            let key = String(fachId)
            anhaengen(&inhalt.verworfen[key, default: []], quelle: quelle)
            if let i = inhalt.vorgeschlagen[key]?.firstIndex(of: quelle) {
                inhalt.vorgeschlagen[key]?.remove(at: i)
            }
            if let i = inhalt.bestaetigt[key]?.firstIndex(of: quelle) {
                inhalt.bestaetigt[key]?.remove(at: i)
            }
            speichern(inhalt)
        }
    }
}