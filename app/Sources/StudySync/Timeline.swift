import Foundation
import SwiftUI
import PDFKit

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
    
    /// Gibt an, wie viele Wochen seit dem letzten Eintrag vergangen sind (Standard 1).
    var abstandZurVorwoche: Int = 1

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
    /// Dateien nach ISO-Kalenderwochen. Leere Wochen werden automatisch übersprungen.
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
        
        wochen.sort { $0.id < $1.id }
        
        // Berechne den Abstand zur jeweiligen Vorwoche für den Zeit-Sprung-Indikator
        for i in 1..<wochen.count {
            let diffDays = kalender.dateComponents([.day], from: wochen[i-1].montag, to: wochen[i].montag).day ?? 7
            wochen[i].abstandZurVorwoche = max(1, diffDays / 7)
        }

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
            if name.hasSuffix(".part") { continue }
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

    private static func istBackupDatei(_ name: String) -> Bool {
        name.range(of: #"\.v\d+\.[^.]+$"#, options: .regularExpression) != nil
    }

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

/// Anzeige der Semester-Historie (in der Fachansicht ganz unten).
struct TimelinePanel: View {
    let wochen: [TimelineWoche]

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Label("Wochenübersicht", systemImage: "clock.arrow.circlepath")
                    .font(.subheadline)
                Text("· Links: öffnen · Rechts: Menü")
                    .font(.caption)
                    .foregroundStyle(.tertiary)
            }
            TimelineBaum(wochen: wochen)
        }
    }
}

/// Wurzel-Knoten + drei Spalten, darunter eine Zeile pro Kalenderwoche.
struct TimelineBaum: View {
    let wochen: [TimelineWoche]

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ZStack(alignment: .top) {
                VStack(spacing: 0) {
                    HStack(spacing: 0) {
                        Spacer().frame(width: 90)
                        TimelineKopf(kategorie: .uebung).frame(maxWidth: .infinity)
                        TimelineKopf(kategorie: .folie).frame(maxWidth: .infinity)
                        TimelineKopf(kategorie: .sonstiges).frame(maxWidth: .infinity)
                    }
                    .padding(.bottom, 8)

                    if !wochen.isEmpty {
                        HStack(spacing: 0) {
                            Spacer().frame(width: 90)
                            Circle().fill(Color.secondary.opacity(0.4)).frame(width: 6, height: 6).frame(maxWidth: .infinity)
                            Circle().fill(Color.secondary.opacity(0.4)).frame(width: 6, height: 6).frame(maxWidth: .infinity)
                            Circle().fill(Color.secondary.opacity(0.4)).frame(width: 6, height: 6).frame(maxWidth: .infinity)
                        }
                    }
                }
                .padding(.top, 14)

                GeometryReader { m in
                    let spaltenbreite = max(m.size.width - 90, 1)
                    let ersteX = 90 + spaltenbreite / 6
                    let mitteX = 90 + spaltenbreite / 2
                    let letzteX = 90 + spaltenbreite * 5 / 6
                    let wurzelX = mitteX

                    ZStack {
                        // Linien als Gradienten in die jeweilige Spaltenfarbe
                        Path { p in
                            p.move(to: CGPoint(x: wurzelX, y: 3))
                            p.addLine(to: CGPoint(x: ersteX, y: m.size.height))
                        }
                        .stroke(LinearGradient(colors: [Color.secondary.opacity(0.3), .green.opacity(0.6)], startPoint: .top, endPoint: .bottom), style: StrokeStyle(lineWidth: 3, lineCap: .round))

                        Path { p in
                            p.move(to: CGPoint(x: wurzelX, y: 3))
                            p.addLine(to: CGPoint(x: mitteX, y: m.size.height))
                        }
                        .stroke(LinearGradient(colors: [Color.secondary.opacity(0.3), .blue.opacity(0.6)], startPoint: .top, endPoint: .bottom), style: StrokeStyle(lineWidth: 3, lineCap: .round))

                        Path { p in
                            p.move(to: CGPoint(x: wurzelX, y: 3))
                            p.addLine(to: CGPoint(x: letzteX, y: m.size.height))
                        }
                        .stroke(LinearGradient(colors: [Color.secondary.opacity(0.3), .indigo.opacity(0.6)], startPoint: .top, endPoint: .bottom), style: StrokeStyle(lineWidth: 3, lineCap: .round))

                        // Wurzel-Knoten
                        Circle()
                            .fill(Color.secondary.opacity(0.7))
                            .frame(width: 9, height: 9)
                            .position(x: wurzelX, y: 3)
                    }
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
                    Rectangle().fill(Color.clear).frame(width: 3, height: 10).frame(maxWidth: .infinity)
                }
            }
        }
        .padding(.top, 165)
        .padding(.bottom, 8)
    }
}

