import Foundation
import SwiftUI
import PDFKit
import QuickLook
import CryptoKit

/// Eine Datei im Semester-Verlauf: einsortiert in eine der drei Kategorien.
struct TimelineDatei: Identifiable {
    let id: URL
    let name: String
    let url: URL
    let kategorie: TimelineKategorie
    let datum: Date
    /// Frühere Versionen dieser Datei („<Name>.v<N>.pdf“), neueste zuerst.
    let backups: [URL]

    var aktualisiert: Bool { backups.isEmpty == false }

    var istNeu: Bool {
        Date().timeIntervalSince(datum) < 86400
    }
}

/// Eine Woche im Semester-Verlauf (ISO-Kalenderwoche).
struct TimelineWoche: Identifiable {
    let id: Int
    let montag: Date

    var uebungen: [TimelineDatei] = []
    var folien: [TimelineDatei] = []
    var sonstiges: [TimelineDatei] = []
    
    var abstandZurVorwoche: Int = 1
    var istAktuelleWoche: Bool = false

    var wochenNummer: Int { id % 100 }
    
    var istLeer: Bool {
        if uebungen.isEmpty == false { return false }
        if folien.isEmpty == false { return false }
        if sonstiges.isEmpty == false { return false }
        return true
    }
    
    var hatUpdate: Bool {
        (uebungen + folien + sonstiges).contains { $0.aktualisiert }
    }

    func dateien(_ kategorie: TimelineKategorie) -> [TimelineDatei] {
        switch kategorie {
        case .uebung: return uebungen
        case .folie: return folien
        case .sonstiges: return sonstiges
        }
    }
    
    func hatTreffer(suche: String) -> Bool {
        if suche.isEmpty { return true }
        let lower = suche.lowercased()
        let alle = uebungen + folien + sonstiges
        return alle.contains { $0.name.lowercased().contains(lower) }
    }
}

enum TimelineKategorie: Hashable {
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

extension TimelineKategorie {
    var farbe: Color {
        switch self {
        case .uebung: return .green
        case .folie: return .blue
        case .sonstiges: return .indigo
        }
    }
}

/// Identifiziert einen ausklappbaren Knoten (Woche + Kategorie) – es kann
/// immer nur ein Fächer gleichzeitig geöffnet sein.
struct TimelineKnotenID: Hashable {
    let woche: Int
    let kategorie: TimelineKategorie
}

/// Koordinatenraum der Split-View-Wurzel. Die Knoten messen ihre Position in
/// diesem Raum, damit der Fächer im Fenster-Overlay exakt am Knoten andockt.
enum TimelineKoordinaten {
    static let fenster = "TimelineFenster"
}

extension CGRect {
    var mittelpunkt: CGPoint { CGPoint(x: midX, y: midY) }
}

/// Sammelt die Fenster-Position der Knoten. Published wird nur vom geöffneten
/// Knoten, damit nicht für jede Zeile ein GeometryReader nötig wird.
struct KnotenAnkerKey: PreferenceKey {
    static var defaultValue: [TimelineKnotenID: CGPoint] = [:]
    static func reduce(value: inout [TimelineKnotenID: CGPoint], nextValue: () -> [TimelineKnotenID: CGPoint]) {
        value.merge(nextValue()) { _, neu in neu }
    }
}

/// Zustand des Karten-Fächers.
///
/// Der Fächer wird nicht mehr im Knoten selbst gezeichnet: dort liegt er im
/// Detail-Pane der NavigationSplitView und würde an der Seitenleiste
/// abgeschnitten. Stattdessen hängt er im Overlay der Split-View-Wurzel und
/// wird über `anker` (Fenster-Koordinaten des Knotens) positioniert.
@MainActor
final class KartenFaecherStore: ObservableObject {
    struct Inhalt {
        var id: TimelineKnotenID
        var dateien: [TimelineDatei]
        var farbe: Color
        var inhaltsIndex: [String: String]
        var sucheText: String
    }

    @Published private(set) var inhalt: Inhalt? = nil
    @Published var anker: CGPoint? = nil
    @Published var diffAnfrage: TimelineDatei? = nil

    var istOffen: Bool { inhalt != nil }

    func oeffne(_ neuerInhalt: Inhalt) { inhalt = neuerInhalt }

    func schliesse() {
        inhalt = nil
        anker = nil
    }

    func istOffen(_ id: TimelineKnotenID) -> Bool { inhalt?.id == id }
}

/// Baut aus dem Fach-Zielordner die Wochen-Struktur der Semester-Historie.
enum TimelineScanner {
    /// Scannt den Zielordner eines Faches und gruppiert alle einsortierten
    /// Dateien nach ISO-Kalenderwochen. Leere Wochen werden automatisch übersprungen.
    static func scan(fach: Fach, engine: EngineClient) -> [TimelineWoche] {
        scan(root: fachOrdner(fach: fach, engine: engine),
             ordner: [.uebung: ordnerName(fach, .uebung), .folie: ordnerName(fach, .folie),
                      .sonstiges: ordnerName(fach, .sonstiges)],
             zusatzOrdner: fach.regeln.eigene.map(\.ordner),
             datumSpeicher: engine.projectDir.appendingPathComponent(".timeline_erstellt.json"))
    }

