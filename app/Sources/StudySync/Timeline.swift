import Foundation
import SwiftUI

/// Eine Datei im Semester-Verlauf: einsortiert in eine der drei Kategorien.
struct TimelineDatei: Identifiable {
    let id: URL
    let name: String
    let url: URL
    let kategorie: TimelineKategorie
    /// Erstellungszeit der Datei auf der Platte (= Downloadzeit).
    let datum: Date
    /// true = neben der Datei existiert ein .v<N>-Backup (Silent Update).
    let aktualisiert: Bool
}

/// Eine Woche im Semester-Verlauf (ISO-Kalenderwoche).
struct TimelineWoche: Identifiable {
    /// Stabiler Bezeichner: ISO-Jahr * 100 + Kalenderwoche (z. B. 202541).
    let id: Int
    /// Montag dieser Woche (Anzeige-Datum, chronologische Sortierung).
    let montag: Date

    var uebungen: [TimelineDatei] = []
    var folien: [TimelineDatei] = []
    var sonstiges: [TimelineDatei] = []

    var wochenNummer: Int { id % 100 }
    var istLeer: Bool { uebungen.isEmpty && folien.isEmpty && sonstiges.isEmpty }
    var hatUpdate: Bool { (uebungen + folien + sonstiges).contains { $0.aktualisiert } }

    func dateien(_ kategorie: TimelineKategorie) -> [TimelineDatei] {
        switch kategorie {
        case .uebung: return uebungen
        case .folie: return folien
        case .sonstiges: return sonstiges
        }
    }
}

/// Kategorien im Fach-Zielordner, wie der Python-Core sie anlegt.
enum TimelineKategorie {
    case uebung, folie, sonstiges

    var ordnerName: String {
        switch self {
        case .uebung: return "Uebungen"
        case .folie: return "Folien"
        case .sonstiges: return "Sonstiges"
        }
    }

    var titel: String {
        switch self {
        case .uebung: return "Übungen"
        case .folie: return "Folien"
        case .sonstiges: return "Sonstiges"
        }
    }
}

/// Baut aus dem Fach-Zielordner die Wochen-Struktur der Semester-Historie.
enum TimelineScanner {
    /// Scannt den Zielordner eines Faches und gruppiert alle einsortierten
    /// Dateien nach ISO-Kalenderwochen ihrer Erstellungszeit. Lücken zwischen
    /// Wochen mit Dateien werden als leere Wochen aufgefüllt; die aktuelle
    /// (noch laufende) Woche zählt nie als leer.
    static func scan(fach: Fach, engine: EngineClient) -> [TimelineWoche] {
        let root = fachOrdner(fach: fach, engine: engine)
        let kategorien: [TimelineKategorie] = [.uebung, .folie, .sonstiges]

        var dateien: [TimelineDatei] = []
        for kategorie in kategorien {
            let ordner = root.appendingPathComponent(ordnerName(fach, kategorie))
            dateien += scanneOrdner(ordner, kategorie: kategorie)
        }

        let kalender = Calendar(identifier: .iso8601)
        var buckete: [Int: (montag: Date, dateien: [TimelineDatei])] = [:]
        for datei in dateien {
            let id = wochenId(datei.datum, kalender: kalender)
            var eintrag = buckete[id] ?? (montag: montagVon(datei.datum, kalender: kalender), dateien: [])
            eintrag.dateien.append(datei)
            buckete[id] = eintrag
        }

        var wochen = buckete.keys.compactMap { id -> TimelineWoche? in
            guard let eintrag = buckete[id] else { return nil }
            var woche = TimelineWoche(id: id, montag: eintrag.montag)
            for datei in eintrag.dateien.sorted(by: { $0.datum < $1.datum || ($0.datum == $1.datum && $0.name < $1.name) }) {
                switch datei.kategorie {
                case .uebung: woche.uebungen.append(datei)
                case .folie: woche.folien.append(datei)
                case .sonstiges: woche.sonstiges.append(datei)
                }
            }
            return woche
        }

        // Lücken zwischen ältester und neuester Woche mit leeren Wochen füllen.
        guard let erste = wochen.min(by: { $0.id < $1.id }),
              let letzte = wochen.max(by: { $0.id < $1.id }) else { return [] }
        var cursor = erste.montag
        let letzterMontag = letzte.montag
        while cursor <= letzterMontag {
            let id = wochenId(cursor, kalender: kalender)
            if !buckete.keys.contains(id) {
                wochen.append(TimelineWoche(id: id, montag: cursor))
            }
            cursor = kalender.date(byAdding: DateComponents(day: 7), to: cursor) ?? cursor
        }
        wochen.sort { $0.id < $1.id }
        return wochen
    }

    // MARK: - Interne Helfer

