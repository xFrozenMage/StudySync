import Foundation
import PDFKit

/// Ein erkanntes Abgabedatum aus einem Übungsblatt.
struct Abgabetermin: Identifiable, Equatable {
    let blatt: Int?
    let woche: Int?
    let datumKomponenten: DateComponents?
    let wochentag: String?
    let quelle: String
    let rohText: String

    var id: String { quelle }

    var datum: Date? {
        guard let dc = datumKomponenten,
              dc.isValidDate(in: Calendar.autoupdatingCurrent) else { return nil }
        return Calendar.autoupdatingCurrent.date(from: dc)
    }

    var datumKurz: String {
        guard let d = datum else { return "unbekanntes Datum" }
        let f = DateFormatter()
        f.dateFormat = "dd.MM.yyyy"
        return f.string(from: d)
    }

    var zeitKurz: String {
        guard let dc = datumKomponenten, let h = dc.hour, let m = dc.minute else { return "" }
        return String(format: "%02d:%02d", h, m)
    }

    var titel: String {
        let blattText = blatt.map { "Blatt \($0)" } ?? (woche.map { "Woche \($0)" } ?? "Übung")
        let zeit = zeitKurz.isEmpty ? "" : ", \(zeitKurz) Uhr"
        return "\(blattText) · Abgabe \(datumKurz)\(zeit)"
    }

    /// Warnhinweis. Basisprüfung (Wochentag) ist pro Blatt; die Jahreszahl-Anomalie
    /// (z. B. Tippfehler „Jahr 2025" im Blatt 10) wird vom Extraktor mit Kontext über
    /// die übrigen Termine des Faches gesetzt.
    var hinweis: String? = nil
}

/// Extrahiert Abgabetermine aus den Übungs-PDFs eines Faches.
///
/// Pipeline: PDF → Volltext (PDFKit, kein OCR nötig bei Text-PDFs) → normale
/// Auswertung auf strukturiertes Format. Der Schreibfluss ist so gehalten, dass
/// später eine Modell-Stufe (z. B. Apple ExtractSchema auf macOS 26+) mit
/// derselben Ausgabe eingehängt werden könnte.
enum TerminExtraktor {
    static let wochentage = ["Montag", "Dienstag", "Mittwoch", "Donnerstag", "Freitag", "Samstag", "Sonntag"]

    static func extrahiereUebungen(in ordner: URL) -> [Abgabetermin] {
        var ergebnisse: [Abgabetermin] = []
        for url in allePdf(in: ordner) {
            let rel = url.path.replacingOccurrences(of: ordner.path + "/", with: "")
            guard istUebungsBlatt(rel) else { continue }
            guard let text = pdfText(url) else { continue }
            if var termin = parse(text, quelle: rel) {
                termin.hinweis = basisHinweis(termin)
                ergebnisse.append(termin)
            }
        }
        markiereJahresAnomalien(&ergebnisse)
        return ergebnisse
            .sorted { ($0.datum ?? .distantPast) < ($1.datum ?? .distantPast) }
    }

