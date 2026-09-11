import Foundation
#if canImport(FoundationModels)
import FoundationModels

/// On-Device-Extraktion eines Abgabetermins über Apples FoundationModels
/// (Apple Intelligence). Läuft komplett lokal auf dem Mac, offline und ohne
/// API-Gebühren. Wird nur als Fallback genutzt, wenn die schnelle Regex-Stufe
/// in `TerminExtraktor` keinen Treffer liefert.
///
/// Wichtig (bei der Entwicklung verifiziert): Das lokale Modell liefert einzelne
/// Zahlen-Felder (tag/monat/jahr) bei freiem Prompting zuverlässig ERST, wenn
/// man es einen Datum-STRING im Format DD.MM.YYYY ausgeben lässt. Danach wird
/// dieser String mit bewährter Parser-Logik in `DateComponents` überführt.
@available(macOS 26.0, *)
enum KiTerminExtraktor {
    /// Wird vom Modell generiert. Über `@Generable` erzeugt Apple automatisch
    /// das JSON-Schema; die Felder sind optional, damit "kein Datum" = nil ist.
    /// `fileprivate` nötig, weil das Macro eine Extension im gleichen File erzeugt.
    @Generable
    fileprivate struct KiDatum: Sendable {
        var datum: String?    // erwartetes Format DD.MM.YYYY
        var uhrzeit: String?  // erwartetes Format HH:MM
        var wochentag: String?
    }

    /// Extrahierter Datensatz, bevor er in `Abgabetermin` überführt wird.
    struct Rohergebnis {
        var datumKomponenten: DateComponents?
        var wochentag: String?
    }

    /// Versucht, aus dem (bereits normalisierten) PDF-Volltext per On-Device-KI
    /// einen Abgabetermin zu extrahieren. Liefert `nil`, wenn kein Datum gefunden
    /// oder das Modell nicht verfügbar/fehlerhaft ist.
    ///
    /// Wichtig: Pro Aufruf wird eine FRISCHE `LanguageModelSession` erzeugt.
    /// Eine über mehrere Blätter geteilte Session nimmt den Transcript aller
    /// bisherigen Antworten mit – nach wenigen Blättern reißt das die
    /// Kontext-Fenster-Grenze (fehler „exceededContextWindowSize", der die
    /// frühere App-Version lahmlegte). Modell-Laden kostet dabei dank System-Cache
    /// keine nennenswerte Zeit (verifiziert: ~gleiche Latenz pro Aufruf).
    static func extrahiere(text: String) async -> Rohergebnis? {
        // Nur einen kurzen, fokussierten Textausschnitt senden. Die Volltexte
        // der Übungsblätter sind groß; ein zu langer Prompt überlief früher den
        // Kontext ("context window exceeded"). Der Termin steht praktisch immer
        // im Kopfbereich des Blattes.
        let fokus = fokussiere(text)
        return await holeDatum(fokus)
    }

    /// Konfig-geführte Extraktion (Per-Fach-Stichworte): Der Aufrufer reicht
    /// bereits einen kleinen, zugeschnittenen Text mit, und zwar den Blattkopf
    /// (Erscheinungsdatum für relative Termine) plus die Kontext-Ausschnitte um
    /// die Stichworte des Nutzers. Kein `fokussiere`, der Text ist schon klein.
    static func extrahiere(konfigKopf kopf: String, kontext: String) async -> Rohergebnis? {
        let text = "Kopf des Blattes (für das Erscheinungsdatum):\n\(kopf)\n\n" +
                   "Kontext-Ausschnitte um die vom Nutzer gesetzten Stichworte " +
                   "(dort steht der Abgabetermin vermutlich nahe bei):\n\(kontext)"
        return await holeDatum(text)
    }

    /// Gemeinsamer Kern: prompt + Modell-Antwort auswerten.
    private static func holeDatum(_ text: String) async -> Rohergebnis? {
        guard !text.isEmpty else { return nil }

        do {
            let session = LanguageModelSession(model: .default)
            let antwort = try await session.respond(to: bauePrompt(text), generating: KiDatum.self)
            let inhalt = antwort.content
            guard let datumString = inhalt.datum?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !datumString.isEmpty else { return nil }
            guard let dc = parseDatum(datumString) else { return nil }
            var komponenten = dc
            if let zeit = inhalt.uhrzeit?.replacingOccurrences(of: ",", with: "."),
               let uhr = parseUhrzeit(zeit) {
                komponenten.hour = uhr.hour
                komponenten.minute = uhr.minute
            }
            return Rohergebnis(
                datumKomponenten: komponenten,
                wochentag: inhalt.wochentag?.trimmingCharacters(in: .whitespacesAndNewlines)
            )
        } catch {
            Benachrichtigung.logg("KI-Extraktion fehlgeschlagen: \(error)")
            return nil
        }
    }