    static func letztesUebungsblatt(fach: Fach, fachOrdner: URL) -> URL? {
        let ordner = fachOrdner.appendingPathComponent(ordnerName(fach, .uebung)).resolvingSymlinksInPath()
        let formate: Set<String> = ["pdf", "docx", "doc", "odt"]
        let bearbeitet = #"lösung|loesung|solution|(?:^|[^\p{L}])(?:sol|abgaben?|bearbeitung)(?:[^\p{L}]|$)"#
        let zielordnerTiefe = ordner.pathComponents.count
        let blaetter = scanneOrdner(ordner, kategorie: .uebung).compactMap { datei -> (datei: TimelineDatei, nummer: Int)? in
            guard formate.contains(datei.url.pathExtension.lowercased()),
                  originalName(datei.name) == nil else { return nil }
            let relativ = datei.url.resolvingSymlinksInPath().pathComponents
                .dropFirst(zielordnerTiefe).joined(separator: "/")
            guard relativ.precomposedStringWithCanonicalMapping.range(
                of: bearbeitet, options: [.regularExpression, .caseInsensitive]
            ) == nil else { return nil }

            let nummer = TerminExtraktor.blattAus(quelle: datei.name)
            guard nummer != nil || TerminExtraktor.istUebungsBlatt(datei.name) else { return nil }
            return (datei, nummer ?? TerminExtraktor.wocheAus(quelle: relativ) ?? -1)
        }
        return blaetter.max { links, rechts in
            (links.nummer, links.datei.datum, links.datei.url.path) < (rechts.nummer, rechts.datei.datum, rechts.datei.url.path)
        }?.datei.url
    }

