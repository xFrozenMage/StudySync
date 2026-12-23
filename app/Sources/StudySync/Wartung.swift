import Foundation

/// Ein laufendes Wartungsfenster einer Quelle, gelesen aus `.wartung.json`.
///
/// Die Python-Engine schreibt die Datei, sobald sie eine Wartungs- oder
/// Verfügbarkeitsseite erkennt (z. B. das ILIAS-Sicherheitsupdate). App und
/// `autosync.py` teilen sich dieselbe Datei, damit während der Wartung weder
/// der 30-s-Timer noch ein manueller Klick gegen die Seite läuft.
struct Wartungsfenster: Identifiable, Equatable {
    let host: String
    let bis: Date
    let erkannt: Date
    let grund: String
    let text: String

    var id: String { host }

    /// Lesbarer Name der Quelle, sonst der Host.
    var label: String { Wartung.label(fuerHost: host) }

    /// Endzeit für die Anzeige („15:02 Uhr“ bzw. „22.12. 01:02 Uhr“).
    func bisText(jetzt: Date = Date()) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "de_DE")
        if Calendar.current.isDate(bis, inSameDayAs: jetzt) {
            f.dateFormat = "HH:mm"
            return "\(f.string(from: bis)) Uhr"
        }
        f.dateFormat = "dd.MM. HH:mm"
        return "\(f.string(from: bis)) Uhr"
    }
}

enum Wartung {
    /// Bekannte Quellennamen für die Anzeige; unbekannte Hosts bleiben lesbar.
    static func label(fuerHost host: String) -> String {
        switch host.lowercased() {
        case "ilias.uni-freiburg.de":
            return "ILIAS"
        case "daphne.tf.uni-freiburg.de":
            return "DaphneTF"
        default:
            return host
        }
    }

    /// Das laufende Wartungsfenster für einen Host, falls eines existiert.
    static func fenster(fuerHost host: String?, in fenster: [Wartungsfenster]) -> Wartungsfenster? {
        guard let host = host?.lowercased(), !host.isEmpty else { return nil }
        return fenster.first { $0.host.lowercased() == host }
    }

    /// Extrahiert die lesbare `[wartung]`-Zeile aus der Engine-Ausgabe.
    ///
    /// Die Zeile entstand in `iliascore.wartung.Wartungsbefund.meldung` und
    /// nennt Grund und voraussichtliches Ende. Sie ist für den Nutzer gedacht –
    /// anders als der Playwright-Traceback, den `EngineError.nonZero` sonst
    /// durchreicht.
    static func meldungAusAusgabe(_ ausgabe: String) -> String? {
        for roheZeile in ausgabe.split(whereSeparator: \.isNewline) {
            let zeile = roheZeile.trimmingCharacters(in: .whitespaces)
            guard zeile.hasPrefix("[wartung]") else { continue }
            let text = String(zeile.dropFirst("[wartung]".count))
                .trimmingCharacters(in: .whitespaces)
            if !text.isEmpty { return text }
        }
        return nil
    }
}

/// Liest `.wartung.json` aus dem Projektordner.
enum WartungStore {
    private static let dateiname = ".wartung.json"

    static func url(projektDir: URL) -> URL {
        projektDir.appendingPathComponent(dateiname)
    }

    /// Liefert alle noch laufenden Wartungsfenster, nach Host indiziert.
    ///
    /// Fehlt die Datei, ist sie beschädigt oder enthält sie nur abgelaufene
    /// Einträge, ist das Ergebnis leer – Wartung ist eine Optimierung und darf
    /// die App nie blockieren.
    static func lese(projektDir: URL, jetzt: Date = Date()) -> [String: Wartungsfenster] {
        guard let daten = try? Data(contentsOf: url(projektDir: projektDir)),
              let obj = try? JSONSerialization.jsonObject(with: daten) as? [String: Any],
              let hosts = obj["hosts"] as? [String: Any] else {
            return [:]
        }
        var ergebnis: [String: Wartungsfenster] = [:]
        for (host, roh) in hosts {
            guard let eintrag = roh as? [String: Any],
                  let bisRoh = eintrag["bis"] as? String,
                  let bis = datumAusISO(bisRoh) else { continue }
            // Abgelaufene Fenster zählen nicht mehr: Der nächste fällige Sync
            // soll dann sofort wieder starten dürfen.
            guard bis > jetzt else { continue }
            let erkannt = (eintrag["erkannt"] as? String).flatMap(datumAusISO) ?? jetzt
            let grund = (eintrag["grund"] as? String) ?? "Wartungsarbeiten"
            let text = (eintrag["text"] as? String) ?? ""
            let schluessel = host.lowercased()
            ergebnis[schluessel] = Wartungsfenster(
                host: schluessel, bis: bis, erkannt: erkannt,
                grund: grund, text: text)
        }
        return ergebnis
    }

    /// Liest ein ISO-8601-Datum mit Offset („2026-12-21T15:02:00+01:00“),
    /// wie Python es schreibt. Sekundenbruchteile und „Z“ sind erlaubt.
    static func datumAusISO(_ roh: String) -> Date? {
        let text = roh.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return nil }
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        if let d = formatter.date(from: text) { return d }
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let d = formatter.date(from: text) { return d }
        return nil
    }
}
