import Foundation
import PDFKit

struct SuchTreffer: Identifiable {
    let pfad: URL
    let dateiname: String
    let imTitelGefunden: Bool
    let kontext: String?
    var id: String { pfad.path }
}

/// Durchsucht den Download-Ordner eines Faches nach Begriffen – im Dateinamen
/// und im PDF-Volltext (PDFKit, komplett offline).
///
/// Bewusst eine einzige Instanz mit einem Cache über alle Suchen hinweg
/// (`geteilt`). Als `struct` mit Instanz-Cache wäre jeder Aufruf
/// `SuchService().begriffeSuche(...)` eine frische, leere Zwischenablage –
/// bei jedem Tastendruck würde derselbe PDF-Volltext noch einmal aus der
/// Datei extrahiert, obwohl er vor einer Sekunde schon da war.
struct SuchService {
    /// Ein Cache für alle Suchen; `NSCache` ist thread-safest.
    private static let cache: NSCache<NSString, NSString> = {
        let c = NSCache<NSString, NSString>()
        c.countLimit = 200
        // Bug 116: Allein die Anzahl begrenzt den Speicher nicht – 200 große
        // Volltexte wären leicht ein halber Gigabyte. Kosten = Textlänge,
        // Obergrenze 50 MB.
        c.totalCostLimit = 50 * 1024 * 1024
        return c
    }()

    /// Die eine Instanz, die alle Aufrufe benutzen.
    static let geteilt = SuchService()
    static let trefferLimit = 200

    func begriffeSuche(in ordner: URL, begriff: String) -> [SuchTreffer] {
        let woerter: [String] = begriff
            .split(whereSeparator: \.isWhitespace)
            .map { String($0).lowercased() }
            .filter { !$0.isEmpty }
        guard !woerter.isEmpty, istVerzeichnis(ordner) else { return [] }
        let fm = FileManager.default
        guard let enumerator = fm.enumerator(
            at: ordner,
            includingPropertiesForKeys: [.isRegularFileKey],
            options: [.skipsHiddenFiles]
        ) else { return [] }

        var treffer: [SuchTreffer] = []
        for case let url as URL in enumerator {
            if Task.isCancelled { return [] }
            if url.pathExtension.lowercased() == "part" || url.lastPathComponent == ".DS_Store" {
                continue
            }
            var isDir: ObjCBool = false
            guard fm.fileExists(atPath: url.path, isDirectory: &isDir), !isDir.boolValue else { continue }

            let name = url.lastPathComponent
            let nameKey = name.lowercased()
            let fehlendeWoerter = woerter.filter { !nameKey.contains($0) }
            let alleImTitel = fehlendeWoerter.isEmpty

            var kontext: String?
            if !alleImTitel && url.pathExtension.lowercased() == "pdf",
               let text = pdfText(url) {
                kontext = trefferKontext(woerter: fehlendeWoerter, in: text)
            }

            if alleImTitel || kontext != nil {
                treffer.append(SuchTreffer(
                    pfad: url,
                    dateiname: name,
                    imTitelGefunden: alleImTitel,
                    kontext: kontext
                ))
                if treffer.count > Self.trefferLimit { break }
            }
        }
        return treffer
    }

    func pdfText(_ url: URL) -> String? {
        // ZUERST nachschlagen, DANACH parsen. Umgekehrt – wie bisher – kostet
        // jeder Tastendruck die Extraktion des kompletten PDF-Textes, und der
        // Cache greift erst, wenn die Arbeit längst erledigt ist.
        let schlüssel = cacheSchluessel(url)
        if let kandidat = Self.cache.object(forKey: schlüssel) {
            return kandidat as String
        }
        guard let doc = PDFDocument(url: url) else { return nil }
        var seiten: [String] = []
        for index in 0..<doc.pageCount {
            if Task.isCancelled { return nil }
            if let text = doc.page(at: index)?.string { seiten.append(text) }
        }
        let text = seiten.joined(separator: "\n")
        guard !text.isEmpty else { return nil }
        // Kosten = byteweise Textlänge, damit totalCostLimit greift (Bug 116).
        Self.cache.setObject(NSString(string: text), forKey: schlüssel,
                             cost: text.utf8.count)
        return text
    }

    /// Cache-Schlüssel aus Pfad UND Änderungszeit.
    ///
    /// Nur der Pfad hieße: Wird ein Blatt vom Dozenten ersetzt, zeigt die
    /// Suche weiter den alten Volltext an, bis die App neu startet. Die
    /// Änderungszeit gehört deshalb mit in den Schlüssel – dann fällt der
    /// Eintrag genau dann aus, wenn die Datei wirklich anders geworden ist.
    private func cacheSchluessel(_ url: URL) -> NSString {
        let attribute = try? FileManager.default.attributesOfItem(atPath: url.path)
        let geaendert = (attribute?[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0
        let erstellt = (attribute?[.creationDate] as? Date)?.timeIntervalSince1970 ?? 0
        let inode = (attribute?[.systemFileNumber] as? NSNumber)?.uint64Value ?? 0
        return NSString(string: "\(url.path)#\(geaendert)#\(erstellt)#\(inode)")
    }

    private func trefferKontext(woerter: [String], in text: String) -> String? {
        // Range direkt auf dem Originaltext (case-insensitiv) ermitteln: Die Indizes
        // von text.lowercased() sind nach einer Fall-Umwandlung nicht immer auf text
        // anwendbar (z. B. "ß" → "ss"), das würde zum Crash führen.
        // Alle Suchbegriffe müssen vorkommen (AND), wie auch bei der Titelsuche –
        // nur "2026" in einem Treffer reicht sonst für "Klausur 2026".
        guard woerter.allSatisfy({ text.range(of: $0, options: .caseInsensitive) != nil }) else { return nil }

        // Jedes Wort bekommt ein Kontext-Fenster von ±40 Zeichen um sein erstes
        // Vorkommen. Überlappende Fenster werden verschmolzen, so dass das Snippet
        // auch erklärt, WARUM das Dokument gematcht wurde: stehen alle Begriffe an
        // einer Stelle, gibt es ein gemeinsames Snippet; liegen sie weit auseinander
        // (z. B. "Klausur" auf Seite 1, "2026" auf Seite 10), werden die Fenster
        // mit " … " verkettet statt nur das erste Wort anzuzeigen.
        let rahmen = 40
        let fenster: [(start: String.Index, ende: String.Index)] = woerter
            .compactMap { text.range(of: $0, options: .caseInsensitive) }
            .map { r in (
                text.index(r.lowerBound, offsetBy: -rahmen, limitedBy: text.startIndex) ?? text.startIndex,
                text.index(r.upperBound, offsetBy: rahmen, limitedBy: text.endIndex) ?? text.endIndex
            ) }
            .sorted { $0.start < $1.start }

        var verschmolzen: [(start: String.Index, ende: String.Index)] = []
        for f in fenster {
            if let letztes = verschmolzen.last, f.start < letztes.ende {
                verschmolzen[verschmolzen.count - 1].ende = max(letztes.ende, f.ende)
            } else {
                verschmolzen.append(f)
            }
        }

        let snippet = verschmolzen
            .map {
                String(text[$0.start..<$0.ende])
                    .replacingOccurrences(of: "\n", with: " ")
                    .trimmingCharacters(in: .whitespacesAndNewlines)
            }
            .joined(separator: " … ")
        return String(snippet.prefix(400))
    }

    private func istVerzeichnis(_ url: URL) -> Bool {
        var isDir: ObjCBool = false
        return FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir) && isDir.boolValue
    }
}