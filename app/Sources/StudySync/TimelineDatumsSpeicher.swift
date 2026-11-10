import Foundation

/// Das erste Hinzufügen bleibt stabil, wenn ein Download die Datei ersetzt.
/// Ein gemeinsamer Projektspeicher gilt auch für bereits eingerichtete Fächer.
enum TimelineDatumsSpeicher {
    private static let lock = NSLock()

    static func zuordnen(_ dateien: [TimelineDatei], speicher: URL) -> [TimelineDatei] {
        lock.lock()
        defer { lock.unlock() }
        let bisher = (try? Data(contentsOf: speicher))
            .flatMap { try? JSONDecoder().decode([String: Date].self, from: $0) } ?? [:]
        var daten = bisher
        let ergebnis = dateien.map { datei in
            let key = datei.url.standardizedFileURL.path
            let datum = min(daten[key] ?? .distantFuture, datei.datum)
            daten[key] = datum
            return TimelineDatei(id: datei.id, name: datei.name, url: datei.url,
                                 kategorie: datei.kategorie, datum: datum, backups: datei.backups)
        }
        if daten != bisher, let inhalt = try? JSONEncoder().encode(daten) {
            try? inhalt.write(to: speicher, options: .atomic)
        }
        return ergebnis
    }
}
