import AppKit
import Combine
import Foundation
import PDFKit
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

/// Gemeinsamer Zustand der Knoten: Pin + Hover je Tag (Spalten-Woche).
/// Liegt auf TimelineBaum-Ebene, damit die Karten vom Knoten entkoppelt als
/// frei schwebendes Overlay gezeichnet werden können (kein Clipping, kein
/// Layout-Einfluss) und das Deck beim Hovern über die Karten offen bleibt.
final class TimelineDeckZustand: ObservableObject {
    struct Knoten {
        var pin = false
        var hover = false
    }

    @Published private(set) var knoten: [Int: Knoten] = [:]
    private var ausblendTimer: Timer?

    func istOffen(_ id: Int) -> Bool {
        guard let k = knoten[id] else { return false }
        return k.pin || k.hover
    }

    func istHover(_ id: Int) -> Bool {
        knoten[id]?.hover ?? false
    }

    func setzePin(_ wert: Bool, id: Int) {
        var k = knoten[id] ?? Knoten()
        k.pin = wert
        knoten[id] = k
    }

    /// Hover mit kurzem Delay ausblenden (0,15 s), damit der Übergang
    /// Knoten ↔ Deck beim Maus-Verlassen nicht flackert.
    func setzeHover(_ wert: Bool, id: Int) {
        if wert {
            ausblendTimer?.invalidate()
            var k = knoten[id] ?? Knoten()
            k.hover = true
            knoten[id] = k
        } else {
            planeAusblendung(id: id)
        }
    }

    private func planeAusblendung(id: Int) {
        ausblendTimer?.invalidate()
        ausblendTimer = Timer.scheduledTimer(withTimeInterval: 0.15, repeats: false) { [weak self] _ in
            Task { @MainActor in
                var k = self?.knoten[id] ?? Knoten()
                k.hover = false
                self?.knoten[id] = k
            }
        }
    }
}

/// Ein Knoten meldet seine Bildschirmposition + Offen-Status an das Panel,
/// damit dort die Karten exakt darüber positioniert werden können.
private struct TimelineDeckAnker: Identifiable, Equatable {
    let id: Int
    let offen: Bool
    let bounds: Anchor<CGRect>
}

