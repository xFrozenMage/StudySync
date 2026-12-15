import Combine
import Foundation

/// Ergebnis eines einzelnen Einlagerns.
enum DropErgebnis: Equatable {
    case ok
    case umbenannt
    case duplikat
    case amZiel
    case fehler

    var text: String {
        switch self {
        case .ok: return "Verschoben"
        case .umbenannt: return "Neu benannt kopiert"
        case .amZiel: return "Bereits am Ziel"
        case .duplikat: return "Bereits vorhanden – Duplikat aufgeräumt"
        case .fehler: return "Verschieben fehlgeschlagen"
        }
    }
}

/// Python-Vorschlag (Dry-Run-JSON) für eine abgelegte Datei.
struct DropVorschlag: Equatable, Identifiable {
    let kategorie: String       // "folie" | "uebung" | "sonstiges" | "eigen"
    let woche: Int?
    let zielPfad: String
    let dateiName: String

    var id: String { zielPfad }

    /// Die drei festen Kategorien in der Reihenfolge der Dateien-Ansicht.
    static let standardKategorien = ["folie", "uebung", "sonstiges"]

    /// Eigenes Ziel (vom Nutzer benannter Ordner) – sonst `nil`.
    var eigenerOrdner: String? {
        guard kategorie == "eigen" else { return nil }
        return URL(fileURLWithPath: zielPfad).deletingLastPathComponent().lastPathComponent
    }

    /// Kurzform für die Bestätigung, z. B. „Übungen · Woche 3“.
    var hinweis: String {
        if let eigenerOrdner { return "In \(eigenerOrdner)" }
        if kategorie == "uebung" {
            return "Übungen" + (woche.map { " · Woche \($0)" } ?? "")
        }
        return Self.kategoriesText(kategorie)
    }

    /// Wahlmöglichkeiten der Bestätigung. Bei einem eigenen Ordner steht dieser
    /// oben, darunter die drei Standardziele; sonst sind es genau die drei
    /// Kategorien, wobei der Vorschlag markiert ist.
    var wahlOptionen: [DropWahl] {
        if let eigenerOrdner {
            return [DropWahl(kategorie: "eigen", titel: "In \(eigenerOrdner)", istVorschlag: true)]
                + Self.standardKategorien.map {
                    DropWahl(kategorie: $0, titel: Self.kategoriesText($0), istVorschlag: false)
                }
        }
        return Self.standardKategorien.map {
            DropWahl(kategorie: $0, titel: Self.kategoriesText($0), istVorschlag: $0 == kategorie)
        }
    }

    static func kategoriesText(_ kategorie: String) -> String {
        switch kategorie {
        case "folie": return "Folien"
        case "uebung": return "Übungen"
        default: return "Sonstiges"
        }
    }
}

/// Eine anklickbare Zielkategorie in der Bestätigung.
struct DropWahl: Equatable {
    let kategorie: String
    let titel: String
    let istVorschlag: Bool
}

// MARK: - Zustandsmaschine

@MainActor
final class DropFlowModel: ObservableObject {
    enum DropZustand {
        /// Nichts zu tun – das Plugin zeigt seine normale Dateiliste.
        case inaktiv
        /// Datei liegt bereit, es fehlt das Fach.
        case auswahlFach
        case analysiere(URL)
        case bestaetigen(DropVorschlag, URL, fach: Fach)
        case ausfuehren(kategorie: String, url: URL, fach: Fach)
        case erledigt(kategorie: String, url: URL, fach: Fach, ergebnis: DropErgebnis)
        case fehler(String)
    }

    @Published var zustand: DropZustand = .inaktiv
    /// Datei aus dem Drop, solange das Fach gewählt wird.
    @Published private(set) var wartendeDatei: URL?

    /// Wird nach einem erfolgreichen Verschieben aufgerufen. Die Dateien-Ansicht
    /// springt damit auf das Fach und liest den Ordner neu ein, sodass die
    /// abgelegte Datei sofort an ihrem Platz erscheint.
    var beiErfolg: ((Fach, String) -> Void)?

    let engine: EngineClient

    private var ausfuehrungTask: Task<Void, Never>?

    init(engine: EngineClient) {
        self.engine = engine
    }

    var zeigtFlow: Bool {
        if case .inaktiv = zustand { return false }
        return true
    }

    // MARK: Einstieg

    /// Eine gezogene Datei annehmen und nach dem Fach fragen.
    func starteMitDatei(_ url: URL) {
        guard pruefeDatei(url) else { return }
        ausfuehrungTask?.cancel()
        wartendeDatei = url
        zustand = .auswahlFach
    }

    /// Datei direkt auf eine Fachzeile gezogen: das Fach ist damit gewählt,
    /// die Kategorie fragt der nächste Schritt trotzdem ab.
    func starte(fach: Fach, datei url: URL) {
        guard pruefeDatei(url) else { return }
        ausfuehrungTask?.cancel()
        wartendeDatei = url
        fachGewaehlt(fach, url: url)
    }

