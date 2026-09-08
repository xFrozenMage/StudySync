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
struct SuchService {
    private let cache = NSCache<NSString, NSString>()

    init() {
        cache.countLimit = 200
    }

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
            if url.pathExtension.lowercased() == "part" || url.lastPathComponent == ".DS_Store" {
                continue
            }
            var isDir: ObjCBool = false
            guard fm.fileExists(atPath: url.path, isDirectory: &isDir), !isDir.boolValue else { continue }

            let name = url.lastPathComponent
            let nameKey = name.lowercased()
            let alleImTitel = woerter.allSatisfy { nameKey.contains($0) }

            var kontext: String?
            if !alleImTitel && url.pathExtension.lowercased() == "pdf",
               let text = pdfText(url) {
                kontext = trefferKontext(woerter: woerter, in: text)
            }

            if alleImTitel || kontext != nil {
                treffer.append(SuchTreffer(
                    pfad: url,
                    dateiname: name,
                    imTitelGefunden: alleImTitel,
                    kontext: kontext
                ))
                if treffer.count >= 200 { break }
            }
        }
        return treffer
    }

    private func pdfText(_ url: URL) -> String? {
        guard let doc = PDFDocument(url: url), let text = doc.string, !text.isEmpty else { return nil }
        let key = NSString(string: url.path)
        if let kandidat = cache.object(forKey: key) {
            return kandidat as String
        }
        cache.setObject(NSString(string: text), forKey: key)
        return text
    }

    private func trefferKontext(woerter: [String], in text: String) -> String? {
        // Range direkt auf dem Originaltext (case-insensitiv) ermitteln: Die Indizes
        // von text.lowercased() sind nach einer Fall-Umwandlung nicht immer auf text
        // anwendbar (z. B. "ß" → "ss"), das würde zum Crash führen.
        // Alle Suchbegriffe müssen vorkommen (AND), wie auch bei der Titelsuche –
        // nur "2026" in einem Treffer reicht sonst für "Klausur 2026".
        guard woerter.allSatisfy({ text.range(of: $0, options: .caseInsensitive) != nil }),
              let word = woerter.first,
              let r = text.range(of: word, options: .caseInsensitive) else { return nil }
        let from = text.index(r.lowerBound, offsetBy: -40, limitedBy: text.startIndex) ?? text.startIndex
        let to = text.index(r.upperBound, offsetBy: 40, limitedBy: text.endIndex) ?? text.endIndex
        return String(text[from..<to])
            .replacingOccurrences(of: "\n", with: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func istVerzeichnis(_ url: URL) -> Bool {
        var isDir: ObjCBool = false
        return FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir) && isDir.boolValue
    }
}