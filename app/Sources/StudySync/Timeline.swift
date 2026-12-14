import Foundation
import SwiftUI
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

    var version: Int {
        guard let letzteVersion = backups.first else { return 1 }
        return TimelineScanner.versionNummer(letzteVersion.lastPathComponent) + 1
    }
}

/// Eine Woche im Semester-Verlauf (ISO-Kalenderwoche).
struct TimelineWoche: Identifiable {
    let id: Int
    let montag: Date

    var uebungen: [TimelineDatei] = []
    var folien: [TimelineDatei] = []
    var sonstiges: [TimelineDatei] = []

    func dateien(_ kategorie: TimelineKategorie) -> [TimelineDatei] {
        switch kategorie {
        case .uebung: return uebungen
        case .folie: return folien
        case .sonstiges: return sonstiges
        }
    }
}

enum TimelineKategorie: CaseIterable {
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
        let blaetter = scanneOrdner(ordner, kategorie: .uebung).compactMap { datei -> (datei: TimelineDatei, nummer: Int)? in
            let relativ = relativpfad(datei.url, unterhalb: ordner)
            guard istUebungsblatt(datei, relativpfad: relativ) else { return nil }
            let nummer = TerminExtraktor.blattAus(quelle: datei.name)
                ?? TerminExtraktor.wocheAus(quelle: relativ) ?? -1
            return (datei, nummer)
        }
        return blaetter.max { links, rechts in
            (links.nummer, links.datei.datum, links.datei.url.path) < (rechts.nummer, rechts.datei.datum, rechts.datei.url.path)
        }?.datei.url
    }

    static func letzteFolie(fach: Fach, fachOrdner: URL) -> URL? {
        let ordner = fachOrdner.appendingPathComponent(ordnerName(fach, .folie)).resolvingSymlinksInPath()
        return scanneOrdner(ordner, kategorie: .folie).max { links, rechts in
            (links.datum, links.url.path) < (rechts.datum, rechts.url.path)
        }?.url
    }

    static func istUebungsblatt(_ datei: TimelineDatei, relativpfad: String) -> Bool {
        let formate: Set<String> = ["pdf", "docx", "doc", "odt"]
        let bearbeitet = #"lösung|loesung|solution|(?:^|[^\p{L}])(?:sol|abgaben?|bearbeitung)(?:[^\p{L}]|$)"#
        return datei.kategorie == .uebung && formate.contains(datei.url.pathExtension.lowercased())
            && originalName(datei.name) == nil
            && relativpfad.precomposedStringWithCanonicalMapping.range(
                of: bearbeitet, options: [.regularExpression, .caseInsensitive]
            ) == nil
            && (TerminExtraktor.blattAus(quelle: datei.name) != nil || TerminExtraktor.istUebungsBlatt(datei.name))
    }

    static func relativpfad(_ datei: URL, unterhalb ordner: URL) -> String {
        let pfad = datei.resolvingSymlinksInPath().path
        let prefix = ordner.resolvingSymlinksInPath().path + "/"
        return pfad.hasPrefix(prefix) ? String(pfad.dropFirst(prefix.count)) : datei.lastPathComponent
    }

    /// Auch Altbestand wird beim ersten Scan aus den vorhandenen Dateidaten übernommen.
    static func scan(root: URL, ordner: [TimelineKategorie: String] = [:],
                     zusatzOrdner: [String] = [], datumSpeicher: URL? = nil) -> [TimelineWoche] {
        let kategorien = TimelineKategorie.allCases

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

        return buckete.keys.compactMap { id -> TimelineWoche? in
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
        }.sorted { $0.id < $1.id }
    }

    private static func dateigruppe(_ datei: TimelineDatei) -> String {
        "\(datei.kategorie.ordnerName)/\(datei.name)"
    }

    static func fachOrdner(fach: Fach, engine: EngineClient) -> URL {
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

    static func versionNummer(_ name: String) -> Int {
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