/// Kleine Spalten-Überschrift.
private struct TimelineKopf: View {
    let kategorie: TimelineKategorie

    var body: some View {
        Text(kategorie.titel)
            .font(.caption2.weight(.semibold))
            .foregroundStyle(.secondary)
            .help(kategorie.ordnerName + "/")
    }
}

/// Eine Wochen-Zeile mit sanftem Hover-Highlight.
private struct TimelineZeile: View {
    let woche: TimelineWoche
    @State private var isHovered = false

    var body: some View {
        HStack(spacing: 0) {
            // Datum Spalte
            Text(wocheDatumText)
                .font(.caption2)
                .foregroundStyle(Color.secondary)
                .frame(width: 80, alignment: .trailing)
                .padding(.trailing, 10)

            // Timeline Spalten
            TimelineKnoten(dateien: woche.uebungen, farbe: .green, abstand: woche.abstandZurVorwoche)
                .frame(maxWidth: .infinity)
            TimelineKnoten(dateien: woche.folien, farbe: .blue, abstand: woche.abstandZurVorwoche)
                .frame(maxWidth: .infinity)
            TimelineKnoten(dateien: woche.sonstiges, farbe: .indigo, abstand: woche.abstandZurVorwoche)
                .frame(maxWidth: .infinity)
        }
        .frame(height: 48)
        .background(
            RoundedRectangle(cornerRadius: 8)
                .fill(isHovered ? Color.white.opacity(0.04) : Color.clear)
        )
        .onHover { hover in
            withAnimation(.easeInOut(duration: 0.15)) {
                isHovered = hover
            }
        }
        .zIndex(isHovered ? 100 : 0)
    }

    private var wocheDatumText: String {
        "KW \(woche.wochenNummer) · \(TimelineFormat.montagKurz(woche.montag))"
    }
}

/// Ein Knoten, der auf Klick reagiert und Time-Skips durch gestrichelte Linien visualisiert.
private struct TimelineKnoten: View {
    let dateien: [TimelineDatei]
    let farbe: Color
    let abstand: Int

    @State private var isHovered = false
    @State private var isExpanded = false

    private var hatUpdate: Bool { dateien.contains { $0.aktualisiert } }