    private static func fachOrdner(fach: Fach, engine: EngineClient) -> URL {
        if let pfad = fach.pfad, !pfad.isEmpty {
            return URL(fileURLWithPath: pfad)
        }
        let base: URL
        if let cfg = try? engine.loadConfig() {
            base = URL(fileURLWithPath: cfg.download_dir)
        } else {
            base = engine.projectDir.appendingPathComponent("downloads")
        }
        return base.appendingPathComponent(timelineNameSafe(fach.name))
    }

    /// Ordner-Name der Kategorie – respektiert die Fach-Überschreibungen
    /// (fach.ziel), analog zum Python-Core (organize.build_kind).
    private static func ordnerName(_ fach: Fach, _ kategorie: TimelineKategorie) -> String {
        switch kategorie {
        case .uebung: return fach.ziel["uebung"] ?? "Uebungen"
        case .folie: return fach.ziel["folie"] ?? "Folien"
        case .sonstiges: return "Sonstiges"
        }
    }

    private static func timelineNameSafe(_ name: String) -> String {
        var s = name
        for ch in "\\/:*?\"<>|" {
            s = s.replacingOccurrences(of: String(ch), with: "_")
        }
        let t = s.trimmingCharacters(in: .whitespacesAndNewlines)
        return t.isEmpty ? "kurs" : t
    }

