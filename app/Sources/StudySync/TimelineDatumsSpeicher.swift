import Foundation

/// Das erste Hinzufügen bleibt stabil, wenn ein Download die Datei ersetzt.
/// Ein gemeinsamer Projektspeicher gilt auch für bereits eingerichtete Fächer.
enum TimelineDatumsSpeicher {
    private static let lock = NSLock()

    static func entferne(ordner: URL, speicher: URL) {
        lock.lock()
        defer { lock.unlock() }
        let prefix = ordner.standardizedFileURL.path + "/"
        guard let lesen = try? Data(contentsOf: speicher),
              let bisher = try? JSONDecoder().decode([String: Date].self, from: lesen) else { return }
        let daten = bisher.filter { !$0.key.hasPrefix(prefix) }
        if daten != bisher, let inhalt = try? JSONEncoder().encode(daten) {
            try? inhalt.write(to: speicher, options: .atomic)
        }
    }

    static func zuordnen(_ dateien: [TimelineDatei], speicher: URL, ordner: URL? = nil) -> [TimelineDatei] {
        lock.lock()
        defer { lock.unlock() }
        let bisher = (try? Data(contentsOf: speicher))
            .flatMap { try? JSONDecoder().decode([String: Date].self, from: $0) } ?? [:]
        var daten = bisher
        if let ordner, (try? FileManager.default.contentsOfDirectory(atPath: ordner.path)) != nil {
            let prefix = ordner.standardizedFileURL.path + "/"
            daten = daten.filter { pfad, _ in
                !pfad.hasPrefix(prefix) || FileManager.default.fileExists(atPath: pfad)
            }
        }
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