    var body: some View {
        ZStack {
            Color.white.opacity(0.001) // Hitbox

            // Vertikale Verbindungslinie
            GeometryReader { geo in
                Path { p in
                    p.move(to: CGPoint(x: geo.size.width / 2, y: 0))
                    p.addLine(to: CGPoint(x: geo.size.width / 2, y: geo.size.height))
                }
                .stroke(
                    Color.secondary.opacity(dateien.isEmpty ? 0.15 : 0.4),
                    style: StrokeStyle(
                        lineWidth: 3,
                        lineCap: .round,
                        dash: abstand > 1 ? [6, 5] : [] // Gestrichelt bei Zeitsprung
                    )
                )
            }
            .frame(width: 3)

            // Interaktive Node
            if dateien.isEmpty {
                Circle()
                    .stroke(Color.secondary.opacity(0.3), lineWidth: 2)
                    .frame(width: 8, height: 8)
            } else {
                let nodeColor = hatUpdate ? Color.orange : farbe

                Circle()
                    .fill(nodeColor)
                    .frame(width: 12, height: 12)
                    .shadow(color: nodeColor.opacity(isHovered ? 0.8 : 0.4), radius: isHovered ? 6 : 3)
                    .scaleEffect(isHovered ? 1.25 : 1.0)
                    // Badge für Dateianzahl
                    .overlay(alignment: .topTrailing) {
                        if dateien.count > 1 {
                            Text("\(dateien.count)")
                                .font(.system(size: 8, weight: .bold))
                                .foregroundStyle(.white)
                                .padding(.horizontal, 4)
                                .padding(.vertical, 2)
                                .background(Color.black.opacity(0.75))
                                .clipShape(Capsule())
                                .offset(x: 12, y: -8)
                        }
                    }
                    // Update-Icon
                    .overlay {
                        if hatUpdate {
                            Image(systemName: "arrow.triangle.2.circlepath")
                                .font(.system(size: 7, weight: .bold))
                                .foregroundStyle(.white)
                        }
                    }
                    // PDFs bei Klick ausfahren
                    .overlay(alignment: .bottom) {
                        if isExpanded {
                            KartenFaecher(dateien: dateien, farbe: farbe)
                                .alignmentGuide(.bottom) { d in d[.bottom] + 15 }
                                .zIndex(100)
                        }
                    }
                    .onHover { hover in
                        withAnimation(.easeOut(duration: 0.15)) {
                            isHovered = hover
                        }
                    }
                    .onTapGesture {
                        NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .default)
                        withAnimation(.interpolatingSpring(stiffness: 300, damping: 20)) {
                            isExpanded.toggle()
                        }
                    }
            }
        }
        .zIndex((isHovered || isExpanded) ? 100 : 0)
    }
}

/// Stellt die Dateien als interaktives Kartendeck dar (mit Apple-Dock "Relative Hover" Mechanik).
private struct KartenFaecher: View {
    let dateien: [TimelineDatei]
    let farbe: Color

    @State private var hoveredIndex: Int? = nil
    @State private var hoverTask: Task<Void, Never>? = nil

    var body: some View {
        let count = dateien.count

        let stepX = min(30.0, 220.0 / Double(max(1, count - 1)))
        let totalX = stepX * Double(count - 1)
        let hitWidth = CGFloat(totalX) + 120.0

        ZStack {
            Color.white.opacity(0.001)
                .frame(width: hitWidth, height: 240)
                .offset(y: -70)

            ForEach(Array(dateien.enumerated()), id: \.element.id) { index, datei in
                let isFocused = hoveredIndex == index

                let stepAngle = min(12.0, 100.0 / Double(max(1, count - 1)))
                let startAngle = -(stepAngle * Double(count - 1)) / 2.0
                let baseAngle = count > 1 ? startAngle + (Double(index) * stepAngle) : 0

                let startX = -(totalX) / 2.0
                let baseX = count > 1 ? startX + (Double(index) * stepX) : 0

                let normalizedPos = count > 1 ? (Double(index) / Double(count - 1)) * 2 - 1 : 0
                let yArc = (normalizedPos * normalizedPos) * 12.0

                let focusAbstand = hoveredIndex.map { index - $0 } ?? 0
                let hoverAktiv = hoveredIndex != nil
                let pushX: Double = !hoverAktiv ? 0 : (focusAbstand < 0 ? -45 - Double(abs(focusAbstand)) * 4 : (focusAbstand > 0 ? 45 + Double(abs(focusAbstand)) * 4 : 0))
                let pushAngle: Double = !hoverAktiv ? 0 : (focusAbstand < 0 ? -15 : (focusAbstand > 0 ? 15 : -baseAngle))
                let pushY: Double = !hoverAktiv ? 0 : (focusAbstand == 0 ? -25 : 10)
                let zIdx: Double = !hoverAktiv ? Double(index) : (focusAbstand < 0 ? Double(index) : (focusAbstand > 0 ? Double(count - index) : 1000))

                TimelineDateiKarte(datei: datei, farbe: farbe, isFocused: isFocused)
                    .rotationEffect(.degrees(baseAngle + pushAngle), anchor: .bottom)
                    .offset(x: baseX + pushX, y: yArc + pushY)
                    .zIndex(zIdx)
            }
        }
        .onContinuousHover(coordinateSpace: .local) { phase in
            switch phase {
            case .active(let location):
                hoverTask?.cancel()
                let percentage = location.x / hitWidth
                var targetIndex = Int(percentage * CGFloat(count))
                targetIndex = max(0, min(count - 1, targetIndex))

                if hoveredIndex != targetIndex {
                    withAnimation(.interpolatingSpring(stiffness: 350, damping: 25)) {
                        hoveredIndex = targetIndex
                    }
                }
            case .ended:
                hoverTask = Task { @MainActor in
                    try? await Task.sleep(nanoseconds: 200_000_000)
                    guard !Task.isCancelled else { return }
                    withAnimation(.interpolatingSpring(stiffness: 350, damping: 25)) {
                        hoveredIndex = nil
                    }
                }
            }
        }
    }
}

