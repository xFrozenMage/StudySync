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

    /// Lädt den Bestand. `nil` bedeutet: Die Datei existiert, ist aber nicht
    /// lesbar oder beschädigt. In diesem Fall darf nichts geschrieben werden –
    /// früher wurde der Lesefehler still durch einen leeren Stand ersetzt und
    /// der nächste Schreibvorgang hat damit den ganzen Datenbestand
    /// überschrieben. Fehlt die Datei ganz, ist der leere Stand korrekt.
    private func laden() -> Inhalt? {
        guard FileManager.default.fileExists(atPath: url.path) else { return Inhalt() }
        guard let data = try? Data(contentsOf: url),
              let inhalt = try? JSONDecoder().decode(Inhalt.self, from: data) else {
            return nil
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
        synchron { Set(laden()?.bestaetigt[String(fachId)] ?? []) }
    }

    func vorgeschlageneQuellen(fachId: Int) -> Set<String> {
        synchron { Set(laden()?.vorgeschlagen[String(fachId)] ?? []) }
    }

    func verworfenQuellen(fachId: Int) -> Set<String> {
        synchron { Set(laden()?.verworfen[String(fachId)] ?? []) }
    }

    /// Noch offene Termine, die nicht vorgeschlagen, bestätigt oder verworfen wurden.
    func ausstehende(fachId: Int, termine: [Abgabetermin], jetzt: Date = Date()) -> [Abgabetermin] {
        synchron {
            // Bug 103: Einmal laden und wiederverwenden – bisher wurde die
            // Marker-Datei hier dreimal gelesen und dekodiert.
            let inhalt = laden()
            let bestaetigt = Set(inhalt?.bestaetigt[String(fachId)] ?? [])
            let vorgeschlagen = Set(inhalt?.vorgeschlagen[String(fachId)] ?? [])
            let verworfen = Set(inhalt?.verworfen[String(fachId)] ?? [])
            return termine.filter {
                !$0.istAbgelaufen(am: jetzt)
                    && !bestaetigt.contains($0.quelle)
                    && !vorgeschlagen.contains($0.quelle)
                    && !verworfen.contains($0.quelle)
            }
        }
    }

    func markiereBestaetigt(fachId: Int, quelle: String) {
        synchron {
            // Kaputte Marker-Datei: nicht schreiben, sonst wird der Bestand
            // durch den leeren Stand überschrieben (Bug 102).
            guard var inhalt = laden() else { return }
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
            guard var inhalt = laden() else { return false }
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
            guard var inhalt = laden() else { return }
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