private struct TimelineDeckAnkerKey: PreferenceKey {
    static var defaultValue: [TimelineDeckAnker] = []
    static func reduce(value: inout [TimelineDeckAnker], nextValue: () -> [TimelineDeckAnker]) {
        value.append(contentsOf: nextValue())
    }
}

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
/// Die Karten-Deck übernehmen die Knoten NICHT selbst – offene Decks werden
/// hier in einem Overlay exakt über dem Knoten positioniert. Dadurch schwebt
/// das Deck über allen Zeilen und wird von keiner Zelle/Zeile beschnitten.
struct TimelineBaum: View {
    let wochen: [TimelineWoche]
    @StateObject private var zustand = TimelineDeckZustand()

    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .topLeading) {
                inhalt
            }
            .overlayPreferenceValue(TimelineDeckAnkerKey.self) { anker in
                ForEach(anker) { a in
                    if a.offen {
                        let rect = geo[a.bounds]
                        // Die Karten liegen als Schwebe-Overlay auf Panel-Ebene:
                        // Zentriert auf dem Knoten-Mittelpunkt zeichnet das Deck die
                        // Karten (per internem Offset) genau darüber – ohne dass eine
                        // Zeile/Zelle das Deck beschneiden oder Layout-Positionen verändern könnte.
                        KartenDeck(
                            dateien: dateien(fuer: a.id),
                            externHover: { an in zustand.setzeHover(an, id: a.id) }
                        )
                        .position(x: rect.midX, y: rect.midY)
                        .zIndex(100)
                    }
                }
            }
        }
        .frame(minHeight: 40)
    }

    private var inhalt: some View {
        VStack(alignment: .leading, spacing: 0) {
            // Wurzel-Knoten (reine Optik, macht nichts)
            Circle()
                .fill(Color.secondary.opacity(0.7))
                .frame(width: 9, height: 9)
                .frame(maxWidth: .infinity)
                .help("Semester-Start")
                .padding(.top, 2)

            // Verbindungs-Leitungen von der Wurzel zu den drei Spalten
            HStack(spacing: 0) {
                ForEach(0..<3, id: \.self) { _ in
                    Rectangle()
                        .fill(Color.secondary.opacity(0.3))
                        .frame(width: 2)
                        .frame(maxWidth: .infinity)
                }
            }
            .frame(height: 18)

            // Spalten-Kopfzeile
            HStack(spacing: 0) {
                TimelineKopf(kategorie: .uebung)
                    .frame(maxWidth: .infinity)
                TimelineKopf(kategorie: .folie)
                    .frame(maxWidth: .infinity)
                TimelineKopf(kategorie: .sonstiges)
                    .frame(maxWidth: .infinity)
            }
            .padding(.bottom, 6)

            if wochen.isEmpty {
                Text("Noch keine heruntergeladenen Dateien.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .padding(.vertical, 8)
            } else {
                ForEach(wochen) { woche in
                    TimelineZeile(woche: woche, zustand: zustand)
                }
            }
        }
        .padding(.top, 6)
        .padding(.bottom, 8)
    }

    /// Knoten-ID → Dateien der Kategorie (id = woche.id * 10 + Spalte).
    private func dateien(fuer id: Int) -> [TimelineDatei] {
        let wocheId = id / 10
        let spalte = id % 10
        guard let woche = wochen.first(where: { $0.id == wocheId }) else { return [] }
        switch spalte {
        case 0: return woche.uebungen
        case 1: return woche.folien
        default: return woche.sonstiges
        }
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

/// Eine Wochen-Zeile: drei Spalten-Knoten + kleines Wochen-Datum darunter.
private struct TimelineZeile: View {
    let woche: TimelineWoche
    @ObservedObject var zustand: TimelineDeckZustand

    var body: some View {
        VStack(spacing: 2) {
            HStack(spacing: 0) {
                TimelineKnoten(id: woche.id * 10, dateien: woche.uebungen, farbe: .green, leer: woche.istLeer, zustand: zustand)
                    .frame(maxWidth: .infinity)
                TimelineKnoten(id: woche.id * 10 + 1, dateien: woche.folien, farbe: .blue, leer: woche.istLeer, zustand: zustand)
                    .frame(maxWidth: .infinity)
                TimelineKnoten(id: woche.id * 10 + 2, dateien: woche.sonstiges, farbe: .indigo, leer: woche.istLeer, zustand: zustand)
                    .frame(maxWidth: .infinity)
            }

            Text(wocheDatumText)
                .font(.caption2)
                .foregroundStyle(woche.istLeer ? Color.secondary.opacity(0.6) : Color.secondary)
        }
        .frame(height: 46)
    }

    private var wocheDatumText: String {
        "KW \(woche.wochenNummer) · \(TimelineFormat.montagKurz(woche.montag))"
    }
}

/// Ein Knoten einer Spalte: durchgehende Linie + Punkt. Bei Dateien meldet er
/// seine Position ans Panel (Preference), dort wird das Karten-Deck gezeichnet.
/// Ein Linksklick pinnt das Deck an; ein Update (Silent Update) färbt den
/// Knoten orange und versieht ihn mit einem kleinen Icon.
private struct TimelineKnoten: View {
    let id: Int
    let dateien: [TimelineDatei]
    let farbe: Color
    let leer: Bool
    @ObservedObject var zustand: TimelineDeckZustand

    private var hatUpdate: Bool { dateien.contains { $0.aktualisiert } }
    private var deckOffen: Bool { !dateien.isEmpty && zustand.istOffen(id) }
    private var isHovering: Bool { zustand.istHover(id) }

    var body: some View {
        knotenGrafig
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .contentShape(Rectangle())
            .onTapGesture {
                guard !dateien.isEmpty else { return }
                withAnimation(.spring(response: 0.3, dampingFraction: 0.7)) {
                    zustand.setzePin(
                        !(zustand.knoten[id]?.pin == true),
                        id: id
                    )
                }
            }
            .onHover { an in zustand.setzeHover(an, id: id) }
            .frame(height: 40)
            .anchorPreference(key: TimelineDeckAnkerKey.self, value: .bounds) { bounds in
                [TimelineDeckAnker(id: id, offen: deckOffen, bounds: bounds)]
            }
            .help(leer ? "In dieser Woche nichts hochgeladen" : "")
    }

    @ViewBuilder
    private var knotenGrafig: some View {
        ZStack {
            Rectangle()
                .fill(Color.secondary.opacity(leer ? 0.18 : 0.3))
                .frame(width: 2)

            if dateien.isEmpty {
                KreisHohl(scaled: isHovering)
            } else {
                ZStack {
                    Circle()
                        .fill(hatUpdate ? Color.orange : farbe)
                        .frame(width: 10, height: 10)
                    if hatUpdate {
                        Image(systemName: "arrow.triangle.2.circlepath")
                            .font(.system(size: 7, weight: .bold))
                            .foregroundStyle(.white)
                            .offset(x: -4, y: -4)
                    }
                }
                .scaleEffect(isHovering ? 1.3 : 1.0)
                .animation(.spring(response: 0.2, dampingFraction: 0.7), value: isHovering)
            }
        }
    }

    /// Hohler Punkt für leere Wochen – wächst beim Hovern minimal mit, damit
    /// die Hover-Fläche spürbarer wird.
    private struct KreisHohl: View {
        let scaled: Bool
        var body: some View {
            Circle()
                .stroke(Color.secondary.opacity(0.55), lineWidth: 1.5)
                .frame(width: 7, height: 7)
                .scaleEffect(scaled ? 1.35 : 1.0)
                .animation(.spring(response: 0.2, dampingFraction: 0.7), value: scaled)
        }
    }
}

/// Rundes Karten-Deck über dem Knoten: Karten stapeln sich als Halbkreis-Bogen.
/// Fährt man über eine einzelne Karte, wird sie angehoben, gerade und größer –
/// die übrigen Karten machen ihr ein Stück weit Platz (weiterer Bogen).
private struct KartenDeck: View {
    let dateien: [TimelineDatei]
    var externHover: ((Bool) -> Void)?

    static let kartenHoehe: CGFloat = 84
    static let stapelXDistanz: CGFloat = 7      // Bogen im Ruhezustand
    static let stapelYDistanz: CGFloat = -6
    static let stapelWinkel: CGFloat = 3.5
    static let fokusXDistanz: CGFloat = 24      // Bogen bei Karten-Hover
    static let fokusWinkel: CGFloat = 7
    static let fokusAnhebung: CGFloat = -20
    static let feder = Animation.spring(response: 0.28, dampingFraction: 0.65)

    @State private var deckHover = false
    @State private var hoveredIndex: Int? = nil

    /// Kombinierter Zustand, damit alle Karten-Animationen synchron laufen.
    private var anzeigeStand: String { "\(deckHover)-\(hoveredIndex.map(String.init) ?? "-")" }
    private var istFokus: Bool { hoveredIndex != nil }

    /// Das Deck passt sich der Kartenzahl an (gestapelter Bogen + angehobene Karte).
    private var deckHoehe: CGFloat {
        let stapel = CGFloat(max(0, dateien.count - 1)) * abs(Self.stapelYDistanz)
        return Self.kartenHoehe + stapel + 26
    }
    private var breite: CGFloat {
        Self.fokusXDistanz + CGFloat(max(0, dateien.count - 1)) * (istFokus ? Self.fokusXDistanz : Self.stapelXDistanz) + 4
    }

    var body: some View {
        // Die Karten sind am Deck-Boden verankert; `.offset(y: -deckHoehe/2)`
        // verschiebt den Inhalt nach oben, sodass die Unterkante am Knoten-Punkt
        // sitzt (das Deck wird im Knoten zentriert platziert).
        ZStack(alignment: .bottomLeading) {
            ForEach(Array(dateien.enumerated()), id: \.offset) { index, datei in
                let fokussiert = hoveredIndex == index
                // Gewählte Karte liegt exakt gerade; die übrigen fächern im Bogen auf.
                let winkel = fokussiert ? 0.0 : Double(index) * (istFokus ? Self.fokusWinkel : Self.stapelWinkel)
                DateiKarte(datei: datei)
                    .offset(
                        x: CGFloat(index) * (istFokus ? Self.fokusXDistanz : Self.stapelXDistanz),
                        y: CGFloat(index) * Self.stapelYDistanz + (fokussiert ? Self.fokusAnhebung : 0)
                    )
                    .rotationEffect(.degrees(winkel))
                    .scaleEffect(fokussiert ? 1.12 : 1.0)
                    .animation(Self.feder, value: anzeigeStand)
                    .zIndex(fokussiert ? 100 : Double(dateien.count - index))
                    .onHover { an in
                        if an {
                            hoveredIndex = index
                        } else if hoveredIndex == index {
                            hoveredIndex = nil
                        }
                    }
            }
        }
        .frame(width: breite, height: deckHoehe, alignment: .bottomLeading)
        .offset(y: -deckHoehe / 2)
        .onHover { an in
            deckHover = an
            externHover?(an)
        }
    }
}

/// Eine Mini-Karte: echte PDF-Vorschau (Seite 1) oder Datei-Icon; anklickbar
/// (Vorschau/Standard-App) mit Kontextmenü für den Finder.
private struct DateiKarte: View {
    let datei: TimelineDatei

    @State private var bild: NSImage?

    var body: some View {
        VStack(spacing: 3) {
            ZStack {
                RoundedRectangle(cornerRadius: 4)
                    .fill(Color(nsColor: .controlBackgroundColor))
                if let bild {
                    Image(nsImage: bild)
                        .resizable()
                        .scaledToFit()
                        .frame(width: 64, height: 50)
                } else {
                    ProgressView()
                        .controlSize(.mini)
                        .frame(width: 64, height: 50)
                }
            }
            .frame(width: 70, height: 54)
            .overlay(alignment: .topTrailing) {
                if datei.aktualisiert {
                    Image(systemName: "arrow.triangle.2.circlepath")
                        .font(.system(size: 9, weight: .bold))
                        .foregroundStyle(.orange)
                        .padding(3)
                        .help("Ersetzt (Silent Update)")
                }
            }

            Text(datei.name)
                .font(.caption2)
                .lineLimit(1)
                .truncationMode(.middle)
        }
        .padding(4)
        .frame(width: 78, height: KartenDeck.kartenHoehe)
        .background(RoundedRectangle(cornerRadius: 8).fill(Color(nsColor: .windowBackgroundColor)))
        .overlay(
            RoundedRectangle(cornerRadius: 8)
                .stroke(datei.aktualisiert ? Color.orange : Color.secondary.opacity(0.4), lineWidth: datei.aktualisiert ? 1.5 : 1)
        )
        .clipShape(RoundedRectangle(cornerRadius: 8))
        .shadow(color: .black.opacity(0.25), radius: 5, x: 0, y: 3)
        .contentShape(RoundedRectangle(cornerRadius: 8))
        .onTapGesture { oeffne() }
        .contextMenu {
            Button("Im Finder zeigen") {
                NSWorkspace.shared.activateFileViewerSelecting([datei.url])
            }
            Button("Mit Standard-App öffnen") {
                NSWorkspace.shared.open(datei.url)
            }
        }
        .onAppear { ladeBild() }
    }

    /// PDF → integrierte Vorschau; alles andere → Standard-App.
    private func oeffne() {
        if datei.url.pathExtension.lowercased() == "pdf" {
            VorschauFenster.shared.zeige(datei: datei.url)
        } else {
            NSWorkspace.shared.open(datei.url)
        }
    }

    private func ladeBild() {
        guard bild == nil else { return }
        if let gecacht = DateiThumbnailCache.hole(datei.url) {
            bild = gecacht
            return
        }
        Task.detached(priority: .utility) {
            if let erzeugt = DateiThumbnailCache.erzeuge(datei.url) {
                DateiThumbnailCache.setze(datei.url, erzeugt)
                await MainActor.run { self.bild = erzeugt }
            }
        }
    }
}

/// Thread-sicherer Cache für Karten-Vorschauen (Pfad → Vorschaubild).
private enum DateiThumbnailCache {
    private static var cache: [URL: NSImage] = [:]
    private static let lock = NSLock()

    static func hole(_ url: URL) -> NSImage? {
        lock.lock()
        defer { lock.unlock() }
        return cache[url]
    }

    static func setze(_ url: URL, _ bild: NSImage) {
        lock.lock()
        defer { lock.unlock() }
        cache[url] = bild
    }

    /// PDF → Thumbnail der ersten Seite; sonst macOS-Datei-Icon.
    static func erzeuge(_ url: URL) -> NSImage? {
        if url.pathExtension.lowercased() == "pdf",
           let dokument = PDFDocument(url: url),
           let seite = dokument.page(at: 0) {
            return seite.thumbnail(of: NSSize(width: 96, height: 74), for: .mediaBox)
        }
        return NSWorkspace.shared.icon(forFile: url.path)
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