/// Eine einzelne Datei-Karte mit asynchron generiertem PDF-Thumbnail.
private struct TimelineDateiKarte: View {
    let datei: TimelineDatei
    let farbe: Color
    let isFocused: Bool

    @State private var thumbnail: NSImage? = nil

    var body: some View {
        VStack(spacing: 0) {
            ZStack {
                Color(nsColor: .controlBackgroundColor)
                if let thumbnail = thumbnail {
                    Image(nsImage: thumbnail)
                        .resizable()
                        .scaledToFit()
                } else {
                    Image(systemName: datei.name.lowercased().hasSuffix(".pdf") ? "doc.richtext.fill" : "doc.fill")
                        .resizable()
                        .scaledToFit()
                        .frame(width: 32, height: 32)
                        .foregroundStyle(farbe.gradient)
                }
            }
            .frame(height: 95)
            .clipShape(RoundedRectangle(cornerRadius: 6))
            .padding(4)

            Text(datei.name)
                .font(.system(size: 10, weight: .medium))
                .lineLimit(2)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 4)
                .padding(.bottom, 6)
                .frame(maxHeight: .infinity, alignment: .top)
        }
        .frame(width: 90, height: 135)
        .background(
            RoundedRectangle(cornerRadius: 8)
                .fill(Color(nsColor: .windowBackgroundColor))
                .shadow(color: .black.opacity(isFocused ? 0.4 : 0.15),
                        radius: isFocused ? 12 : 5,
                        x: 0, y: isFocused ? 8 : 2)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 8)
                .stroke(Color.secondary.opacity(0.2), lineWidth: 1)
        )
        .scaleEffect(isFocused ? 1.25 : 1.0, anchor: .bottom)
        .onTapGesture {
            NSWorkspace.shared.open(datei.url)
        }
        .contextMenu {
            Button("Im Finder zeigen") {
                NSWorkspace.shared.activateFileViewerSelecting([datei.url])
            }
        }
        .task {
            thumbnail = await generiereThumbnail(fuer: datei.url)
        }
    }

    private func generiereThumbnail(fuer url: URL) async -> NSImage? {
        guard url.pathExtension.lowercased() == "pdf" else { return nil }
        return await Task.detached(priority: .userInitiated) {
            guard let doc = PDFDocument(url: url),
                  let page = doc.page(at: 0) else { return nil }
            let bounds = page.bounds(for: .mediaBox)
            let scale = 200.0 / max(bounds.height, 1)
            let targetSize = CGSize(width: bounds.width * scale, height: bounds.height * scale)
            return page.thumbnail(of: targetSize, for: .mediaBox)
        }.value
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