    /// Liefert die einsortierten Dateien eines Kategorie-Ordners (rekursiv,
    /// z. B. Uebungen/Woche 01/…). .v<N>-Backups werden herausgefiltert; ihre
    /// Existenz markiert die aktuelle Datei als „aktualisiert“.
    private static func scanneOrdner(_ ordner: URL, kategorie: TimelineKategorie) -> [TimelineDatei] {
        let fm = FileManager.default
        var isDir: ObjCBool = false
        guard fm.fileExists(atPath: ordner.path, isDirectory: &isDir), isDir.boolValue else { return [] }

        var gefunden: [URL] = []
        var originalenMitBackup: Set<String> = []
        guard let enumerator = fm.enumerator(
            at: ordner,
            includingPropertiesForKeys: [.isRegularFileKey],
            options: [.skipsHiddenFiles, .skipsPackageDescendants]
        ) else { return [] }
        for case let url as URL in enumerator {
            guard (try? url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true else { continue }
            let name = url.lastPathComponent
            if istBackupDatei(name) {
                if let original = originalName(name) {
                    originalenMitBackup.insert(original)
                }
                continue
            }
            if name.hasSuffix(".part") { continue } // abgebrochene Downloads
            gefunden.append(url)
        }

        return gefunden.compactMap { url in
            let name = url.lastPathComponent
            guard !name.isEmpty, name != ".DS_Store" else { return nil }
            return TimelineDatei(
                id: url,
                name: name,
                url: url,
                kategorie: kategorie,
                datum: dateiDatum(url),
                aktualisiert: originalenMitBackup.contains(name)
            )
        }
    }

    /// z. B. "Blatt.pdf.v1.pdf" → Backup-Datei des Silent Updates.
    private static func istBackupDatei(_ name: String) -> Bool {
        name.range(of: #"\.v\d+\.[^.]+$"#, options: .regularExpression) != nil
    }

    /// "Blatt.pdf.v1.pdf" → "Blatt.pdf" (Name der aktuellen Original-Datei).
    private static func originalName(_ name: String) -> String? {
        guard let treffer = name.range(of: #"\.v\d+\.[^.]+$"#, options: .regularExpression) else { return nil }
        return String(name[..<treffer.lowerBound])
    }

    private static func dateiDatum(_ url: URL) -> Date {
        let schluessel: Set<URLResourceKey> = [.creationDateKey, .contentModificationDateKey]
        if let werte = try? url.resourceValues(forKeys: schluessel) {
            if let erstellung = werte.creationDate { return erstellung }
            if let aenderung = werte.contentModificationDate { return aenderung }
        }
        var isDir: ObjCBool = false
        if FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir),
           let attrs = try? FileManager.default.attributesOfItem(atPath: url.path),
           let mtime = attrs[.modificationDate] as? Date {
            return mtime
        }
        return .distantPast
    }

    private static func wochenId(_ datum: Date, kalender: Calendar) -> Int {
        let c = kalender.dateComponents([.yearForWeekOfYear, .weekOfYear], from: datum)
        return (c.yearForWeekOfYear ?? 0) * 100 + (c.weekOfYear ?? 0)
    }

    private static func montagVon(_ datum: Date, kalender: Calendar) -> Date {
        kalender.dateInterval(of: .weekOfYear, for: datum)?.start ?? datum
    }
}

// MARK: - Views

/// Ausklappbarer Abschnitt „Semester-Historie“ (in der Fachansicht ganz unten).
struct TimelinePanel: View {
    let wochen: [TimelineWoche]
    @State private var aufgeklappt = false

    var body: some View {
        DisclosureGroup(isExpanded: $aufgeklappt) {
            TimelineBaum(wochen: wochen)
        } label: {
            Label("Wochenübersicht", systemImage: "clock.arrow.circlepath")
                .font(.subheadline)
        }
    }
}

/// Wurzel-Knoten + drei Spalten, darunter eine Zeile pro Kalenderwoche.
struct TimelineBaum: View {
    let wochen: [TimelineWoche]

    var body: some View {
        VStack(alignment: .leading, spacing: 0) { // Spacing 0 ist wichtig für durchgehende Linien!

            // Spalten-Kopfzeile
            HStack(spacing: 0) {
                Spacer().frame(width: 90) // Platz für das Datum auf der linken Seite
                TimelineKopf(kategorie: .uebung).frame(maxWidth: .infinity)
                TimelineKopf(kategorie: .folie).frame(maxWidth: .infinity)
                TimelineKopf(kategorie: .sonstiges).frame(maxWidth: .infinity)
            }
            .padding(.bottom, 8)

            // Startpunkte der Linien
            if !wochen.isEmpty {
                HStack(spacing: 0) {
                    Spacer().frame(width: 90)
                    Circle().fill(Color.secondary.opacity(0.4)).frame(width: 6, height: 6).frame(maxWidth: .infinity)
                    Circle().fill(Color.secondary.opacity(0.4)).frame(width: 6, height: 6).frame(maxWidth: .infinity)
                    Circle().fill(Color.secondary.opacity(0.4)).frame(width: 6, height: 6).frame(maxWidth: .infinity)
                }
            }

            if wochen.isEmpty {
                Text("Noch keine heruntergeladenen Dateien.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .padding(.vertical, 16)
            } else {
                ForEach(wochen) { woche in
                    TimelineZeile(woche: woche)
                }
                // Abschluss der Linien am Ende
                HStack(spacing: 0) {
                    Spacer().frame(width: 90)
                    Rectangle().fill(Color.clear).frame(width: 2, height: 10).frame(maxWidth: .infinity)
                }
            }
        }
        .padding(.top, 6)
        .padding(.bottom, 8)
    }
}

/// Kleine Spalten-Überschrift (Übungen / Folien / Sonstiges).
private struct TimelineKopf: View {
    let kategorie: TimelineKategorie

    var body: some View {
        Text(kategorie.titel)
            .font(.caption2.weight(.semibold))
            .foregroundStyle(.secondary)
            .help(kategorie.ordnerName + "/")
    }
}

/// Eine Wochen-Zeile: Datum links + drei Spalten-Knoten für die Fächer.
private struct TimelineZeile: View {
    let woche: TimelineWoche
    @State private var isHovered = false

    var body: some View {
        HStack(spacing: 0) {
            // Datum Spalte
            Text(wocheDatumText)
                .font(.caption2)
                .foregroundStyle(woche.istLeer ? Color.secondary.opacity(0.4) : Color.secondary)
                .frame(width: 80, alignment: .trailing)
                .padding(.trailing, 10)

            // Timeline Spalten
            TimelineKnoten(dateien: woche.uebungen, farbe: .green, leer: woche.istLeer)
                .frame(maxWidth: .infinity)
            TimelineKnoten(dateien: woche.folien, farbe: .blue, leer: woche.istLeer)
                .frame(maxWidth: .infinity)
            TimelineKnoten(dateien: woche.sonstiges, farbe: .indigo, leer: woche.istLeer)
                .frame(maxWidth: .infinity)
        }
        .frame(height: 44) // Feste Höhe sorgt für extrem stabile vertikale Linien
        .onHover { hover in
            isHovered = hover
        }
        // Z-Index erhöhen, wenn die Zeile gehovert wird, damit die Karten-Popups nicht abgeschnitten werden
        .zIndex(isHovered ? 100 : 0)
    }

    private var wocheDatumText: String {
        "KW \(woche.wochenNummer) · \(TimelineFormat.montagKurz(woche.montag))"
    }
}

/// Ein Knoten einer Spalte: durchgehende Linie + Punkt; zeigt bei Hover aufgefächerte Karten.
private struct TimelineKnoten: View {
    let dateien: [TimelineDatei]
    let farbe: Color
    let leer: Bool

    @State private var isHovered = false

    private var hatUpdate: Bool { dateien.contains { $0.aktualisiert } }

    var body: some View {
        ZStack {
            // Die durchgehende vertikale Linie
            Rectangle()
                .fill(Color.secondary.opacity(leer ? 0.15 : 0.3))
                .frame(width: 2)
                .frame(maxHeight: .infinity)

            if dateien.isEmpty {
                // Leerer Platzhalter (kleiner unscheinbarer Ring)
                Circle()
                    .stroke(Color.secondary.opacity(0.3), lineWidth: 1.5)
                    .frame(width: 6, height: 6)
            } else {
                // Punkt mit Inhalt
                Circle()
                    .fill(hatUpdate ? Color.orange : farbe)
                    .frame(width: 10, height: 10)
                    .overlay {
                        if hatUpdate {
                            Image(systemName: "arrow.triangle.2.circlepath")
                                .font(.system(size: 7, weight: .bold))
                                .foregroundStyle(.white)
                                .offset(x: -4, y: -4)
                        }
                    }

                // Aufgefächerte Karten bei Hover
                if isHovered {
                    KartenFaecher(dateien: dateien, farbe: farbe)
                        .offset(y: -50) // Leicht nach oben verschieben
                        .zIndex(100)
                }
            }
        }
        .contentShape(Rectangle()) // Damit die gesamte Zelle (nicht nur der Punkt) auf Hover reagiert
        .onHover { hover in
            if !dateien.isEmpty {
                withAnimation(.interpolatingSpring(stiffness: 300, damping: 20)) {
                    isHovered = hover
                }
            }
        }
    }
}

/// Stellt die Dateien als interaktives Kartendeck dar.
private struct KartenFaecher: View {
    let dateien: [TimelineDatei]
    let farbe: Color

    @State private var hoveredID: URL? = nil

    var body: some View {
        ZStack {
            ForEach(Array(dateien.enumerated()), id: \.element.id) { index, datei in
                let isFocused = hoveredID == datei.id
                let count = dateien.count

                // Winkel und Versatz berechnen (Fächer-Logik)
                let angle = count > 1 ? Double(index) * (50.0 / Double(count - 1)) - 25.0 : 0
                let xOffset = count > 1 ? CGFloat(index) * (80.0 / CGFloat(count - 1)) - 40.0 : 0
                let yOffset = isFocused ? -20.0 : (abs(Double(index) - Double(count-1)/2.0) * 3.0)

                TimelineDateiKarte(datei: datei, farbe: farbe, isFocused: isFocused)
                    .rotationEffect(.degrees(isFocused ? 0 : angle))
                    .offset(x: xOffset, y: yOffset)
                    // Fokussierte Karte ganz nach vorne bringen
                    .zIndex(isFocused ? 100 : Double(index))
                    .onHover { hover in
                        withAnimation(.spring(response: 0.25, dampingFraction: 0.6)) {
                            if hover {
                                hoveredID = datei.id
                            } else if hoveredID == datei.id {
                                hoveredID = nil
                            }
                        }
                    }
            }
        }
        // Hit-Testing Puffer, damit das Deck flüssig offen bleibt, wenn die Maus wandert
        .padding(20)
    }
}

/// Eine einzelne Datei-Karte im Fächer.
private struct TimelineDateiKarte: View {
    let datei: TimelineDatei
    let farbe: Color
    let isFocused: Bool

    var body: some View {
        VStack(spacing: 8) {
            Image(systemName: datei.name.lowercased().hasSuffix(".pdf") ? "doc.richtext.fill" : "doc.fill")
                .resizable()
                .scaledToFit()
                .frame(width: 32, height: 32)
                .foregroundStyle(farbe.gradient)

            Text(datei.name)
                .font(.caption2)
                .lineLimit(3)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 80)
        }
        .padding(10)
        .frame(width: 100, height: 120)
        .background(
            RoundedRectangle(cornerRadius: 12)
                .fill(Color(nsColor: .windowBackgroundColor))
                // Schatten verstärken, wenn fokussiert
                .shadow(color: .black.opacity(isFocused ? 0.35 : 0.15),
                        radius: isFocused ? 12 : 5,
                        x: 0, y: isFocused ? 6 : 2)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 12)
                .stroke(Color.secondary.opacity(0.2), lineWidth: 1)
        )
        // Karte vergrößern, wenn fokussiert
        .scaleEffect(isFocused ? 1.15 : 1.0)
        // Klick: In Standard-App öffnen
        .onTapGesture {
            NSWorkspace.shared.open(datei.url)
        }
        // Rechtsklick: Kontextmenü mit Finder-Shortcut
        .contextMenu {
            Button("Im Finder zeigen") {
                NSWorkspace.shared.activateFileViewerSelecting([datei.url])
            }
        }
    }
}

/// Kleine Datums-Formatierung (z. B. „07.10.“) für die Wochen-Labels.
enum TimelineFormat {
    private static let montagFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "de_DE")
        f.dateFormat = "EE d.M."
        return f
    }()

    static func montagKurz(_ datum: Date) -> String {
        montagFormatter.string(from: datum)
    }
}