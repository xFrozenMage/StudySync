import Foundation

/// Zustand des Syncs für die Anzeige an der Notch.
///
/// Läuft ein Sync, sind `.laeuft` und `.wartet` nur während des Laufs aktiv.
/// Ein Fehlschlag erscheint kurz mit seinem Hinweis an der Notch und
/// verschwindet danach wieder; das rote X der Menüleiste bleibt davon
/// unberührt bis zum nächsten erfolgreichen Sync.
enum SyncZustand: Equatable {
    case bereit
    case laeuft
    /// Der Sync pausiert und wird nach dem Aufwachen bzw. Netzwerk fortgesetzt.
    case wartet
    case fehlgeschlagen(fachName: String, grund: String, hinweis: String?)
}

/// Was ein erfolgreicher Sync an neuen bzw. aktualisierten Dateien gebracht hat.
///
/// Ersetzt die früheren macOS-Benachrichtigungen „Sync abgeschlossen“ und
/// „Blatt aktualisiert“: Die Insel zeigt die Zusammenfassung kurz an, beim
/// Überfahren erscheinen die Namen.
struct SyncDateiMeldung: Equatable {
    let fachName: String
    let neueDateien: [String]
    let aktualisierteDateien: [String]
    let zeitpunkt: Date

    init(fachName: String, neueDateien: [String], aktualisierteDateien: [String],
         zeitpunkt: Date = Date()) {
        self.fachName = fachName
        self.neueDateien = Self.bereinige(neueDateien)
        self.aktualisierteDateien = Self.bereinige(aktualisierteDateien)
        self.zeitpunkt = zeitpunkt
    }

    var istLeer: Bool { neueDateien.isEmpty && aktualisierteDateien.isEmpty }

    /// Kurzer Titel für Titelzeile und Notch-Pille.
    var titel: String {
        var teile: [String] = []
        if !neueDateien.isEmpty {
            teile.append(neueDateien.count == 1 ? "1 neue Datei" : "\(neueDateien.count) neue Dateien")
        }
        if !aktualisierteDateien.isEmpty {
            teile.append(aktualisierteDateien.count == 1
                         ? "1 Blatt aktualisiert"
                         : "\(aktualisierteDateien.count) Blätter aktualisiert")
        }
        return teile.joined(separator: " · ")
    }

    /// Tooltip: Fach, Titel und die Namen (höchstens zwei je Art).
    var beschreibung: String {
        var teile = ["\(titel) · \(fachName)"]
        if !neueDateien.isEmpty {
            teile.append("Neu: \(Self.namenListe(neueDateien))")
        }
        if !aktualisierteDateien.isEmpty {
            teile.append("Aktualisiert: \(Self.namenListe(aktualisierteDateien))")
        }
        return teile.joined(separator: " · ")
    }

    private static func namenListe(_ namen: [String], maximum: Int = 2) -> String {
        let gezeigt = namen.prefix(maximum).joined(separator: ", ")
        let rest = namen.count - min(namen.count, maximum)
        return rest > 0 ? "\(gezeigt) (+\(rest) weitere)" : gezeigt
    }

    /// Anzeigenamen ohne Ordnerpfad und ohne Dubletten.
    private static func bereinige(_ roh: [String]) -> [String] {
        var gesehen = Set<String>()
        var liste: [String] = []
        for eintrag in roh {
            let name = (eintrag as NSString).lastPathComponent
                .trimmingCharacters(in: .whitespaces)
            guard !name.isEmpty, gesehen.insert(name).inserted else { continue }
            liste.append(name)
        }
        return liste
    }
}