    /// Auch Altbestand wird beim ersten Scan aus den vorhandenen Dateidaten übernommen.
    static func scan(root: URL, ordner: [TimelineKategorie: String] = [:],
                     zusatzOrdner: [String] = [], datumSpeicher: URL? = nil) -> [TimelineWoche] {
        let kategorien: [TimelineKategorie] = [.uebung, .folie, .sonstiges]

        var dateien: [TimelineDatei] = []
        var verzeichnisse = Set<URL>()
        var pfade = Set<URL>()
        for (name, kategorie) in kategorien.map({ (ordner[$0] ?? $0.ordnerName, $0) })
            + zusatzOrdner.map({ ($0, .sonstiges) }) {
            let verzeichnis = root.appendingPathComponent(name).standardizedFileURL
            guard verzeichnisse.insert(verzeichnis).inserted else { continue }
            dateien += scanneOrdner(verzeichnis, kategorie: kategorie).filter { pfade.insert($0.url).inserted }
        }
        if let datumSpeicher {
            dateien = TimelineDatumsSpeicher.zuordnen(dateien, speicher: datumSpeicher, ordner: root)
        }
        // Dieselbe Datei in mehreren Wochenordnern zählt nur beim ersten Auftauchen.
        // Andere Inhalte mit gleichem Namen bleiben eigenständige Dateien.
        let gruppen = Dictionary(grouping: dateien, by: dateigruppe)
        var gesehen = Set<String>()
        dateien = dateien.sorted { $0.datum < $1.datum || ($0.datum == $1.datum && $0.url.path < $1.url.path) }
            .filter { datei in
                let gruppe = dateigruppe(datei)
                guard (gruppen[gruppe]?.count ?? 0) > 1,
                      let hash = inhaltsHash(datei.url) else { return true }
                let schluessel = "\(gruppe)/\(hash)"
                return gesehen.insert(schluessel).inserted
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
        
        let jetztId = wochenId(Date(), kalender: kalender)
        
        for i in 0..<wochen.count {
            wochen[i].istAktuelleWoche = (wochen[i].id == jetztId)
        }
        
        if wochen.count > 1 {
            for i in 1..<wochen.count {
                let diffDays = kalender.dateComponents([.day], from: wochen[i-1].montag, to: wochen[i].montag).day ?? 7
                wochen[i].abstandZurVorwoche = max(1, diffDays / 7)
            }
        }

        return wochen
    }

    private static func dateigruppe(_ datei: TimelineDatei) -> String {
        "\(datei.kategorie.ordnerName)/\(datei.name)"
    }

    private static func fachOrdner(fach: Fach, engine: EngineClient) -> URL {
        fach.zielordner(downloadDir: standardDownloadDir(engine))
    }

    private static func ordnerName(_ fach: Fach, _ kategorie: TimelineKategorie) -> String {
        switch kategorie {
        case .uebung: return fach.ziel["uebung"] ?? "Uebungen"
        case .folie: return fach.ziel["folie"] ?? "Folien"
        case .sonstiges: return "Sonstiges"
        }
    }

    private static func scanneOrdner(_ ordner: URL, kategorie: TimelineKategorie) -> [TimelineDatei] {
        let fm = FileManager.default
        var isDir: ObjCBool = false
        guard fm.fileExists(atPath: ordner.path, isDirectory: &isDir), isDir.boolValue else { return [] }

        var gefunden: [URL] = []
        var backupsByOriginal: [URL: [URL]] = [:]
        guard let enumerator = fm.enumerator(
            at: ordner,
            includingPropertiesForKeys: [.isRegularFileKey, .isDirectoryKey],
            options: [.skipsHiddenFiles, .skipsPackageDescendants]
        ) else { return [] }
        for case let url as URL in enumerator {
            let werte = try? url.resourceValues(forKeys: [.isRegularFileKey, .isDirectoryKey])
            let name = url.lastPathComponent
            if werte?.isDirectory == true {
                if ["archive", "archiv"].contains(name.lowercased()) { enumerator.skipDescendants() }
                continue
            }
            guard werte?.isRegularFile == true else { continue }
            if name.hasSuffix(".part") { continue }
            gefunden.append(url)
        }

        let originale = Set(gefunden)
        var versionen = Set<URL>()
        for url in gefunden {
            guard let original = originalName(url.lastPathComponent) else { continue }
            let ziel = url.deletingLastPathComponent().appendingPathComponent(original)
            if originale.contains(ziel) {
                backupsByOriginal[ziel, default: []].append(url)
                versionen.insert(url)
            }
        }

        return gefunden.filter { !versionen.contains($0) }.compactMap { url in
            let name = url.lastPathComponent
            if name.isEmpty { return nil }
            if name == ".DS_Store" { return nil }
            let backups = (backupsByOriginal[url] ?? [])
                .sorted { versionNummer($0.lastPathComponent) > versionNummer($1.lastPathComponent) }
            return TimelineDatei(
                id: url,
                name: name,
                url: url,
                kategorie: kategorie,
                datum: ([dateiDatum(url)] + backups.map { backup in
                    // copy2 erhält das Änderungsdatum des Vorgängers, aber nicht
                    // dessen Erstellungsdatum. Damit lässt sich Altbestand zuordnen.
                    let aenderung = try? backup.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
                    return min(dateiDatum(backup), aenderung ?? .distantFuture)
                }).min() ?? dateiDatum(url),
                backups: backups
            )
        }
    }

    private static func originalName(_ name: String) -> String? {
        guard let treffer = name.range(of: #"\.v\d+\.[^.]+$"#, options: .regularExpression) else { return nil }
        return String(name[..<treffer.lowerBound]) + "." + (name as NSString).pathExtension
    }

    private static let hashes: NSCache<NSString, NSString> = {
        let cache = NSCache<NSString, NSString>()
        cache.countLimit = 1000
        return cache
    }()

    private static func inhaltsHash(_ url: URL) -> String? {
        let attribute = try? FileManager.default.attributesOfItem(atPath: url.path)
        let mtime = (attribute?[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0
        let inode = (attribute?[.systemFileNumber] as? NSNumber)?.uint64Value ?? 0
        let groesse = (attribute?[.size] as? NSNumber)?.uint64Value ?? 0
        let schluessel = "\(url.path)#\(mtime)#\(inode)#\(groesse)" as NSString
        if let bekannt = hashes.object(forKey: schluessel) { return bekannt as String }
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        var hash = SHA256()
        do {
            while let block = try handle.read(upToCount: 1_048_576), !block.isEmpty {
                hash.update(data: block)
            }
            let wert = hash.finalize().map { String(format: "%02x", $0) }.joined()
            if attribute != nil { hashes.setObject(wert as NSString, forKey: schluessel) }
            return wert
        } catch { return nil }
    }

    private static func versionNummer(_ name: String) -> Int {
        guard let treffer = name.range(of: #"(?<=\.)v\d+(?=\.[^.]+$)"#, options: .regularExpression) else { return 0 }
        return Int(name[treffer].dropFirst()) ?? 0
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

enum TimelineFilter: String, CaseIterable, Identifiable {
    case alle = "Alle"
    case uebungen = "Übungen"
    case folien = "Folien"
    case sonstiges = "Sonstiges"
    case updates = "Updates"

    var id: String { rawValue }

    var icon: String {
        switch self {
        case .alle: return "line.3.horizontal.decrease.circle"
        case .uebungen: return "doc.text.fill"
        case .folien: return "rectangle.on.rectangle.angled.fill"
        case .sonstiges: return "archivebox.fill"
        case .updates: return "arrow.triangle.2.circlepath.circle.fill"
        }
    }
}

// MARK: - Views

struct TimelinePanel: View {
    let wochen: [TimelineWoche]
    var sucheText: String = ""
    @State private var filter: TimelineFilter = .alle
    @EnvironmentObject private var store: KartenFaecherStore

    private var gefilterteWochen: [TimelineWoche] {
        switch filter {
        case .alle:
            return wochen
        case .uebungen:
            return wochen.compactMap { w in
                guard !w.uebungen.isEmpty else { return nil }
                var kopie = w
                kopie.folien = []
                kopie.sonstiges = []
                return kopie
            }
        case .folien:
            return wochen.compactMap { w in
                guard !w.folien.isEmpty else { return nil }
                var kopie = w
                kopie.uebungen = []
                kopie.sonstiges = []
                return kopie
            }
        case .sonstiges:
            return wochen.compactMap { w in
                guard !w.sonstiges.isEmpty else { return nil }
                var kopie = w
                kopie.uebungen = []
                kopie.folien = []
                return kopie
            }
        case .updates:
            return wochen.compactMap { w in
                guard w.hatUpdate else { return nil }
                var kopie = w
                kopie.uebungen = kopie.uebungen.filter { $0.aktualisiert }
                kopie.folien = kopie.folien.filter { $0.aktualisiert }
                kopie.sonstiges = kopie.sonstiges.filter { $0.aktualisiert }
                return kopie
            }
        }
    }

    @State private var klickMonitor: Any? = nil

    var body: some View {
        ZStack {
            VStack(alignment: .leading, spacing: 14) {
                // Kopfzeile der Wochenübersicht
                HStack(spacing: 12) {
                    HStack(spacing: 6) {
                        Image(systemName: "clock.arrow.circlepath")
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(D.akzent)
                        Text("Wochenübersicht")
                            .font(.system(size: 13, weight: .bold, design: .rounded))
                            .foregroundStyle(D.text)
                        Text("· Neuzugänge pro Woche · Links: öffnen · Rechts: Menü")
                            .font(.system(size: 11, design: .rounded))
                            .foregroundStyle(D.text2)
                    }

                    Spacer()

                    // Segment-Auswahl der Wochen
                    LiquidGlassCapsuleSlider(
                        items: TimelineFilter.allCases,
                        selection: $filter,
                        title: { $0.rawValue }
                    )
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 8)
                .background(D.flaecheKarte, in: RoundedRectangle(cornerRadius: 11, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 11, style: .continuous)
                        .strokeBorder(D.randKarte, lineWidth: 1)
                )

                // Scrollable Timeline tree starting directly at top
                ScrollView {
                    TimelineBaum(wochen: gefilterteWochen, sucheText: sucheText, gesamtWochen: wochen)
                        .padding(.top, 4)
                }
                .scrollClipDisabled()
                // Tippen auf ScrollView (nicht auf Karten) schließt aufgeklappte Fächer,
                // ohne Scroll-Events zu blockieren
                .simultaneousGesture(
                    TapGesture().onEnded {
                        if store.istOffen {
                            withAnimation(.interpolatingSpring(stiffness: 300, damping: 20)) {
                                store.schliesse()
                            }
                        }
                    }
                )
            }
        }
        .onAppear {
            starteKlickMonitor()
        }
        .onDisappear {
            stoppeKlickMonitor()
        }
    }

    private func starteKlickMonitor() {
        stoppeKlickMonitor()
        klickMonitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { event in
            guard self.store.istOffen else { return event }
            let clickX = event.locationInWindow.x
            // Wenn in Sidebar (<240px) oder ganz oben geklickt wird: Fächer schließen
            if clickX < 240 {
                Task { @MainActor in
                    if self.store.istOffen {
                        withAnimation(.interpolatingSpring(stiffness: 300, damping: 20)) {
                            self.store.schliesse()
                        }
                    }
                }
            }
            return event
        }
    }

    private func stoppeKlickMonitor() {
        if let m = klickMonitor {
            NSEvent.removeMonitor(m)
            klickMonitor = nil
        }
    }
}

/// EINE gemeinsame Quelle für alle Maße des Baums. Kopfbereich, Zeilen, Äste
/// und Fußzeile rechnen alle damit – so können Spalten nie wieder auseinanderlaufen.
enum TimelineLayout {
    /// Breite der Datums-Spalte links (inkl. Innenabstand rechts).
    static let labelBreite: CGFloat = 110
    static let linienBreite: CGFloat = 4
    static let linienDeckkraft: Double = 0.35
    static let astHoehe: CGFloat = 36

    /// x-Mitte der Spalte `index` (0...2) bei gegebener Gesamtbreite.
    static func spaltenMitte(_ index: Int, breite: CGFloat) -> CGFloat {
        let spalte = max(breite - labelBreite, 1) / 3
        return labelBreite + spalte * (CGFloat(index) + 0.5)
    }
}

/// Ein geschwungener Ast: startet senkrecht an der Wurzel und mündet senkrecht
/// in die Spalte (S-Kurve), damit er nahtlos in den vertikalen Strang übergeht.
private struct TimelineAst: Shape {
    let vonX: CGFloat
    let nachX: CGFloat

    func path(in rect: CGRect) -> Path {
        var p = Path()
        p.move(to: CGPoint(x: vonX, y: rect.minY))
        p.addCurve(
            to: CGPoint(x: nachX, y: rect.maxY),
            control1: CGPoint(x: vonX, y: rect.midY),
            control2: CGPoint(x: nachX, y: rect.midY)
        )
        return p
    }
}

/// Kopfbereich: Wurzel → Äste → Beschriftung → kurzer Anschluss-Stummel.
/// Die Äste enden ÜBER den Beschriftungen, damit keine Linie durch Text läuft.
private struct TimelineKopfBereich: View {
    let wochen: [TimelineWoche]
    private let kategorien: [TimelineKategorie] = [.uebung, .folie, .sonstiges]

    var body: some View {
        VStack(spacing: 0) {
            GeometryReader { geo in
                let breite = geo.size.width
                let wurzelX = TimelineLayout.spaltenMitte(1, breite: breite)
                ZStack(alignment: .topLeading) {
                    ForEach(Array(kategorien.enumerated()), id: \.offset) { index, kategorie in
                        TimelineAst(
                            vonX: wurzelX,
                            nachX: TimelineLayout.spaltenMitte(index, breite: breite)
                        )
                        .stroke(
                            LinearGradient(
                                colors: [
                                    Color.secondary.opacity(0.35),
                                    kategorie.farbe.opacity(TimelineLayout.linienDeckkraft)
                                ],
                                startPoint: .top,
                                endPoint: .bottom
                            ),
                            style: StrokeStyle(lineWidth: TimelineLayout.linienBreite, lineCap: .round)
                        )
                    }
                    Circle()
                        .fill(Color.secondary.opacity(0.7))
                        .frame(width: 8, height: 8)
                        .position(x: wurzelX, y: 4)
                }
            }
            .frame(height: TimelineLayout.astHoehe)

            HStack(spacing: 0) {
                Spacer().frame(width: TimelineLayout.labelBreite)
                ForEach(kategorien, id: \.self) { kategorie in
                    TimelineKopf(kategorie: kategorie, anzahl: wochen.reduce(0) { $0 + $1.dateien(kategorie).count })
                        .frame(maxWidth: .infinity)
                }
            }
            .padding(.vertical, 5)

            HStack(spacing: 0) {
                Spacer().frame(width: TimelineLayout.labelBreite)
                ForEach(kategorien, id: \.self) { kategorie in
                    Rectangle()
                        .fill(kategorie.farbe.opacity(TimelineLayout.linienDeckkraft))
                        .frame(width: TimelineLayout.linienBreite, height: 6)
                        .frame(maxWidth: .infinity)
                }
            }
        }
    }
}

struct TimelineBaum: View {
    let wochen: [TimelineWoche]
    let sucheText: String
    var gesamtWochen: [TimelineWoche]? = nil
    @EnvironmentObject private var store: KartenFaecherStore

    /// Cache für PDF-Volltexte (URL-Pfad -> kleingeschriebener Text), damit die
    /// Such-Dimmung auch Dateien erkennt, die den Begriff nur im Inhalt haben.
    @State private var inhaltsIndex: [String: String] = [:]

    var body: some View {
        LazyVStack(alignment: .leading, spacing: 0) {
            TimelineKopfBereich(wochen: gesamtWochen ?? wochen)

            if wochen.isEmpty {
                Text("Noch keine heruntergeladenen Dateien vorhanden.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .padding(.vertical, 16)
            } else {
                ForEach(wochen) { woche in
                    TimelineZeile(woche: woche, treffer: istSuchTreffer(woche), sucheText: sucheText, inhaltsIndex: inhaltsIndex, onDateiDiff: { store.diffAnfrage = $0 })
                }
                HStack(spacing: 0) {
                    Spacer().frame(width: TimelineLayout.labelBreite)
                    Rectangle().fill(Color.clear)
                        .frame(width: TimelineLayout.linienBreite, height: 10)
                        .frame(maxWidth: .infinity)
                }
            }
        }
        .padding(.top, 70)
        .padding(.bottom, 8)
        .contentShape(Rectangle())
        .onTapGesture {
            if store.istOffen {
                withAnimation(.interpolatingSpring(stiffness: 300, damping: 20)) {
                    store.schliesse()
                }
            }
        }
        .task(id: suchDateien) {
            await ladeInhaltsIndex(suchDateien)
        }
        .sheet(item: Binding(
            get: { store.diffAnfrage },
            set: { if $0 == nil { store.diffAnfrage = nil } }
        )) { datei in
            TimelineDiffView(datei: datei)
        }
    }

    /// true, wenn die Woche einen Suchtreffer hat (Dateiname ODER PDF-Inhalt).
    private func istSuchTreffer(_ woche: TimelineWoche) -> Bool {
        let begriff = sucheText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard begriff.isEmpty == false else { return true }
        let woerter = begriff.split(whereSeparator: \.isWhitespace).map(String.init).filter { !$0.isEmpty }
        guard woerter.isEmpty == false else { return true }
        let alle = woche.uebungen + woche.folien + woche.sonstiges
        return alle.contains { datei in
            let name = datei.name.lowercased()
            return woerter.allSatisfy { wort in
                if name.contains(wort) { return true }
                return inhaltsIndex[datei.url.path]?.contains(wort) ?? false
            }
        }
    }

    private struct SuchDatei: Hashable {
        var url: URL
        var geaendert: Date?
        var erstellt: Date?
    }

    private var suchDateien: [SuchDatei] {
        guard !sucheText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return [] }
        return wochen.flatMap { $0.uebungen + $0.folien + $0.sonstiges }.compactMap { datei in
            guard datei.url.pathExtension.lowercased() == "pdf" else { return nil }
            let werte = try? datei.url.resourceValues(forKeys: [.contentModificationDateKey, .creationDateKey])
            return SuchDatei(url: datei.url, geaendert: werte?.contentModificationDate, erstellt: werte?.creationDate)
        }
    }

    private func ladeInhaltsIndex(_ dateien: [SuchDatei]) async {
        inhaltsIndex = [:]
        guard !dateien.isEmpty else { return }
        let worker = Task.detached(priority: .utility) {
            var ergebnisse: [String: String] = [:]
            for datei in dateien {
                if Task.isCancelled { break }
                ergebnisse[datei.url.path] = SuchService.geteilt.pdfText(datei.url)?.lowercased()
            }
            return ergebnisse
        }
        let ergebnisse = await withTaskCancellationHandler {
            await worker.value
        } onCancel: {
            worker.cancel()
        }
        if !Task.isCancelled { inhaltsIndex = ergebnisse }
    }
}

private struct TimelineKopf: View {
    let kategorie: TimelineKategorie
    let anzahl: Int

    var body: some View {
        Text("\(kategorie.titel) · \(anzahl)")
            .font(.caption2.weight(.semibold))
            .foregroundStyle(.secondary)
            .help("\(anzahl) Dateien insgesamt in \(kategorie.titel)")
    }
}

private struct TimelineZeile: View {
    let woche: TimelineWoche
    let treffer: Bool
    let sucheText: String
    let inhaltsIndex: [String: String]
    let onDateiDiff: (TimelineDatei) -> Void

    @EnvironmentObject private var store: KartenFaecherStore
    @State private var isHovered = false

    private var isOffen: Bool { store.inhalt?.id.woche == woche.id }

    var body: some View {
        VStack(spacing: 0) {
            if woche.istAktuelleWoche {
                HStack {
                    Spacer().frame(width: TimelineLayout.labelBreite)
                    Rectangle()
                        .fill(Color.red.opacity(0.8))
                        .frame(height: 1)
                        .padding(.trailing, 10)
                }
            }
            
            HStack(spacing: 0) {
                Text(wocheDatumText)
                    .font(.caption2)
                    .foregroundStyle(Color.secondary)
                    .padding(.trailing, 10)
                    .frame(width: TimelineLayout.labelBreite, alignment: .trailing)

                TimelineKnoten(id: TimelineKnotenID(woche: woche.id, kategorie: .uebung), dateien: woche.uebungen, farbe: .green, abstand: woche.abstandZurVorwoche, sucheText: sucheText, inhaltsIndex: inhaltsIndex, onDateiDiff: onDateiDiff)
                    .frame(maxWidth: .infinity)
                TimelineKnoten(id: TimelineKnotenID(woche: woche.id, kategorie: .folie), dateien: woche.folien, farbe: .blue, abstand: woche.abstandZurVorwoche, sucheText: sucheText, inhaltsIndex: inhaltsIndex, onDateiDiff: onDateiDiff)
                    .frame(maxWidth: .infinity)
                TimelineKnoten(id: TimelineKnotenID(woche: woche.id, kategorie: .sonstiges), dateien: woche.sonstiges, farbe: .indigo, abstand: woche.abstandZurVorwoche, sucheText: sucheText, inhaltsIndex: inhaltsIndex, onDateiDiff: onDateiDiff)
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
            .opacity(treffer ? 1.0 : 0.2)
            .zIndex(isOffen ? 2000 : (isHovered ? 100 : 0))
        }
    }

    private var wocheDatumText: String {
        "KW \(woche.wochenNummer) · \(TimelineFormat.montagKurz(woche.montag))"
    }
}

private struct TimelineKnoten: View {
    let id: TimelineKnotenID
    let dateien: [TimelineDatei]
    let farbe: Color
    let abstand: Int
    let sucheText: String
    let inhaltsIndex: [String: String]
    let onDateiDiff: (TimelineDatei) -> Void

    @EnvironmentObject private var store: KartenFaecherStore
    @State private var isHovered = false

    private var isOffen: Bool { store.istOffen(id) }

    private var hatUpdate: Bool { dateien.contains { $0.aktualisiert } }

    var body: some View {
        ZStack {
            Color.white.opacity(0.001)

            ZStack(alignment: .top) {
                Rectangle()
                    .fill(farbe.opacity(dateien.isEmpty ? 0.18 : TimelineLayout.linienDeckkraft))
                    .frame(width: TimelineLayout.linienBreite)
                // Markierung, wenn Wochen ohne Dateien übersprungen wurden
                if abstand > 1 {
                    Capsule()
                        .fill(farbe.opacity(0.6))
                        .frame(width: 12, height: TimelineLayout.linienBreite)
                }
            }
            .frame(maxHeight: .infinity)

            if dateien.isEmpty {
                Circle()
                    .stroke(Color.secondary.opacity(0.3), lineWidth: 2)
                    .frame(width: 8, height: 8)
            } else {
                let nodeColor = hatUpdate ? D.statusRot : farbe

                Circle()
                    .fill(nodeColor)
                    .frame(width: 12, height: 12)
                    .shadow(color: nodeColor.opacity(isHovered ? 0.8 : 0.4), radius: isHovered ? 6 : 3)
                    .scaleEffect(isHovered ? 1.25 : 1.0)
                    .overlay(alignment: .topTrailing) {
                        if !dateien.isEmpty {
                            Text("+\(dateien.count)")
                                .font(.system(size: 10, weight: .bold).monospacedDigit())
                                .foregroundStyle(.white)
                                .padding(.horizontal, 5)
                                .padding(.vertical, 2)
                                .background(Color.black.opacity(0.75))
                                .clipShape(Capsule())
                                .fixedSize()
                                .offset(x: 12, y: -9)
                        }
                    }
                    .overlay {
                        if hatUpdate {
                            Image(systemName: "arrow.triangle.2.circlepath")
                                .font(.system(size: 7, weight: .bold))
                                .foregroundStyle(.white)
                        }
                    }
                    .overlay {
                        // Position im Fenster melden; der Fächer selbst hängt im
                        // Overlay der Split-View-Wurzel (darf über die Sidebar).
                        if isOffen {
                            GeometryReader { proxy in
                                Color.clear.preference(
                                    key: KnotenAnkerKey.self,
                                    value: [id: proxy.frame(in: .named(TimelineKoordinaten.fenster)).mittelpunkt]
                                )
                            }
                            .allowsHitTesting(false)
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
                            if isOffen {
                                store.schliesse()
                            } else {
                                store.oeffne(.init(
                                    id: id,
                                    dateien: dateien,
                                    farbe: farbe,
                                    inhaltsIndex: inhaltsIndex,
                                    sucheText: sucheText
                                ))
                            }
                        }
                    }
            }
        }
        .help(dateien.isEmpty ? "Keine neuen Dateien in dieser Woche" : "\(dateien.count) neue Dateien in dieser Woche")
        .zIndex((isHovered || isOffen) ? 100 : 0)
    }
}

/// Der aufgefächerte Kartenstapel. Wird im Overlay der Split-View-Wurzel
/// gerendert, damit er über die Seitenleiste hinausragen kann.
struct KartenFaecher: View {
    let dateien: [TimelineDatei]
    let farbe: Color
    let sucheText: String
    let inhaltsIndex: [String: String]
    let onDateiDiff: (TimelineDatei) -> Void

    @Binding var isExpanded: Bool

    @State private var hoveredIndex: Int? = nil
    @State private var hoverTask: Task<Void, Never>? = nil
    @State private var quickLookURL: URL? = nil

    var body: some View {
        let count = dateien.count
        let stepX = min(30.0, 220.0 / Double(max(1, count - 1)))
        let totalX = stepX * Double(count - 1)
        let hitWidth = CGFloat(totalX) + 120.0

        ZStack {
            Color.white.opacity(0.001)
                .frame(width: hitWidth, height: 240)
                .offset(y: -70)
                .onTapGesture {
                    withAnimation(.interpolatingSpring(stiffness: 300, damping: 20)) {
                        isExpanded = false
                    }
                }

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
                let hoverAktiv = hoveredIndex == nil ? false : true
                let pushX: Double = hoverAktiv == false ? 0 : (focusAbstand < 0 ? -45 - Double(abs(focusAbstand)) * 4 : (focusAbstand > 0 ? 45 + Double(abs(focusAbstand)) * 4 : 0))
                let pushAngle: Double = hoverAktiv == false ? 0 : (focusAbstand < 0 ? -15 : (focusAbstand > 0 ? 15 : -baseAngle))
                let pushY: Double = hoverAktiv == false ? 0 : (focusAbstand == 0 ? -25 : 10)
                let zIdx: Double = hoverAktiv == false ? Double(index) : (focusAbstand < 0 ? Double(index) : (focusAbstand > 0 ? Double(count - index) : 1000))

                TimelineDateiKarte(datei: datei, farbe: farbe, isFocused: isFocused, onDateiDiff: onDateiDiff)
                    .rotationEffect(.degrees(baseAngle + pushAngle), anchor: .bottom)
                    .offset(x: baseX + pushX, y: yArc + pushY)
                    .zIndex(zIdx)
                    .opacity(istSuchTreffer(datei) ? 1.0 : 0.15)
                    .animation(.easeInOut(duration: 0.15), value: sucheText)
            }
            
            Button("") {
                if let idx = hoveredIndex {
                    quickLookURL = dateien[idx].url
                }
            }
            .keyboardShortcut(.space, modifiers: [])
            .opacity(0)
        }
        .quickLookPreview($quickLookURL)
        .onContinuousHover(coordinateSpace: .local) { phase in
            switch phase {
            case .active(let location):
                hoverTask?.cancel()
                let percentage = location.x / hitWidth
                var targetIndex = Int(percentage * CGFloat(count))
                targetIndex = max(0, min(count - 1, targetIndex))

                if hoveredIndex == targetIndex { } else {
                    withAnimation(.interpolatingSpring(stiffness: 350, damping: 25)) {
                        hoveredIndex = targetIndex
                    }
                }
            case .ended:
                hoverTask = Task { @MainActor in
                    try? await Task.sleep(nanoseconds: 200_000_000)
                    guard Task.isCancelled == false else { return }
                    withAnimation(.interpolatingSpring(stiffness: 350, damping: 25)) {
                        hoveredIndex = nil
                    }
                }
            }
        }
    }

    /// true, wenn die Karte dem Suchbegriff entspricht (Dateiname ODER PDF-Inhalt).
    private func istSuchTreffer(_ datei: TimelineDatei) -> Bool {
        let begriff = sucheText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard begriff.isEmpty == false else { return true }
        let woerter = begriff.split(whereSeparator: \.isWhitespace).map(String.init).filter { !$0.isEmpty }
        guard woerter.isEmpty == false else { return true }
        let name = datei.name.lowercased()
        return woerter.allSatisfy { wort in
            if name.contains(wort) { return true }
            return inhaltsIndex[datei.url.path]?.contains(wort) ?? false
        }
    }
}

private struct TimelineDateiKarte: View {
    let datei: TimelineDatei
    let farbe: Color
    let isFocused: Bool
    let onDateiDiff: (TimelineDatei) -> Void

    @State private var thumbnail: NSImage? = nil
    @State private var isHovered = false

    var body: some View {
        VStack(spacing: 0) {
            ZStack {
                Rectangle().fill(D.zeile)
                if let thumbnail = thumbnail {
                    Image(nsImage: thumbnail)
                        .resizable()
                        .scaledToFit()
                } else {
                    Image(systemName: datei.name.lowercased().hasSuffix(".pdf") ? "doc.richtext.fill" : "doc.fill")
                        .resizable()
                        .scaledToFit()
                        .frame(width: 32, height: 32)
                        .symbolRenderingMode(.hierarchical)
                        .foregroundStyle(farbe)
                }
            }
            .frame(height: 95)
            .clipShape(RoundedRectangle(cornerRadius: 6))
            .padding(4)
            .overlay(alignment: .topLeading) {
                if datei.istNeu {
                    Circle()
                        .fill(D.akzent)
                        .frame(width: 8, height: 8)
                        .offset(x: 8, y: 8)
                }
            }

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
                .fill(D.flaecheKarte)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 8)
                .strokeBorder(isFocused ? D.akzent.opacity(0.6) : D.randKarte, lineWidth: 1)
        )
        .overlay(alignment: .topTrailing) {
            if datei.aktualisiert {
                Button {
                    onDateiDiff(datei)
                } label: {
                    HStack(spacing: 3) {
                        Image(systemName: "arrow.left.arrow.right.square")
                            .font(.system(size: 8, weight: .semibold))
                        Text("Änderungen")
                            .font(.system(size: 8.5, weight: .semibold))
                    }
                    .foregroundStyle(.white)
                    .padding(.horizontal, 5)
                    .padding(.vertical, 3)
                    .background(D.statusRot.opacity(0.9))
                    .clipShape(Capsule())
                }
                .buttonStyle(.plain)
                .padding(.top, 4)
                .padding(.trailing, 4)
                .help("Datei wurde aktualisiert – Klick: Änderungen anzeigen")
            }
        }
        .scaleEffect(isFocused ? 1.25 : (isHovered ? 1.08 : 1.0), anchor: .bottom)
        .onHover { hover in
            withAnimation(.easeOut(duration: 0.18)) {
                isHovered = hover
            }
        }
        .zIndex(isHovered || isFocused ? 1 : 0)
        .onDrag { NSItemProvider(object: datei.url as NSURL) }
        .onTapGesture {
            NSWorkspace.shared.open(datei.url)
        }
        .contextMenu {
            Button("Öffnen") {
                NSWorkspace.shared.open(datei.url)
            }
            if datei.aktualisiert {
                Button("Änderungen anzeigen") {
                    onDateiDiff(datei)
                }
            }
            Button("Im Finder zeigen") {
                NSWorkspace.shared.activateFileViewerSelecting([datei.url])
            }
            Button("Pfad kopieren") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(datei.url.path, forType: .string)
            }
            if #available(macOS 13.0, *) {
                ShareLink(item: datei.url)
            }
        }
        .task {
            thumbnail = await generiereThumbnail(fuer: datei.url)
        }
    }

    private func generiereThumbnail(fuer url: URL) async -> NSImage? {
        guard url.pathExtension.lowercased() == "pdf" else { return nil }
        return await Task.detached(priority: .userInitiated) {
            guard let doc = PDFDocument(url: url) else { return nil }
            guard let page = doc.page(at: 0) else { return nil }
            let bounds = page.bounds(for: .mediaBox)
            let scale = 200.0 / max(bounds.height, 1)
            let targetSize = CGSize(width: bounds.width * scale, height: bounds.height * scale)
            return page.thumbnail(of: targetSize, for: .mediaBox)
        }.value
    }
}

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