    /// Erkennt Übungsblätter am Dateinamen: "ueblatt01"/"uebungsblatt" (ILIAS) sowie
    /// "blatt-01"/"blatt01" (z. B. Wikisource/HTML-Seiten).
    private static func istUebungsBlatt(_ rel: String) -> Bool {
        let s = rel.lowercased()
        if s.contains("ueblatt") || s.contains("uebungsblatt") { return true }
        guard let name = s.split(separator: "/").last else { return false }
        guard let rx = try? NSRegularExpression(pattern: #"^blatt[_\-]?\d"#) else { return false }
        let nname = String(name)
        return rx.firstMatch(in: nname, range: NSRange(location: 0, length: (nname as NSString).length)) != nil
    }

    /// Pro-Blatt-Prüfung ohne Kontext: Wochentag passt zum Datum?
    private static func basisHinweis(_ t: Abgabetermin) -> String? {
        guard let d = t.datum, let wt = t.wochentag else { return nil }
        let cal = Calendar.autoupdatingCurrent
        let idx = cal.component(.weekday, from: d) - 1   // 0=Sonntag
        let tage = ["Sonntag", "Montag", "Dienstag", "Mittwoch", "Donnerstag", "Freitag", "Samstag"]
        guard idx >= 0, idx < tage.count else { return nil }
        return tage[idx] != wt
            ? "Wochentag (\(wt)) passt nicht zu \(t.datumKurz) (\(tage[idx])) – prüfen"
            : nil
    }

    /// Kontext über alle Termine des Faches: Ein Blatt, dessen Jahr von der Mehrheit
    /// abweicht (z. B. 2025 statt 2026), wird markiert.
    private static func markiereJahresAnomalien(_ termine: inout [Abgabetermin]) {
        let haeufigsteJahre = Dictionary(grouping: termine.compactMap { $0.datumKomponenten?.year }, by: { $0 })
            .map { ($0.key, $0.value.count) }
            .sorted { $0.1 > $1.1 }
        guard let modus = haeufigsteJahre.first?.0 else { return }
        for i in termine.indices {
            if let jahr = termine[i].datumKomponenten?.year, jahr != modus, termine[i].hinweis == nil {
                termine[i].hinweis = "Jahr \(jahr) fällt aus der Reihe (übrige Termine: \(modus)) – prüfen"
            }
        }
    }

    // MARK: - Textextraktion

    static func pdfText(_ url: URL) -> String? {
        guard let doc = PDFDocument(url: url), let text = doc.string, !text.isEmpty else { return nil }
        return text
    }

    private static func allePdf(in dir: URL) -> [URL] {
        let fm = FileManager.default
        guard let ents = try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil) else { return [] }
        var out: [URL] = []
        for e in ents {
            var isDir: ObjCBool = false
            fm.fileExists(atPath: e.path, isDirectory: &isDir)
            if isDir.boolValue {
                out += allePdf(in: e)
            } else if e.pathExtension.lowercased() == "pdf" {
                out.append(e)
            }
        }
        return out
    }

    // MARK: - Auswertung: Text → strukturiertes Format

    static func parse(_ text: String, quelle: String) -> Abgabetermin? {
        let norm = text
            .replacingOccurrences(of: "\u{00A0}", with: " ")
            .split(whereSeparator: \.isWhitespace)
            .joined(separator: " ")
        let blatt = blattAus(quelle: quelle)
        let woche = wocheAus(quelle: quelle)

        // Primär: "Abgabetermin: Freitag, 01.05.2026, bis 14:00 Uhr"
        for pattern in muster {
            if let dc = auswerten(pattern: pattern, text: norm) {
                return Abgabetermin(
                    blatt: blatt,
                    woche: woche,
                    datumKomponenten: dc,
                    wochentag: wochentag(pattern: pattern, text: norm),
                    quelle: quelle,
                    rohText: String(norm.prefix(220))
                )
            }
        }

        // Ein weiteres verbreitetes Format: "Abgabe bis Dienstag, den 16. Juni 2026 um 12:00 Uhr"
        // (deutsche Monatsnamen; die Jahreszahl kann fehlen, z. B. Wikisource-Vorlesungsseiten).
        if let termin = parseMonatsname(norm, quelle: quelle, blatt: blatt, woche: woche) {
            return termin
        }

        // Fallback: Datum in der Nähe von "Abgabe"
        guard let abgabeRange = norm.range(of: "abgabetermin", options: .caseInsensitive),
              let datum = naechstesDatum(in: norm, nahe: abgabeRange) else { return nil }
        return Abgabetermin(
            blatt: blatt,
            woche: woche,
            datumKomponenten: datum,
            wochentag: nil,
            quelle: quelle,
            rohText: String(norm.prefix(220))
        )
    }

    /// "Abgabe bis <Wochentag>, den <Tag>. <Monatsname> [<Jahr>] um <HH>:<MM> Uhr"
    private static let monatsnamen: [String: Int] = [
        "januar": 1, "februar": 2, "maerz": 3, "märz": 3, "marz": 3,
        "april": 4, "mai": 5, "juni": 6, "juli": 7, "august": 8,
        "september": 9, "oktober": 10, "november": 11, "dezember": 12,
    ]