    private static func bauePrompt(_ text: String) -> String {
        """
        Du liest den Anfang (Kopf) und das Ende eines Übungsblattes einer Universität \
        und suchst den Abgabetermin (wann der Übungszettel abgegeben werden muss).

        Das Dokument kann auf Deutsch ODER auf Englisch sein – erkenne die Sprache am Text \
        und suche entsprechend nach Frist-Hinweisen. Englische Hinweise sind z. B. \
        "due", "deadline", "due date", "assignment", "submission", "hand in", \
        "until", "by <Wochentag>".

        Es ist VOLLKOMMEN IN ORDNUNG, wenn der Zettel keinen Abgabetermin nennt – viele \
        Blätter haben keinen. In dem Fall lasse das Feld datum einfach leer; das ist eine \
        richtige Antwort und gehört nicht erfunden.

        Antworte ausschließlich mit den drei Feldern:
        - datum: Abgabedatum exakt im Format TT.MM.JJJJ, sofern ein Datum im Text steht \
          (auch ein englisches Datum wie "15 June 2026" oder "June 15, 2026" wird so umgerechnet).
        - uhrzeit: die Uhrzeit, falls im Text genannt, im Format HH:MM, sonst leer.
        - wochentag: der Wochentag, falls er im Text ausdrücklich beim Termin steht, sonst leer.

        Wichtig, wenn das Abgabedatum NUR relativ genannt wird (z.B. "Abgabe: Nächsten Freitag", \
        "Abgabe: Freitag, 1600", "Abgabe bis übermorgen" oder englisch "due next Friday", \
        "due Friday at 4pm"): Leite es vom Erscheinungsdatum des \
        Blattes ab, das im Kopfbereich steht (so etwas wie "Freiburg, 8. Mai 2026"). Der genannte \
        Wochentag ist dann der ERSTE passende Wochentag NACH diesem Erscheinungsdatum. Und wenn \
        ein Jahr im Blattkopf steht, verwende dieses Jahr (das Blatt ist aktuell, kein 2024/2025).

        Bevorzuge im Zweifel: Wenn der Text wie eine Abgabe-Frist aussieht (z.B. "Abgabe bis", \
        "bis zum", "Deadline", ein Wochentag mit Datum, oder eine Tagesangabe mit Uhrzeit), \
        dann extrahiere das Datum LIEBER, auch wenn du unsicher bist. Eine bloße Jahreszahl wie \
        "2026" auf einem Titelblatt ist aber kein Abgabedatum.

        Text:
        \(text)
        """
    }

    /// Liefert einen begrenzten Textausschnitt für die KI: der Anfang und das
    /// Ende des Blattes, getrennt durch [...]. So deckt er beide typischen
    /// Positionen ab: Termine stehen bei den meisten Vorlesungen im Kopfbereich,
    /// bei "Technische Informatik" (Rechnerarchitektur) aber ausdrücklich am Ende
    /// des Blattes. Der Radius ist großzügig (1800), weil lange Instituts-Header
    /// (Uni, Professur, Betreuer, Semesterhinweise) sonst den Frist-Satz aus dem
    /// Fenster schieben; das Modell verarbeitet diese Größe ohne Latenzverlust.
    static func fokussiere(_ text: String, radius: Int = 1800) -> String {
        let np = text as NSString
        let länge = np.length
        guard länge > 0 else { return "" }
        if länge <= 2 * radius {
            return text
        }
        let kopf = np.substring(with: NSRange(location: 0, length: radius))
        let ende = np.substring(with: NSRange(location: länge - radius, length: radius))
        return kopf + "\n[... Teil des Blattes weggelassen, da für den Abgabetermin irrelevant ...]\n" + ende
    }

    /// "TT.MM.JJJJ" (oder TT.MM.JJ) → DateComponents.
    private static func parseDatum(_ s: String) -> DateComponents? {
        let ns = s as NSString
        let re = #"^\s*(\d{1,2})[.\-/](\d{1,2})[.\-/](\d{2,4})\s*$"#
        guard let rx = try? NSRegularExpression(pattern: re),
              let m = rx.firstMatch(in: s, range: NSRange(location: 0, length: ns.length)) else { return nil }
        guard let tag = Int(ns.substring(with: m.range(at: 1))),
              let monat = Int(ns.substring(with: m.range(at: 2))) else { return nil }
        var jahr = Int(ns.substring(with: m.range(at: 3))) ?? 0
        if jahr < 100 { jahr += 2000 }
        guard (1...31).contains(tag), (1...12).contains(monat), (2000...2100).contains(jahr) else { return nil }
        var dc = DateComponents()
        dc.calendar = Calendar.autoupdatingCurrent
        dc.day = tag
        dc.month = monat
        dc.year = jahr
        return dc.isValidDate ? dc : nil
    }

    /// "HH:MM" → Stunde/Minute.
    private static func parseUhrzeit(_ s: String) -> (hour: Int, minute: Int)? {
        let ns = s as NSString
        let re = #"^\s*(\d{1,2})[:.](\d{2})\s*$"#
        guard let rx = try? NSRegularExpression(pattern: re),
              let m = rx.firstMatch(in: s, range: NSRange(location: 0, length: ns.length)) else { return nil }
        guard let h = Int(ns.substring(with: m.range(at: 1))),
              let mi = Int(ns.substring(with: m.range(at: 2))) else { return nil }
        guard (0...23).contains(h), (0...59).contains(mi) else { return nil }
        return (h, mi)
    }
}
#endif
