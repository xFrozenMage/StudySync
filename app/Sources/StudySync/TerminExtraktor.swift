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

    /// Ohne Uhrzeit bleibt eine Abgabe bis zum Ende ihres Kalendertags offen.
    func istAbgelaufen(am jetzt: Date = Date()) -> Bool {
        guard let datum else { return false }
        if datumKomponenten?.hour != nil { return datum <= jetzt }
        let kalender = Calendar.autoupdatingCurrent
        guard let morgen = kalender.date(byAdding: .day, value: 1,
                                        to: kalender.startOfDay(for: datum)) else { return false }
        return morgen <= jetzt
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
        return "\(blattText) · Frist \(datumKurz)\(zeit)"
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
    static let wochentage = [
        "Montag", "Dienstag", "Mittwoch", "Donnerstag", "Freitag", "Samstag", "Sonntag",
        "Monday", "Tuesday", "Wednesday", "Thursday", "Friday", "Saturday", "Sunday",
    ]

    /// Wörter vor/nach einem Fach-Stichwort, die als Kontext gezogen werden.
    /// 12 statt 5: Im akademischen Deutsch stehen oft Füllphrasen zwischen
    /// Signalwort und Datum ("Die Abgabe für dieses Übungsblatt erfolgt bis
    /// spätestens ..."). 12 Wörter fangen solche Nebensätze sicher ein.
    static let kontextWoerter = 12

    /// Vollständige Extraktion inkl. On-Device-KI als Fallback. Die Regex-Stufe
    /// läuft zuerst (schnell, deterministisch); nur bei Nicht-Treffern wird die
    /// lokale Apple-Intelligence-Stufe (FoundationModels) befragt.
    ///
    /// `fach` kann Per-Fach-Suchworte (`extraktion.suchbegriffe`) mitbringen.
    /// Sind welche gesetzt, gilt deren deterministisches Ergebnis vor der
    /// globalen Regex; erst danach die Konfig-KI (Kontext + Blattkopf).
    static func extrahiereUebungen(in ordner: URL, fach: Fach? = nil, nurDatei: String? = nil) async -> [Abgabetermin] {
        var ergebnisse: [Abgabetermin] = []
        let suchbegriffe = fach?.extraktion?.suchbegriffe ?? []

        // Pro Blatt: Konfig-deterministisch > globale Regex > Konfig-KI > KI aufs ganze Blatt.
        // Die Konfig-KI läuft bewusst HINTER der (deterministischen) Regex: Formulierungen wie
        // "Abgabe: Nächsten Freitag, 1600" löst `parseRelativerTermin` exakt aus dem Blattkopf;
        // ein KI-Raten darf diese sichere Auflösung nicht überstimmen.
        var offeneBlätter: [(url: URL, rel: String)] = []
        let wurzel = ordner.resolvingSymlinksInPath().path + "/"
        for url in allePdf(in: ordner) {
            let pfad = url.resolvingSymlinksInPath().path
            guard pfad.hasPrefix(wurzel) else { continue }
            let rel = String(pfad.dropFirst(wurzel.count))
            if let nurDatei, rel != nurDatei { continue }
            guard istUebungsBlatt(rel) else { continue }
            guard let text = pdfText(url) else { continue }
            let norm = normalisiere(text)

            var termin: Abgabetermin?
            if !suchbegriffe.isEmpty {
                termin = await terminMitStichwortenDeterministisch(norm, suchbegriffe: suchbegriffe, quelle: rel)
            }
            if termin == nil, let regexTermin = parse(norm, quelle: rel) {
                termin = regexTermin
            }
            if termin == nil, !suchbegriffe.isEmpty {
                termin = await terminMitStichwortenKI(norm, suchbegriffe: suchbegriffe, quelle: rel)
            }
            // basisHinweis zentral für ALLE Stufen setzen (Konfig-Treffer haben sonst keinen).
            if var t = termin {
                if t.hinweis == nil { t.hinweis = basisHinweis(t) }
                ergebnisse.append(t)
            } else {
                offeneBlätter.append((url, rel))
            }
        }

        // KI-Fallback nur für die Blätter, die die Regex nicht auflösen konnte.
        // Modell-Laden kostet Zeit → nur dann überhaupt laden.
        // Zusätzlicher Schutz gegen ERFUNDENE Termine: Nur wenn der Text überhaupt
        // einen Frist-Hinweis (Abgabe/Frist/bis …) oder ein datumsartiges Token
        // enthält, darf die KI überhaupt einen Termin liefern – sonst halluziniert
        // das Modell auf datumsfreien Blättern (z. B. "Wiederholungsaufgaben") gern
        // einen pauschalen Termin, den es dann vor dem Lehrstuhltext nicht mehr prüft.
        if !offeneBlätter.isEmpty, #available(macOS 26.0, *) {
            for fall in offeneBlätter {
                guard let text = pdfText(fall.url) else { continue }
                guard kiIstSinnvoll(normalisiere(text)) else { continue }
                if var termin = await kiTermin(text: text, quelle: fall.rel) {
                    termin.hinweis = basisHinweis(termin)
                    ergebnisse.append(termin)
                    Benachrichtigung.logg("KI extrahierte Termin für \(fall.rel): \(termin.titel)")
                }
            }
        }

        entferneDubletten(&ergebnisse)
        markiereJahresAnomalien(&ergebnisse)
        return ergebnisse
            .sorted { ($0.datum ?? .distantPast) < ($1.datum ?? .distantPast) }
    }

    /// Kopien desselben Blattes (z. B. „Blatt2 (1).pdf“, „Logik Blatt 2.pdf“
    /// oder eine ältere Version „Blatt2.v1.pdf“) dürfen nicht mehrfach als
    /// Termin vorgeschlagen werden. Verglichen wird die fachliche Identität:
    /// Woche + Blatt + exaktes Datum/Uhrzeit. Bei gleichem Termin gewinnt der
    /// kanonische Dateiname (ohne Kopie-Kennung, kürzerer Name).
    private static func entferneDubletten(_ termine: inout [Abgabetermin]) {
        struct Schluessel: Hashable {
            let woche: Int?
            let blatt: Int?
            let jahr: Int?
            let monat: Int?
            let tag: Int?
            let stunde: Int?
            let minute: Int?
        }
        func schluessel(_ t: Abgabetermin) -> Schluessel? {
            guard t.blatt != nil || t.woche != nil, let dc = t.datumKomponenten else { return nil }
            return Schluessel(
                woche: t.woche, blatt: t.blatt,
                jahr: dc.year, monat: dc.month, tag: dc.day,
                stunde: dc.hour, minute: dc.minute
            )
        }
        func istKopie(_ quelle: String) -> Bool {
            let name = (quelle as NSString).lastPathComponent.lowercased()
            let muster = [#"\(\d+\)"#, #"(?:^|[ _\-])(?:kopie|copy)(?:[ _\-.]|$)"#, #"\.v\d+(?=\.)"#]
            let ns = name as NSString
            return muster.contains { pattern in
                guard let rx = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else { return false }
                return rx.firstMatch(in: name, range: NSRange(location: 0, length: ns.length)) != nil
            }
        }
        func istBesser(_ neu: Abgabetermin, als alt: Abgabetermin) -> Bool {
            let kNeu = istKopie(neu.quelle), kAlt = istKopie(alt.quelle)
            if kNeu != kAlt { return !kNeu }
            let nNeu = (neu.quelle as NSString).lastPathComponent
            let nAlt = (alt.quelle as NSString).lastPathComponent
            if nNeu.count != nAlt.count { return nNeu.count < nAlt.count }
            return neu.quelle < alt.quelle
        }

        var beste: [Schluessel: Abgabetermin] = [:]
        var ohneSchluessel: [Abgabetermin] = []
        for t in termine {
            guard let s = schluessel(t) else { ohneSchluessel.append(t); continue }
            if let alt = beste[s] {
                if istBesser(t, als: alt) { beste[s] = t }
            } else {
                beste[s] = t
            }
        }
        termine = Array(beste.values) + ohneSchluessel
    }

    /// Verhindert ausgedachte Termine: Die ganze-Blatt-KI läuft nur, wenn der Text
    /// einen Frist-Hinweis (Abgabe/Frist/Deadline/Rückgabe/Abzugeben/bis … bzw.
    /// englisch due/deadline/assignment/submission/homework) enthält.
    /// Eine bloße Datumsangabe reicht dafür NICHT – sonst erfindet das Modell etwa
    /// bei Präsenzaufgaben ("Woche vom 20.10.–27.10.2025") einen Abgabetermin.
    private static let kiDatumMuster =
        #"(?i)(?:\b\d{1,2}\.\s*\d{1,2}\.?(?:\s*(?:19|20)\d{2})?"# +
        #"|\b\d{1,2}\.?\s*(?:januar|februar|maerz|märz|april|mai|juni|juli|august|september|oktober|november|dezember|january|february|march|may|june|july|october|december)\b"# +
        #"|\b(?:montag|dienstag|mittwoch|donnerstag|freitag|samstag|sonntag|monday|tuesday|wednesday|thursday|friday|saturday|sunday)\b"# +
        #"|\b(?:morgen|übermorgen|heute|nächste[nr]?|next|bis)\b)"#

    private static func kiIstSinnvoll(_ norm: String) -> Bool {
        // Verneinte Angaben („Keine Abgabe“, „Abgabe: Keine Besprechung“)
        // dürfen die KI nicht triggern – sonst erfindet sie auf einem Blatt
        // ohne Frist einen Termin (z. B. aus „freitags um 12:00“).
        let bereinigt = norm
            .replacingOccurrences(
                of: #"(?i)\b(?:keine|kein|keinen|keiner|keinem|keines|ohne)\s+(?:abgabe|abgabetermin|abgabefrist|abgabe-frist|frist|deadline|rückgabe|rückgab)\b"#,
                with: " ", options: [.regularExpression]
            )
            .replacingOccurrences(
                of: #"(?i)\b(?:abgabe|abgabetermin|abgabefrist|abgabe-frist|frist|deadline)\s*:\s*kein(?:e|en|er|em|es)?\b"#,
                with: " ", options: [.regularExpression]
            )
        let ns = bereinigt as NSString
        let gesamt = NSRange(location: 0, length: ns.length)

        // Frist-Stichwort nur dann als Signal werten, wenn in der Nähe auch
        // ein Datums-/Zeitbezug steht. So löst „Abgabe der Tutorate freitags“
        // auf Blatt 0 keine KI aus.
        let stichwortRx = try? NSRegularExpression(
            pattern: #"(?i)\b(?:abgabe(?:termin|frist)?|frist|deadline|rückgabe|rückgab|abzugeben|einzureichen|einwerfen|einwurf|briefkasten|due|assignment|submission|homework)\b"#
        )
        let datumRx = try? NSRegularExpression(pattern: kiDatumMuster)
        if let stichwortRx, let datumRx {
            for m in stichwortRx.matches(in: bereinigt, range: gesamt) {
                let start = max(0, m.range.location - 60)
                let ende = min(ns.length, NSMaxRange(m.range) + 140)
                let umgebung = ns.substring(with: NSRange(location: start, length: ende - start))
                let u = umgebung as NSString
                if datumRx.firstMatch(in: umgebung, range: NSRange(location: 0, length: u.length)) != nil {
                    return true
                }
            }
        }
        // „bis <Wochentag/Datum>“ auch ohne Stichwort (z. B. „spätestens bis 30.10.“).
        let bisRx = try? NSRegularExpression(
            pattern: #"(?i)\bbis\s+(?:zum?|am|den)?\s*(?:montag|dienstag|mittwoch|donnerstag|freitag|samstag|sonntag|morgen|übermorgen|\d{1,2}\.\s*\d{1,2}\.)"#
        )
        return bisRx?.firstMatch(in: bereinigt, range: gesamt) != nil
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

    /// Erkennt Übungsblätter am Dateinamen. Der Übungsbegriff darf auch mitten
    /// im Namen stehen („Logik Blatt 1.pdf“, „dbis-exercise-03.pdf“). Lösungs-
    /// PDFs werden ausgeschlossen, damit sie keine zusätzliche Frist erzeugen.
    /// Umlaute werden vorher auf die ae/ue/oe-Form normalisiert.
    static func istUebungsBlatt(_ rel: String) -> Bool {
        let s = normalisiereName(rel)
        guard let name = s.split(separator: "/").last.map(String.init) else { return false }
        if istLoesungsDatei(name) { return false }
        if name.contains("ueblatt") || name.contains("uebungsblatt") { return true }
        guard let rx = try? NSRegularExpression(
            pattern: #"(?:^|[^a-z0-9])(?:blatt|uebung|aufgabe|exercise|sheet|assignment|homework|hw|serie|lab|problem|tutorium)[ _\-]?\d"#
        ) else { return false }
        return rx.firstMatch(in: name, range: NSRange(location: 0, length: (name as NSString).length)) != nil
    }

    /// Dateiname auf Kleinschreibung + ae/oe/ue normalisieren (wie classify.py).
    private static func normalisiereName(_ s: String) -> String {
        s.lowercased()
            .replacingOccurrences(of: "ä", with: "ae")
            .replacingOccurrences(of: "ö", with: "oe")
            .replacingOccurrences(of: "ü", with: "ue")
            .replacingOccurrences(of: "ß", with: "ss")
    }

    private static func istLoesungsDatei(_ name: String) -> Bool {
        let muster = [#"loesung|solution"#, #"(?:^|[^a-z])(?:sol|lsg)(?:[^a-z]|$)"#]
        let ns = name as NSString
        return muster.contains { pattern in
            guard let rx = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else { return false }
            return rx.firstMatch(in: name, range: NSRange(location: 0, length: ns.length)) != nil
        }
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

    /// Normiert den PDF-Text: NBSP → Leerzeichen, alle Whitespace-Folgen zu
    /// einem einzigen Leerzeichen. Gleiche Normierung wie `parse`.
    private static func normalisiere(_ text: String) -> String {
        text
            .replacingOccurrences(of: "\u{00A0}", with: " ")
            .split(whereSeparator: \.isWhitespace)
            .joined(separator: " ")
    }

    private static func allePdf(in dir: URL) -> [URL] {
        let fm = FileManager.default
        guard let ents = try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil) else { return [] }
        var out: [URL] = []
        for e in ents {
            // Alte PDF-Versionen sind keine neuen Übungsblätter. Ihr anderer
            // Dateipfad würde sonst die bereits gespeicherte Bestätigung umgehen.
            if ["archive", "archiv"].contains(e.lastPathComponent.lowercased()) { continue }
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
        let norm = normalisiere(text)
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

        // Allgemeine Stichwort-Stufe (auch ohne fach-spezifische Konfiguration):
        // fängt Sätze wie „Abgabe: als PDF auf ILIAS bis 30.10.2026, 12:00 Uhr“
        // oder „Abgabe 02.11.2026 um 14 Uhr“ deterministisch ab. Verneinte
        // Vorkommen („Keine Abgabe“) werden in `kontexte` übersprungen.
        if let termin = parseStandardStichworte(norm, quelle: quelle, blatt: blatt, woche: woche) {
            return termin
        }

        // Fallback: Datum in der Nähe von "Abgabetermin"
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

    /// Allgemeine Frist-Stichworte, die auch ohne `extraktion.suchbegriffe`
    /// im Fach greifen. Reihenfolge = Priorität; „due/deadline/submission“
    /// decken englische Blätter mit ab.
    private static let standardSuchbegriffe = [
        "Abgabetermin", "Abgabefrist", "Abgabe", "Frist", "Deadline",
        "due", "submission", "Einreichung", "Einwurf",
    ]

    private static func parseStandardStichworte(_ norm: String, quelle: String, blatt: Int?, woche: Int?) -> Abgabetermin? {
        let kontext = kontexte(norm, suchbegriffe: standardSuchbegriffe)
        for (suchwort, snippet) in kontext {
            guard let dc = datumImKontext(snippet, suchwort: suchwort) else { continue }
            return Abgabetermin(
                blatt: blatt,
                woche: woche,
                datumKomponenten: dc,
                wochentag: wochentagImKontext(snippet),
                quelle: quelle,
                rohText: String(norm.prefix(220))
            )
        }
        return nil
    }

    // MARK: - Konfig-Stufe (Per-Fach-Suchworte)

    /// Stufe 0-Deterministik: der Nutzer hat pro Fach Worte hinterlegt, NACH denen
    /// das Abgabedatum steht (z. B. "Abgabe" oder "Deadline"). Zu jedem Treffer
    /// werden `kontextWoerter` Wörter davor/danach gezogen und darin ein Literal-
    /// Datum gesucht (TT.MM.JJJJ oder Tag. Monat Jahr). Liefert kein deterministisches
    /// Datum, folgt danach die globale Regex; erst wenn auch diese scheitert, geht
    /// der Kontext (samt Blattkopf) an die KI (siehe `terminMitStichwortenKI`).
    private static func terminMitStichwortenDeterministisch(_ norm: String, suchbegriffe: [String], quelle: String) async -> Abgabetermin? {
        let blatt = blattAus(quelle: quelle)
        let woche = wocheAus(quelle: quelle)
        let kontext = kontexte(norm, suchbegriffe: suchbegriffe)
        guard !kontext.isEmpty else { return nil }

        for (suchwort, snippet) in kontext {
            guard let dc = datumImKontext(snippet, suchwort: suchwort) else { continue }
            return Abgabetermin(
                blatt: blatt,
                woche: woche,
                datumKomponenten: dc,
                wochentag: wochentagImKontext(snippet),
                quelle: quelle,
                rohText: String(norm.prefix(220))
            )
        }
        return nil
    }

    /// Stufe 0-KI: der deterministische Konfig-Treffer und die globale Regex haben
    /// kein Datum geliefert → die Ausschnitte samt Blattkopf an die lokale KI geben.
    private static func terminMitStichwortenKI(_ norm: String, suchbegriffe: [String], quelle: String) async -> Abgabetermin? {
        let blatt = blattAus(quelle: quelle)
        let woche = wocheAus(quelle: quelle)
        // Nur Ausschnitte mit Datums-/Relativbezug an die KI geben. Ein bloßes
        // „Abgabe der Tutorate“ (Blatt 0) oder eine Lösung ohne Frist darf die
        // KI nicht zum Erfinden eines Termins verleiten.
        let kontext = kontexte(norm, suchbegriffe: suchbegriffe)
            .filter { kontextKannTerminEnthalten($0.snippet, suchwort: $0.suchwort) }
        guard !kontext.isEmpty, #available(macOS 26.0, *) else { return nil }

        // Kein Literal-Datum im Kontext → die Ausschnitte samt Blattkopf der
        // KI geben. Der Kopf erlaubt das Auflösen relativer Termine.
        let kopf = String(norm.prefix(500))
        let kontextText = kontext.map { "\($0.suchwort): \($0.snippet)" }.joined(separator: "\n")
        guard let roh = await KiTerminExtraktor.extrahiere(konfigKopf: kopf, kontext: kontextText) else { return nil }
        return Abgabetermin(
            blatt: blatt,
            woche: woche,
            datumKomponenten: roh.datumKomponenten,
            wochentag: roh.wochentag,
            quelle: quelle,
            rohText: String(norm.prefix(220))
        )
    }

/// Alle Vorkommen jedes Suchworts, je mit ±`kontextWoerter` Wörtern.
    /// Ein Token trifft nur bei exakter Übereinstimmung (nach Trimmen der
    /// Satzzeichen) — so erfasst "Abgabe" nicht ungewollt "Abgabetermin",
    /// und die globale Regex kann an dessen Stelle greifen.
    /// VERNEINTE Vorkommen werden übersprungen: In "keine Abgabe" steht der
    /// Termin nicht dahinter, aber der ±12-Wörter-Ausschnitt enthält leicht
    /// eine fremde Datumsangabe (z. B. den Feiertag "Am 4. Juni …"), die die
    /// Stufe 0 sonst als Abgabetermin verkaufen würde.
    private static func kontexte(_ norm: String, suchbegriffe: [String]) -> [(suchwort: String, snippet: String)] {
        let tokens = norm.split(separator: " ").map(String.init)
        let verneinungen: Set<String> = ["kein", "keine", "keinen", "keiner", "keinem", "keines", "nicht", "nichts", "no"]
        var ergebnisse: [(String, String)] = []
        for such in suchbegriffe {
            let ziel = such.lowercased()
            for (i, token) in tokens.enumerated() {
                let t = token.lowercased().trimmingCharacters(in: CharacterSet.alphanumerics.inverted)
                guard t == ziel else { continue }
                if i > 0 {
                    let vor = tokens[i - 1].lowercased().trimmingCharacters(in: CharacterSet.alphanumerics.inverted)
                    if verneinungen.contains(vor) { continue }
                }
                let von = max(0, i - TerminExtraktor.kontextWoerter)
                let bis = min(tokens.count - 1, i + TerminExtraktor.kontextWoerter)
                ergebnisse.append((such, tokens[von...bis].joined(separator: " ")))
            }
        }
        return ergebnisse
    }

    /// Deterministische Datumssuche im Kontext-Ausschnitt: zuerst TT.MM.JJJJ
    /// (nahe am Suchwort), dann "Tag. Monatsname Jahr".
    /// Wichtig: Der Anker wird per WORTGRENZEN-Regex gesetzt, nicht per
    /// `range(of:)` – sonst trifft etwa "Abgabe" das Präfix in "Abgabetermin"
    /// und das Datum wird am falschen Wort gemessen. Ebenso wichtig: Bei einer
    /// relativen Formulierung ("Abgabe: [Nächsten] Freitag, 1600") liefert der
    /// Monatsname-Pfad sonst das ERSCHEINUNGSDATUM aus dem Blattkopf als Termin;
    /// dann gibt der deterministische Pfad bewusst nach (die Regex/KI löst den
    /// relativen Termin über den Wochentag korrekt auf).
    private static func datumImKontext(_ snippet: String, suchwort: String) -> DateComponents? {
        // Bug 123: Der Matchbereich wurde aus dem Kleinschreiben-String
        // erzeugt und auf das Original-Snippet angewendet – bei Zeichen wie
        // İ (U+0130) weichen die Längen ab und der Index ist falsch (oder
        // ein Index aus einem fremden String trappt). Die Regex läuft jetzt
        // direkt case-insensitiv auf dem Original.
        let musterText = "\\b" + NSRegularExpression.escapedPattern(for: suchwort) + "\\b"
        guard let rx = try? NSRegularExpression(pattern: musterText, options: [.caseInsensitive]) else { return nil }
        guard let m = rx.firstMatch(in: snippet, range: NSRange(location: 0, length: (snippet as NSString).length)) else { return nil }
        let wb = Range(m.range(at: 0), in: snippet) ?? snippet.startIndex..<snippet.startIndex
        if let dc = naechstesDatum(in: snippet, nahe: wb) { return dc }
        if hatRelativenWochentagDirektNach(snippet, suchwort: suchwort) { return nil }
        return datumMitMonatsname(in: snippet, nahe: wb)
    }

    /// Enthält der Ausschnitt um das Stichwort einen brauchbaren Hinweis für
    /// die KI? Entweder einen relativen Wochentag (auch „bis Freitag“) oder
    /// eine Datumsangabe ohne vollständiges Jahr („15.06.“ / „15. Juni“).
    private static func kontextKannTerminEnthalten(_ snippet: String, suchwort: String) -> Bool {
        let tag = "(Montag|Dienstag|Mittwoch|Donnerstag|Freitag|Samstag|Sonntag)"
        let musterText = "\\b" + NSRegularExpression.escapedPattern(for: suchwort) +
            "\\b\\W*(?:(?:bis|am|zum|den|nächsten?|diesen?|kommenden?)\\W+)*\\b" + tag + "\\b"
        if let rx = try? NSRegularExpression(pattern: musterText, options: [.caseInsensitive]) {
            let ns = snippet as NSString
            if rx.firstMatch(in: snippet, range: NSRange(location: 0, length: ns.length)) != nil { return true }
        }
        let datumText = #"(?i)\b\d{1,2}\.\s*(?:\d{1,2}\.?|[a-zäöüß]{3,})"#
        if let rx = try? NSRegularExpression(pattern: datumText) {
            let ns = snippet as NSString
            if rx.firstMatch(in: snippet, range: NSRange(location: 0, length: ns.length)) != nil { return true }
        }
        return false
    }

    /// Relative Signatur wie "Abgabe: Nächsten Freitag" bzw. "Abgabe, Montag"?
    /// Nur der WOCHTAGSNAME direkt (nach Komma/Doppelpunkt) hinter dem Suchwort
    /// zählt – "Abgabetermin" zählt nicht (Wortgrenze), "Abgabe am Freitag" auch
    /// nicht (dazwischen steht ein Wort).
    private static func hatRelativenWochentagDirektNach(_ snippet: String, suchwort: String) -> Bool {
        let tag = "(Montag|Dienstag|Mittwoch|Donnerstag|Freitag|Samstag|Sonntag)"
        let musterText = "\\b" + NSRegularExpression.escapedPattern(for: suchwort.lowercased()) +
            "\\W*(?:Nächsten?\\W*)?\\b" + tag + "\\b"
        guard let rx = try? NSRegularExpression(pattern: musterText, options: [.caseInsensitive]) else { return false }
        let klein = snippet.lowercased()
        return rx.firstMatch(in: klein, range: NSRange(location: 0, length: (klein as NSString).length)) != nil
    }

    /// "TT. Monatsname JJJJ" (Jahr optional) nahe dem Suchwort. Eine direkt
    /// darauf folgende Uhrzeit wird über `uhrzeitNach` mitgenommen – Formate
    /// "…, 16:00 Uhr", "… 16.00" UND die vierstellige TI-Konvention "…, 1600".
    private static func datumMitMonatsname(in snippet: String, nahe range: Range<String.Index>) -> DateComponents? {
        // Punkt nach der Tageszahl optional: „15. Juni 2026“ und „15 June 2026“.
        let re = #"(\d{1,2})\.?\s*([A-Za-zÄäÖöÜüß]+)(?:\s+(\d{4}))?"#
        guard let rx = try? NSRegularExpression(pattern: re, options: [.caseInsensitive]) else { return nil }
        let ns = snippet as NSString
        let zielOffset = range.lowerBound.utf16Offset(in: snippet)
        var bester: (Int, DateComponents)?
        rx.enumerateMatches(in: snippet, range: NSRange(location: 0, length: ns.length)) { m, _, _ in
            guard let m else { return }
            guard let tag = Int(ns.substring(with: m.range(at: 1))), (1...31).contains(tag) else { return }
            let monatText = ns.substring(with: m.range(at: 2))
                .lowercased()
                .folding(options: [.diacriticInsensitive], locale: Locale(identifier: "de_DE"))
            guard let monat = monatsnamen[monatText] else { return }
            var jahr = 0
            if m.range(at: 3).location != NSNotFound {
                jahr = Int(ns.substring(with: m.range(at: 3))) ?? 0
            }
            if jahr == 0 { jahr = Calendar.current.component(.year, from: Date()) }
            var dc = DateComponents()
            dc.calendar = Calendar.autoupdatingCurrent
            dc.day = tag; dc.month = monat; dc.year = jahr
            if let zeit = uhrzeitNach(snippet, ab: m.range(at: 0)) {
                dc.hour = zeit.hour; dc.minute = zeit.minute
            }
            guard dc.isValidDate else { return }
            let abstand = abs(m.range(at: 0).location - zielOffset)
            if bester == nil || abstand < bester!.0 { bester = (abstand, dc) }
        }
        return bester?.1
    }

    /// Optional direkt hinter einer Datumsangabe stehende Uhrzeit. Formate:
    /// "16:00", "16.00", "1600" (vierstellig, Konvention Technische Informatik)
    /// und "14 Uhr" (nur die Stunde – z. B. Logik: „Abgabe 02.11.2026 um 14 Uhr"),
    /// jeweils optional "Uhr" danach; davor wahlweise ", ", "um", "bis" oder
    /// "bis um".
    /// Der Ausschnitt ist bewusst kurz (16 Zeichen), damit keine weiter entfernte
    /// Jahreszahl als Uhrzeit missdeutet wird.
    private static func uhrzeitNach(_ text: String, ab range: NSRange) -> (hour: Int, minute: Int)? {
        let rest = (text as NSString).substring(from: range.location + range.length)
        let probe = String(rest.prefix(20))
        // Auch englisch „at 14:00“; „Uhr“ und „at“ case-insensitiv.
        let re = #"^\s*(?:,\s+)?(?:(?:um|at)\s+|bis(?:\s*um)?\s+)?(?:(\d{1,2}):(\d{2})|(\d{1,2})\.(\d{2})|(\d{1,2})(\d{2})|(\d{1,2})\s*Uhr)(?:\s*Uhr)?"#
        guard let rx = try? NSRegularExpression(pattern: re, options: [.caseInsensitive]),
              let m = rx.firstMatch(in: probe, range: NSRange(location: 0, length: (probe as NSString).length)) else { return nil }
        let ns = probe as NSString
        if m.range(at: 1).location != NSNotFound, m.range(at: 2).location != NSNotFound,
           let h = Int(ns.substring(with: m.range(at: 1))),
           let mi = Int(ns.substring(with: m.range(at: 2))),
           (0...23).contains(h), (0...59).contains(mi) {
            return (h, mi)
        }
        // Bug 114: Format "16.00" (Gruppen 3/4) wurde vom Regex erkannt,
        // aber nie ausgewertet – die Uhrzeit ging verloren.
        if m.range(at: 3).location != NSNotFound, m.range(at: 4).location != NSNotFound,
           let h = Int(ns.substring(with: m.range(at: 3))),
           let mi = Int(ns.substring(with: m.range(at: 4))),
           (0...23).contains(h), (0...59).contains(mi) {
            return (h, mi)
        }
        if m.range(at: 5).location != NSNotFound, m.range(at: 6).location != NSNotFound,
           let h = Int(ns.substring(with: m.range(at: 5))),
           let mi = Int(ns.substring(with: m.range(at: 6))),
           (0...23).contains(h), (0...59).contains(mi) {
            return (h, mi)
        }
        // Stunde ohne Minutenangabe („… um 14 Uhr“). Ohne das blieb der Termin
        // ohne Uhrzeit und wurde in der Erinnerung als „ganztags“ angezeigt,
        // obwohl die Frist im Blatt auf eine Uhrzeit fällt.
        if m.range(at: 7).location != NSNotFound,
           let h = Int(ns.substring(with: m.range(at: 7))),
           (0...23).contains(h) {
            return (h, 0)
        }
        return nil
    }

    /// Erster Wochentagsname im Kontext (für `basisHinweis`).
    private static func wochentagImKontext(_ s: String) -> String? {
        let tage = ["Sonntag", "Montag", "Dienstag", "Mittwoch", "Donnerstag", "Freitag", "Samstag"]
        for t in tage where s.range(of: t, options: .caseInsensitive) != nil { return t }
        return nil
    }

    /// "Abgabe bis <Wochentag>, [den] <Tag>. <Monatsname> [<Jahr>] um <HH>:<MM> Uhr"
    /// (Der "den" ist optional: "Abgabe bis Freitag, 15. Mai 2026 um 12:00 Uhr".)
    private static let monatsnamen: [String: Int] = [
        "januar": 1, "februar": 2, "maerz": 3, "märz": 3, "marz": 3,
        "april": 4, "mai": 5, "juni": 6, "juli": 7, "august": 8,
        "september": 9, "oktober": 10, "november": 11, "dezember": 12,
        "january": 1, "february": 2, "march": 3, "may": 5, "june": 6,
        "july": 7, "october": 10, "december": 12,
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

        // Relativen Wochentag im Dokument suchen ("Abgabe: [Nächsten] <Wochentag>[, HHMM]").
        // Über das GESAMTE Dokument statt nur am Ende: Manche Vorlesungen setzen die
        // relative Angabe direkt in den Kopfbereich; bei langen Blättern läge sie sonst
        // außerhalb des letzten 1000-Zeichen-Fensters.
        guard let relRx = try? NSRegularExpression(
            pattern: #"Abgabe:\s*(?:Nächsten?\s+)?(Montag|Dienstag|Mittwoch|Donnerstag|Freitag|Samstag|Sonntag)(?:\s*,\s*(\d{2})(\d{2}))?"#,
            options: [.caseInsensitive]
        ) else { return nil }
        guard let mr = relRx.firstMatch(in: norm, range: NSRange(location: 0, length: ns.length)) else { return nil }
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
        } else if let zeit = uhrzeitNach(norm, ab: mr.range(at: 0)) {
            dc.hour = zeit.hour
            dc.minute = zeit.minute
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
    /// Präfix flexibel: "Abgabetermin:"/ "Abgabe:" oder ohne Doppelpunkt – damit greifen
    /// auch Formulierungen wie "Abgabe: 15.05.2026" oder "Abgabetermin 15.05.2026".
    private static let muster: [NSRegularExpression] = {
        let rau = [
            #"(?:Abgabetermin|Abgabe):?\s*(Montag|Dienstag|Mittwoch|Donnerstag|Freitag|Samstag|Sonntag),\s*(\d{1,2})\.(\d{1,2})\.(\d{4}),?\s*bis(?:\s*um)?\s*(\d{1,2}):(\d{2})\s*Uhr"#,
            #"(?:Abgabetermin|Abgabe):?\s*(Montag|Dienstag|Mittwoch|Donnerstag|Freitag|Samstag|Sonntag),\s*(\d{1,2})\.(\d{1,2})\.(\d{4})"#,
            #"(?:Abgabetermin|Abgabe):?\s*(\d{1,2})\.(\d{1,2})\.(\d{4}),?\s*bis(?:\s*um)?\s*(\d{1,2}):(\d{2})\s*Uhr"#,
            #"(?:Abgabetermin|Abgabe):?\s*(\d{1,2})\.(\d{1,2})\.(\d{4})"#,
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
        if hatZeit {
            guard (0...23).contains(stunde), (0...59).contains(minute) else { return nil }
            dc.hour = stunde; dc.minute = minute
        } else if let zeit = uhrzeitNach(text, ab: m.range(at: 0)) {
            // Auch hinter Kurzformen wie „Abgabe 02.11.2026 um 14 Uhr“ oder
            // „Abgabe: 07.11.2026, 12:00“ die Uhrzeit mitnehmen.
            dc.hour = zeit.hour; dc.minute = zeit.minute
        }
        return dc.isValidDate ? dc : nil
    }

    private static func wochentag(pattern: NSRegularExpression, text: String) -> String? {
        let ns = text as NSString
        guard let m = erstesMatch(pattern: pattern, text: text) else { return nil }
        let wert = ns.substring(with: m.range(at: 1))
        return wochentage.first { $0.caseInsensitiveCompare(wert) == .orderedSame } ?? nil
    }

    /// Nächstes Datum (TT.MM.JJJJ) zum gegebenen Bereich. Eine direkt dahinter
    /// stehende Uhrzeit ("15.05.2026, 14:00 Uhr" / "15.05.2026 14:00" /
    /// "15.05.2026, 1600") wird über `uhrzeitNach` mitgenommen; ohne Uhrzeit
    /// bleiben hour/minute NIL, damit die UI "ganztags" statt "00:00 Uhr" zeigt
    /// (gleiche Regel wie `auswerten`).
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
            dc.day = tag; dc.month = monat; dc.year = jahr
            if let zeit = uhrzeitNach(text, ab: m.range(at: 0)) {
                dc.hour = zeit.hour; dc.minute = zeit.minute
            }
            guard dc.isValidDate else { return }
            let abstand = abs(m.range(at: 0).location - zielOffset)
            if best == nil || abstand < best!.0 { best = (abstand, dc) }
        }
        return best?.1
    }

    static func blattAus(quelle: String) -> Int? {
        // Reihenfolge wie in weekdetect.py: „Blatt“ gewinnt vor „Übung“, damit
        // z. B. „Übung 2 Blatt 3.pdf“ als Blatt 3 gilt. „Blatt 0“ bleibt 0,
        // solange kein positives Vorkommen gefunden wird.
        let muster = [
            #"(?:^|[^a-z0-9])uebungsblatt[ _\-]*0?(\d{1,2})(?![0-9])"#,
            #"(?:^|[^a-z0-9])ueblatt[ _\-]*0?(\d{1,2})(?![0-9])"#,
            #"(?:^|[^a-z0-9])blatt[ _\-]*0?(\d{1,2})(?![0-9])"#,
            #"(?:^|[^a-z0-9])(?:exercise|sheet|assignment|aufgabe|homework|hw|serie|lab|problem)[ _\-]*0?(\d{1,2})(?![0-9])"#,
            #"(?:^|[^a-z0-9])uebung[ _\-]*0?(\d{1,2})(?![0-9])"#,
        ]
        for pattern in muster {
            if let n = zahlAus(pattern, in: quelle) { return n }
        }
        return nil
    }

    static func wocheAus(quelle: String) -> Int? {
        let text = normalisiereName(quelle)
        if let n = zahlAus(#"(?:^|[^a-z0-9])(?:woche|week)\s*0?(\d{1,2})(?![0-9])"#, in: text) {
            return n
        }
        // Kalenderwochen-Ordner („KW 07“) als Fallback; KW 0 ist keine Woche.
        if let n = zahlAus(#"(?:^|[^a-z0-9])kw\s*0?(\d{1,2})(?![0-9])"#, in: text), n > 0 {
            return n
        }
        return nil
    }

    /// Erste positive Zahl eines Regex; nur wenn ausschließlich 0 vorkommt,
    /// wird 0 geliefert („Woche 0 / Woche 03“ → 3, „Blatt0.pdf“ → 0).
    private static func zahlAus(_ pattern: String, in s: String) -> Int? {
        let text = normalisiereName(s)
        guard let rx = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else { return nil }
        let ns = text as NSString
        var fallback: Int? = nil
        for m in rx.matches(in: text, range: NSRange(location: 0, length: ns.length)) {
            guard let n = Int(ns.substring(with: m.range(at: 1))) else { continue }
            if n > 0 { return n }
            fallback = 0
        }
        return fallback
    }
}