    private static func parseMonatsname(_ norm: String, quelle: String, blatt: Int?, woche: Int?) -> Abgabetermin? {
        guard let rx = try? NSRegularExpression(
            pattern: #"Abgabe\s+bis\s+(Montag|Dienstag|Mittwoch|Donnerstag|Freitag|Samstag|Sonntag),\s*den\s+(\d{1,2})\.\s+([A-Za-zÄäÖöÜüß]+)(?:\s+(\d{4}))?\s+um\s+(\d{1,2}):(\d{2})\s*Uhr"#,
            options: [.caseInsensitive]
        ) else { return nil }
        let ns = norm as NSString
        guard let m = rx.firstMatch(in: norm, range: NSRange(location: 0, length: ns.length)) else { return nil }
        let wochentag = ns.substring(with: m.range(at: 1))
        guard let tag = Int(ns.substring(with: m.range(at: 2))) else { return nil }
        let monatText = ns.substring(with: m.range(at: 3))
            .lowercased()
            .folding(options: [.diacriticInsensitive], locale: Locale(identifier: "de_DE"))
        guard let monat = monatsnamen[monatText] else { return nil }
        let hatJahr = m.range(at: 4).location != NSNotFound
        let jahr = hatJahr
            ? (Int(ns.substring(with: m.range(at: 4))) ?? 0)
            : Calendar.current.component(.year, from: Date())

        var dc = DateComponents()
        dc.calendar = Calendar.autoupdatingCurrent
        dc.day = tag
        dc.month = monat
        dc.year = jahr
        dc.hour = Int(ns.substring(with: m.range(at: 5))) ?? 0
        dc.minute = Int(ns.substring(with: m.range(at: 6))) ?? 0
        guard dc.isValidDate else { return nil }
        return Abgabetermin(
            blatt: blatt,
            woche: woche,
            datumKomponenten: dc,
            wochentag: wochentag,
            quelle: quelle,
            rohText: String(norm.prefix(220))
        )
    }

    /// Reihenfolge: volle Form (Wochentag + Datum + Zeit) zuerst, dann Datum+Zeit, dann nur Datum.
    private static let muster: [NSRegularExpression] = {
        let rau = [
            #"Abgabetermin:\s*(Montag|Dienstag|Mittwoch|Donnerstag|Freitag|Samstag|Sonntag),\s*(\d{1,2})\.(\d{1,2})\.(\d{4}),?\s*bis(?:\s*um)?\s*(\d{1,2}):(\d{2})\s*Uhr"#,
            #"Abgabetermin:\s*(Montag|Dienstag|Mittwoch|Donnerstag|Freitag|Samstag|Sonntag),\s*(\d{1,2})\.(\d{1,2})\.(\d{4})"#,
            #"Abgabetermin:\s*(\d{1,2})\.(\d{1,2})\.(\d{4}),?\s*bis(?:\s*um)?\s*(\d{1,2}):(\d{2})\s*Uhr"#,
            #"Abgabetermin:\s*(\d{1,2})\.(\d{1,2})\.(\d{4})"#,
        ]
        return rau.compactMap { try? NSRegularExpression(pattern: $0, options: [.caseInsensitive]) }
    }()

    private static func erstesMatch(pattern: NSRegularExpression, text: String) -> NSTextCheckingResult? {
        let ns = text as NSString
        return pattern.firstMatch(in: text, range: NSRange(location: 0, length: ns.length))
    }

