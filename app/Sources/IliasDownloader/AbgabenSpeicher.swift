import Foundation

/// Persistiert pro Fach, welche Abgabetermine bestätigt (→ Erinnerungen) bzw.
/// vorgeschlagen wurden. Liegt im Projektordner (.abgaben_bestaetigt.json).
struct AbgabenSpeicher {
    let url: URL

    init(projektDir: URL) {
        url = projektDir.appendingPathComponent(".abgaben_bestaetigt.json")
    }

    private struct Inhalt: Codable {
        var bestaetigt: [String: [String]] = [:]
        var vorgeschlagen: [String: String] = [:]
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

    func istBestaetigt(fachId: Int, quelle: String) -> Bool {
        laden().bestaetigt[String(fachId)]?.contains(quelle) ?? false
    }

    func bestaetigteQuellen(fachId: Int) -> Set<String> {
        Set(laden().bestaetigt[String(fachId)] ?? [])
    }

    func markiereBestaetigt(fachId: Int, quelle: String) {
        var inhalt = laden()
        var list = inhalt.bestaetigt[String(fachId)] ?? []
        if !list.contains(quelle) { list.append(quelle) }
        inhalt.bestaetigt[String(fachId)] = list
        speichern(inhalt)
    }

    /// Fingerprint (Blatt+Datum) der aktuell unbestätigten Vorschläge.
    func vorschlagsFingerprint(fachId: Int, termine: [Abgabetermin]) -> String {
        let bestaetigt = bestaetigteQuellen(fachId: fachId)
        let offen = termine
            .filter { !bestaetigt.contains($0.quelle) }
            .map { "\($0.quelle)|\($0.datumKurz)|\($0.zeitKurz)" }
            .sorted()
            .joined(separator: ";")
        return offen
    }

    /// Nur Vorschlagen, wenn sich die offenen Termine geändert haben ("Fingerprint").
    func markiereVorgeschlagen(fachId: Int, fingerprint: String) -> Bool {
        var inhalt = laden()
        if inhalt.vorgeschlagen[String(fachId)] == fingerprint { return false }
        inhalt.vorgeschlagen[String(fachId)] = fingerprint
        speichern(inhalt)
        return true
    }
}