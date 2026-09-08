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

    /// Vollständige Extraktion inkl. On-Device-KI als Fallback. Die Regex-Stufe
    /// läuft zuerst (schnell, deterministisch); nur bei Nicht-Treffern wird die
    /// lokale Apple-Intelligence-Stufe (FoundationModels) befragt.
    static func extrahiereUebungen(in ordner: URL) async -> [Abgabetermin] {
        var ergebnisse: [Abgabetermin] = []

        // Pro Blatt: Regex zuerst, ggfs. parallel fürs Blatt gesammelt
        var offeneBlätter: [(url: URL, rel: String)] = []
        for url in allePdf(in: ordner) {
            let rel = url.path.replacingOccurrences(of: ordner.path + "/", with: "")
            guard istUebungsBlatt(rel) else { continue }
            guard let text = pdfText(url) else { continue }
            if var termin = parse(text, quelle: rel) {
                termin.hinweis = basisHinweis(termin)
                ergebnisse.append(termin)
            } else {
                offeneBlätter.append((url, rel))
            }
        }

        // KI-Fallback nur für die Blätter, die die Regex nicht auflösen konnte.
        // Modell-Laden kostet Zeit → nur dann überhaupt laden.
        if !offeneBlätter.isEmpty, #available(macOS 26.0, *) {
            for fall in offeneBlätter {
                guard let text = pdfText(fall.url) else { continue }
                if var termin = await kiTermin(text: text, quelle: fall.rel) {
                    termin.hinweis = basisHinweis(termin)
                    ergebnisse.append(termin)
                    Benachrichtigung.logg("KI extrahierte Termin für \(fall.rel): \(termin.titel)")
                }
            }
        }

        markiereJahresAnomalien(&ergebnisse)
        return ergebnisse
            .sorted { ($0.datum ?? .distantPast) < ($1.datum ?? .distantPast) }
    }

    /// Wandle ein KI-Rohergebnis in `Abgabetermin` um (gleiche Ausgabe wie Regex).
    @available(macOS 26.0, *)
    private static func kiTermin(text: String, quelle: String) async -> Abgabetermin? {
        #if canImport(FoundationModels)
        guard let roh = await KiTerminExtraktor.extrahiere(text: text) else { return nil }
        return Abgabetermin(
            blatt: blattAus(quelle: quelle),
            woche: wocheAus(quelle: quelle),
            datumKomponenten: roh.datumKomponenten,
            wochentag: roh.wochentag,
            quelle: quelle,
            rohText: String(String(text.prefix(220)))
        )
        #else
        return nil
        #endif
    }

    /// Erkennt Übungsblätter am Dateinamen. Akzeptiert dieselben Begriffe, die
    /// auch classify.py in den Übungsordner sortiert: "ueblatt"/"uebungsblatt"
    /// (ILIAS), "blatt-01"/"blatt01" sowie "uebung"/"übung"/"aufgabe"/"exercise"
    /// (ggf. mit Nummer, z. B. uebung_01.pdf, exercise01.pdf). Umlaute werden
    /// vorher auf die ae/ue/oe-Form normalisiert, damit "Übungsblatt 3" passt.
    private static func istUebungsBlatt(_ rel: String) -> Bool {
        var s = rel.lowercased()
        s = s
            .replacingOccurrences(of: "ä", with: "ae")
            .replacingOccurrences(of: "ö", with: "oe")
            .replacingOccurrences(of: "ü", with: "ue")
            .replacingOccurrences(of: "ß", with: "ss")
        if s.contains("ueblatt") || s.contains("uebungsblatt") { return true }
        guard let name = s.split(separator: "/").last else { return false }
        guard let rx = try? NSRegularExpression(
            pattern: #"^(blatt|ueblatt|uebungsblatt|uebung|aufgabe|exercise)[ _\-]?\d"#
        ) else { return false }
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
        let sollTag = tage[idx]
        let weichtAb = sollTag.caseInsensitiveCompare(wt) != .orderedSame
        return weichtAb
            ? "Wochentag (\(wt)) passt nicht zu \(t.datumKurz) (\(sollTag)) – prüfen"
            : nil
    }

    /// Kontext über alle Termine des Faches: Ein Blatt, dessen Jahr von der Mehrheit
    /// abweicht (z. B. 2025 statt 2026), wird markiert. Ausnahme: die Jahrgrenze im
    /// Wintersemester ist normal (Termin im Vorjahr Okt–Dez bzw. im Folgejahr Jan–März),
    /// solche Blätter sind KEINE Anomalie.
    private static func markiereJahresAnomalien(_ termine: inout [Abgabetermin]) {
        let haeufigsteJahre = Dictionary(grouping: termine.compactMap { $0.datumKomponenten?.year }, by: { $0 })
            .map { ($0.key, $0.value.count) }
            .sorted { $0.1 > $1.1 }
        guard let modus = haeufigsteJahre.first?.0 else { return }
        for i in termine.indices {
            guard let komp = termine[i].datumKomponenten, let jahr = komp.year,
                  jahr != modus, termine[i].hinweis == nil else { continue }
            let differenz = abs(jahr - modus)
            // Wintersemestergrenze: ein Jahr Abstand ist nur normal, wenn der
            // Monat zur Jahresgrenze passt (Vorjahr Okt–Dez, Folgejahr Jan–März).
            let monat = komp.month ?? 0
            let plausibleJahrgrenze = differenz == 1 && (
                (jahr < modus && monat >= 10) || (jahr > modus && monat <= 3)
            )
            if !plausibleJahrgrenze {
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

    /// True, wenn der Text einem Wochentag entspricht (Groß-/Kleinschreibung egal).
    private static func istWochentag(_ s: String) -> Bool {
        wochentage.contains { $0.caseInsensitiveCompare(s) == .orderedSame }
    }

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

        // Technische Informatik: Termin steht am BLAtt-Ende als "Abgabe: 05. Juni 2026, 1600"
        // (Uhrzeit als 4-stellige Zahl ohne Doppelpunkt).
        if let termin = parseAbgabeKolonne(norm, quelle: quelle, blatt: blatt, woche: woche) {
            return termin
        }

        // Relative Angaben wie "Abgabe: Nächsten Freitag, 1600" oder "Abgabe: Freitag, 1600":
        // deterministisch aus dem Erscheinungsdatum im Blattkopf auflösen.
        if let termin = parseRelativerTermin(norm, quelle: quelle, blatt: blatt, woche: woche) {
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

    /// "Abgabe bis <Wochentag>, [den] <Tag>. <Monatsname> [<Jahr>] um <HH>:<MM> Uhr"
    /// (Der "den" ist optional: "Abgabe bis Freitag, 15. Mai 2026 um 12:00 Uhr".)
    private static let monatsnamen: [String: Int] = [
        "januar": 1, "februar": 2, "maerz": 3, "märz": 3, "marz": 3,
        "april": 4, "mai": 5, "juni": 6, "juli": 7, "august": 8,
        "september": 9, "oktober": 10, "november": 11, "dezember": 12,
    ]

    private static func parseMonatsname(_ norm: String, quelle: String, blatt: Int?, woche: Int?) -> Abgabetermin? {
        guard let rx = try? NSRegularExpression(
            pattern: #"Abgabe\s+bis\s+(Montag|Dienstag|Mittwoch|Donnerstag|Freitag|Samstag|Sonntag),\s*(?:den\s+)?(\d{1,2})\.\s+([A-Za-zÄäÖöÜüß]+)(?:\s+(\d{4}))?\s+um\s+(\d{1,2}):(\d{2})\s*Uhr"#,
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

    /// "Abgabe: <Tag>. <Monatsname> <Jahr>, <HHMM>"  (Technische Informatik;
    /// der Termin steht am Blatt-Ende, die Uhrzeit als 4-stellige Zahl ohne Doppelpunkt).
    private static func parseAbgabeKolonne(_ norm: String, quelle: String, blatt: Int?, woche: Int?) -> Abgabetermin? {
        guard let rx = try? NSRegularExpression(
            pattern: #"Abgabe:\s*(\d{1,2})\.\s*([A-Za-zÄäÖöÜüß]+)\s+(\d{4})(?:,\s*(\d{2})(\d{2}))?"#,
            options: [.caseInsensitive]
        ) else { return nil }
        let ns = norm as NSString
        guard let m = rx.firstMatch(in: norm, range: NSRange(location: 0, length: ns.length)) else { return nil }
        guard let tag = Int(ns.substring(with: m.range(at: 1))) else { return nil }
        let monatText = ns.substring(with: m.range(at: 2))
            .lowercased()
            .folding(options: [.diacriticInsensitive], locale: Locale(identifier: "de_DE"))
        guard let monat = monatsnamen[monatText] else { return nil }
        guard let jahr = Int(ns.substring(with: m.range(at: 3))) else { return nil }
        var dc = DateComponents()
        dc.calendar = Calendar.autoupdatingCurrent
        dc.day = tag
        dc.month = monat
        dc.year = jahr
        let hatZeit = m.range(at: 4).location != NSNotFound && m.range(at: 5).location != NSNotFound
        if hatZeit {
            dc.hour = Int(ns.substring(with: m.range(at: 4))) ?? 0
            dc.minute = Int(ns.substring(with: m.range(at: 5))) ?? 0
        }
        guard dc.isValidDate else { return nil }
        return Abgabetermin(
            blatt: blatt,
            woche: woche,
            datumKomponenten: dc,
            wochentag: nil,
            quelle: quelle,
            rohText: String(norm.prefix(220))
        )
    }

    /// Relative Abgabe-Angaben wie "Abgabe: Nächsten Freitag, 1600"/"Abgabe: Freitag, 1600"
    /// (Technische Informatik): deterministisch auflösen. Das Erscheinungsdatum steht im
    /// Blattkopf (z.B. "Freiburg, 8. Mai 2026"), der genannte Wochentag ist der ERSTE
    /// passende NACH diesem Datum. Zuverlässiger als KI-Raten, da exakt berechenbar.
    private static let wochentagIndex: [String: Int] = [
        "montag": 2, "dienstag": 3, "mittwoch": 4, "donnerstag": 5,
        "freitag": 6, "samstag": 7, "sonntag": 1,
    ]

    private static func parseRelativerTermin(_ norm: String, quelle: String, blatt: Int?, woche: Int?) -> Abgabetermin? {
        guard let kopfRx = try? NSRegularExpression(
            pattern: #"\b(\d{1,2})\.\s*([A-Za-zÄäÖöÜüß]+)\s+(\d{4})\b"#,
            options: [.caseInsensitive]
        ) else { return nil }
        let ns = norm as NSString
        let kopfBereich = min(ns.length, 700)

        // Alle Kopf-Treffer durchsuchen: Der erste Treffer muss kein echtes Datum
        // sein (z. B. "1. Übungsblatt Sommersemester 2026"), erst ein Treffer mit
        // gültigem Monatsnamen liefert das Erscheinungsdatum.
        var kopf: (tag: Int, monat: Int, jahr: Int)? = nil
        kopfRx.enumerateMatches(in: norm, range: NSRange(location: 0, length: kopfBereich)) { m, _, stop in
            guard let m else { return }
            guard let tag = Int(ns.substring(with: m.range(at: 1))),
                  (1...31).contains(tag) else { return }
            let monatText = ns.substring(with: m.range(at: 2))
                .lowercased()
                .folding(options: [.diacriticInsensitive], locale: Locale(identifier: "de_DE"))
            guard let monat = monatsnamen[monatText] else { return }
            guard let jahr = Int(ns.substring(with: m.range(at: 3))), (2000...2100).contains(jahr) else { return }
            kopf = (tag, monat, jahr)
            stop.pointee = true
        }
        guard let kopfDatumKomp = kopf else { return nil }

        // Relativen Wochentag im Ende suchen ("Abgabe: [Nächsten] <Wochentag>[, HHMM]").
        guard let relRx = try? NSRegularExpression(
            pattern: #"Abgabe:\s*(?:Nächsten?\s+)?(Montag|Dienstag|Mittwoch|Donnerstag|Freitag|Samstag|Sonntag)(?:\s*,\s*(\d{2})(\d{2}))?"#,
            options: [.caseInsensitive]
        ) else { return nil }
        let endeBereich = NSRange(location: max(0, ns.length - 1000), length: min(ns.length, 1000))
        guard let mr = relRx.firstMatch(in: norm, range: endeBereich) else { return nil }
        let zielWort = ns.substring(with: mr.range(at: 1)).lowercased()
        guard let ziel = wochentagIndex[zielWort] else { return nil }

        let kal = Calendar.current
        var kopfKomp = DateComponents()
        kopfKomp.year = kopfDatumKomp.jahr
        kopfKomp.month = kopfDatumKomp.monat
        kopfKomp.day = kopfDatumKomp.tag
        guard let kopfDatum = kal.date(from: kopfKomp) else { return nil }
        let kopfWochentag = kal.component(.weekday, from: kopfDatum)
        var delta = (ziel - kopfWochentag + 7) % 7
        if delta == 0 { delta = 7 }
        guard let abgabe = kal.date(byAdding: .day, value: delta, to: kopfDatum) else { return nil }
        let komp = kal.dateComponents([.year, .month, .day], from: abgabe)
        var dc = DateComponents()
        dc.calendar = Calendar.autoupdatingCurrent
        dc.year = komp.year; dc.month = komp.month; dc.day = komp.day
        let hatZeit = mr.range(at: 2).location != NSNotFound && mr.range(at: 3).location != NSNotFound
        if hatZeit {
            dc.hour = Int(ns.substring(with: mr.range(at: 2))) ?? 0
            dc.minute = Int(ns.substring(with: mr.range(at: 3))) ?? 0
        }
        guard dc.isValidDate else { return nil }
        return Abgabetermin(
            blatt: blatt,
            woche: woche,
            datumKomponenten: dc,
            wochentag: ns.substring(with: mr.range(at: 1)),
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
        let hatWochentag = istWochentag(ersterGruppeninhalt)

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
        case (true, 4): setzeDatum(tagG: 2, monatG: 3, jahrG: 4)
        case (false, 5): setzeDatumUndZeit(tagG: 1, monatG: 2, jahrG: 3, stundeG: 4, minuteG: 5)
        default: setzeDatum(tagG: 1, monatG: 2, jahrG: 3)
        }

        var dc = DateComponents()
        dc.calendar = Calendar.autoupdatingCurrent
        dc.day = tag; dc.month = monat; dc.year = jahr
        // Ohne Uhrzeit hour/minute bei nil lassen → `zeitKurz` bleibt leer
        // (UI zeigt dann "ganztags" statt "00:00 Uhr").
        if hatZeit { dc.hour = stunde; dc.minute = minute }
        return dc.isValidDate ? dc : nil
    }

    private static func wochentag(pattern: NSRegularExpression, text: String) -> String? {
        let ns = text as NSString
        guard let m = erstesMatch(pattern: pattern, text: text) else { return nil }
        let wert = ns.substring(with: m.range(at: 1))
        return wochentage.first { $0.caseInsensitiveCompare(wert) == .orderedSame } ?? nil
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
        // Wie weekdetect.py: "uebungsblatt01"/"ueblatt01"/"blatt-01" (auch mit
        // _ oder - als Trenner und optionaler führender 0).
        if let m = eineFee(#"(?:uebungsblatt|ueblatt|blatt)[\s_\-]*0?(\d{1,2})"#, in: quelle) {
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