    private static func auswerten(pattern: NSRegularExpression, text: String) -> DateComponents? {
        let ns = text as NSString
        guard let m = erstesMatch(pattern: pattern, text: text) else { return nil }
        func int(_ g: Int) -> Int? {
            let r = m.range(at: g)
            guard r.location != NSNotFound else { return nil }
            return Int(ns.substring(with: r))
        }
        // Capture-Gruppe 1 ist der Wochentag, wenn sie auf einen Wochentagsnamen passt.
        let ersterGruppeninhalt = ns.substring(with: m.range(at: 1))
        let hatWochentag = wochentage.contains(ersterGruppeninhalt)

        var tag = 0, monat = 0, jahr = 0, stunde = 0, minute = 0
        var hatZeit = false

        func setzeDatumUndZeit(tagG: Int, monatG: Int, jahrG: Int, stundeG: Int, minuteG: Int) {
            tag = int(tagG) ?? 0; monat = int(monatG) ?? 0; jahr = int(jahrG) ?? 0
            stunde = int(stundeG) ?? 0; minute = int(minuteG) ?? 0
            hatZeit = true
        }
        func setzeDatum(tagG: Int, monatG: Int, jahrG: Int) {
            tag = int(tagG) ?? 0; monat = int(monatG) ?? 0; jahr = int(jahrG) ?? 0
        }

        switch (hatWochentag, pattern.numberOfCaptureGroups) {
        case (true, 6): setzeDatumUndZeit(tagG: 2, monatG: 3, jahrG: 4, stundeG: 5, minuteG: 6)
        case (true, 3): setzeDatum(tagG: 2, monatG: 3, jahrG: 4)
        case (false, 5): setzeDatumUndZeit(tagG: 1, monatG: 2, jahrG: 3, stundeG: 4, minuteG: 5)
        default: setzeDatum(tagG: 1, monatG: 2, jahrG: 3)
        }

        var dc = DateComponents()
        dc.calendar = Calendar.autoupdatingCurrent
        dc.day = tag; dc.month = monat; dc.year = jahr
        if hatZeit { dc.hour = stunde; dc.minute = minute } else { dc.hour = 0; dc.minute = 0 }
        return dc.isValidDate ? dc : nil
    }

    private static func wochentag(pattern: NSRegularExpression, text: String) -> String? {
        let ns = text as NSString
        guard let m = erstesMatch(pattern: pattern, text: text) else { return nil }
        let wert = ns.substring(with: m.range(at: 1))
        return wochentage.contains(wert) ? wert : nil
    }

    private static func naechstesDatum(in text: String, nahe range: Range<String.Index>) -> DateComponents? {
        let re = #"(\d{1,2})\.(\d{1,2})\.(\d{4})"#
        guard let rx = try? NSRegularExpression(pattern: re) else { return nil }
        let ns = text as NSString
        let zielOffset = range.lowerBound.utf16Offset(in: text)
        var best: (Int, DateComponents)?
        rx.enumerateMatches(in: text, range: NSRange(location: 0, length: ns.length)) { m, _, _ in
            guard let m else { return }
            guard let tag = Int(ns.substring(with: m.range(at: 1))),
                  let monat = Int(ns.substring(with: m.range(at: 2))),
                  let jahr = Int(ns.substring(with: m.range(at: 3))) else { return }
            var dc = DateComponents()
            dc.calendar = Calendar.autoupdatingCurrent
            dc.day = tag; dc.month = monat; dc.year = jahr; dc.hour = 0; dc.minute = 0
            guard dc.isValidDate else { return }
            let abstand = abs(m.range(at: 0).location - zielOffset)
            if best == nil || abstand < best!.0 { best = (abstand, dc) }
        }
        return best?.1
    }

    private static func blattAus(quelle: String) -> Int? {
        if let m = eineFee(#"ueblatt(?:0)?(\d{1,2})"#, in: quelle) {
            return Int(m)
        }
        return nil
    }

    private static func wocheAus(quelle: String) -> Int? {
        if let m = eineFee(#"Woche\s*(\d{1,2})"#, in: quelle) {
            return Int(m)
        }
        return nil
    }

    /// Ein einzelner Treffer aus einem Regex (ohne Fehlgeschrei).
    private static func eineFee(_ pattern: String, in s: String) -> String? {
        guard let rx = try? NSRegularExpression(pattern: pattern) else { return nil }
        let ns = s as NSString
        guard let m = rx.firstMatch(in: s, range: NSRange(location: 0, length: ns.length)) else { return nil }
        return ns.substring(with: m.range(at: 1))
    }
}