    func waehleFach(_ fach: Fach) {
        guard let url = wartendeDatei else { return }
        fachGewaehlt(fach, url: url)
    }

    /// Meldung von außen, etwa bei mehreren Dateien in einem Drop.
    func melde(_ text: String) {
        ausfuehrungTask?.cancel()
        wartendeDatei = nil
        zustand = .fehler(text)
    }

    /// Bricht den Vorgang ab und blendet die Karte aus. Ein bereits laufender
    /// Engine-Aufruf läuft im Hintergrund zu Ende; seine Meldung wird ignoriert.
    func abbrechen() {
        ausfuehrungTask?.cancel()
        ausfuehrungTask = nil
        wartendeDatei = nil
        zustand = .inaktiv
    }

    func reset() {
        abbrechen()
    }

    // MARK: Fach -> Vorschlag

    private func fachGewaehlt(_ fach: Fach, url: URL) {
        ausfuehrungTask?.cancel()
        zustand = .analysiere(url)
        ausfuehrungTask = Task { [weak self] in
            await self?.analysiere(url: url, fach: fach)
        }
    }

    private func analysiere(url: URL, fach: Fach) async {
        var ausgabe = ""
        do {
            try await engine.runAsync(
                ["sortieren", "--datei", url.path, "--fach-id", "\(fach.id)", "--dry-run"]
            ) { zeile in
                ausgabe += zeile + "\n"
            }
        } catch {
            guard !Task.isCancelled else { return }
            zustand = .fehler(error.localizedDescription)
            return
        }
        guard !Task.isCancelled else { return }
        guard let json = Self.ersteJsonZeile(ausgabe),
              let data = json.data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            zustand = .fehler("Keine Antwort von run.py erhalten:\n" + ausgabe)
            return
        }
        let vorschlag = DropVorschlag(
            kategorie: obj["kategorie"] as? String ?? "sonstiges",
            woche: (obj["woche"] as? NSNumber)?.intValue,
            zielPfad: obj["pfad"] as? String ?? "",
            dateiName: obj["datei"] as? String ?? url.lastPathComponent
        )
        zustand = .bestaetigen(vorschlag, url, fach: fach)
    }

    // MARK: Vorschlag -> ausführen

    func waehleZiel(_ kategorie: String, url: URL, fach: Fach) {
        ausfuehrungTask?.cancel()
        zustand = .ausfuehren(kategorie: kategorie, url: url, fach: fach)
        // „eigen“ ist kein gültiges --ziel: Dort bleibt der vom Trockenlauf
        // ermittelte Ordner stehen, sonst würde argparse den Aufruf ablehnen.
        let ziel = kategorie == "eigen" ? nil : kategorie
        ausfuehrungTask = Task { [weak self] in
            guard let self else { return }
            let ergebnis = await self.fuehreAus(ziel: ziel, url: url, fach: fach)
            guard !Task.isCancelled else { return }
            self.zustand = .erledigt(kategorie: kategorie, url: url, fach: fach, ergebnis: ergebnis)
            if ergebnis != .fehler {
                self.beiErfolg?(fach, kategorie)
            }
            try? await Task.sleep(nanoseconds: 1_800_000_000)
            guard !Task.isCancelled else { return }
            self.abbrechen()
        }
    }

    private func fuehreAus(ziel: String?, url: URL, fach: Fach) async -> DropErgebnis {
        var ausgabe = ""
        do {
            try await engine.runAsync(
                ["sortieren", "--datei", url.path, "--fach-id", "\(fach.id)"]
                    + (ziel.map { ["--ziel", $0] } ?? [])
            ) { zeile in
                ausgabe += zeile + "\n"
            }
        } catch {
            return .fehler
        }
        for zeile in ausgabe.components(separatedBy: "\n") where zeile.hasPrefix("ERGEBNIS=") {
            switch zeile.dropFirst("ERGEBNIS=".count) {
            case "ok": return .ok
            case "umbenannt": return .umbenannt
            case "am-ziel": return .amZiel
            case "duplikat": return .duplikat
            default: return .fehler
            }
        }
        return .fehler
    }

    // MARK: Prüfungen

    /// Nur einzelne Dateien lassen sich einsortieren. Ordner und fehlende
    /// Pfade bekommen eine Meldung, bevor der halbe Dialog aufgeht.
    private func pruefeDatei(_ url: URL) -> Bool {
        guard url.isFileURL else {
            melde("Nur Dateien aus dem Finder lassen sich einsortieren.")
            return false
        }
        var istOrdner: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &istOrdner),
              !istOrdner.boolValue else {
            melde("Ordner lassen sich nicht einsortieren – ziehe eine einzelne Datei.")
            return false
        }
        return true
    }

    private static func ersteJsonZeile(_ text: String) -> String? {
        for zeile in text.components(separatedBy: "\n") {
            let t = zeile.trimmingCharacters(in: .whitespaces)
            if t.hasPrefix("{") { return t }
        }
        return nil
    }
}
