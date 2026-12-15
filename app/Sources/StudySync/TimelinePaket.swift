import AppKit
import PDFKit

enum TimelineFolienAuswahl: String, CaseIterable {
    case alle = "Alle"
    case annotiert = "Annotiert"
    case unannotiert = "Unannotiert"

    func zeigt(_ datei: TimelineDatei) -> Bool {
        switch self {
        case .alle: return true
        case .annotiert: return datei.istAnnotierteFolie
        case .unannotiert: return !datei.istAnnotierteFolie
        }
    }
}

private extension TimelineDatei {
    var istAnnotierteFolie: Bool {
        let titel = url.deletingPathExtension().lastPathComponent.precomposedStringWithCanonicalMapping
        let ausschluss = #"(?<!\p{L})(?:nicht|not|ohne|without)[\s_-]+(?:annotiert|annotated|kommentiert|anmerkungen|notizen|annotations|notes)"#
        let markierung = #"(?<!\p{L})(?:annotiert|annotated|kommentiert|mit[\s_-]+(?:anmerkungen|notizen)|with[\s_-]+(?:annotations|notes))"#
        let optionen: String.CompareOptions = [.regularExpression, .caseInsensitive]
        return titel.range(of: ausschluss, options: optionen) == nil
            && titel.range(of: markierung, options: optionen) != nil
    }
}

struct TimelineBeilage: Identifiable {
    let datei: TimelineDatei
    let groesse: String
    var id: URL { datei.id }

    init(_ datei: TimelineDatei) {
        self.datei = datei
        let bytes = try? datei.url.resourceValues(forKeys: [.fileSizeKey]).fileSize
        self.groesse = bytes.map { ByteCountFormatter.string(fromByteCount: Int64($0), countStyle: .file) } ?? "–"
    }
}

struct TimelinePaket: Identifiable {
    enum ID: Hashable {
        case woche(TimelineKategorie, Int)
        case kapitel(Int)
    }

    private struct Inhalt {
        let hauptdatei: TimelineDatei
        let beilagen: [TimelineBeilage]
        let vorschau: NSImage?

        init(hauptdatei: TimelineDatei, beilagen: [TimelineBeilage], vorschauLaden: Bool) {
            self.hauptdatei = hauptdatei
            self.beilagen = beilagen
            // Die Insel baut die Pakete für alle Fächer auf einmal und lädt die
            // Vorschaubilder erst, wenn eine Karte sichtbar wird.
            vorschau = vorschauLaden ? TimelineVorschauen.bild(hauptdatei.url) : nil
        }
    }

    let id: ID
    let uebungsquelle: String?
    let blatt: Int?
    let blattnummern: [Int?]
    let titel: String
    private var inhalt: Inhalt
    private let folienVarianten: [TimelineFolienAuswahl: Inhalt]

    var hauptdatei: TimelineDatei { inhalt.hauptdatei }
    var beilagen: [TimelineBeilage] { inhalt.beilagen }
    var vorschau: NSImage? { inhalt.vorschau }
    var kategorie: TimelineKategorie { hauptdatei.kategorie }
    var hatAnnotierteFolien: Bool { folienVarianten[.annotiert] != nil }
    var blattAnzahl: Int { blattnummern.count }
    var hatUpdate: Bool { hauptdatei.aktualisiert || beilagen.contains { $0.datei.aktualisiert } }
    var kalenderwoche: Int? {
        guard case .woche(_, let woche) = id else { return nil }
        return woche % 100
    }

    func mitFolienauswahl(_ auswahl: TimelineFolienAuswahl) -> Self? {
        guard kategorie == .folie, auswahl != .alle else { return self }
        if auswahl == .unannotiert && !hatAnnotierteFolien { return self }
        guard let inhalt = folienVarianten[auswahl] else { return nil }
        var paket = self
        paket.inhalt = inhalt
        return paket
    }

    static func gruppiere(
        _ wochen: [TimelineWoche], uebungsordner: URL, syncDateipfade: Set<String> = [],
        folienNachKapitel: Bool = true, vorschauLaden: Bool = true
    ) -> [Self] {
        let wochenDateien = wochen.flatMap { woche in
            TimelineKategorie.allCases.flatMap { kategorie in
                woche.dateien(kategorie).map { (woche: woche.id, datei: $0) }
            }
        }
        let dateien = wochenDateien.map(\.datei)
        let quellen = Dictionary(uniqueKeysWithValues: dateien.filter { $0.kategorie == .uebung }.map {
            ($0.id, TimelineScanner.relativpfad($0.url, unterhalb: uebungsordner))
        })
        let pdfNachPfad = Dictionary(grouping: dateien.filter { $0.url.pathExtension.lowercased() == "pdf" }) {
            $0.url.deletingPathExtension()
        }
        let blattKandidaten = dateien.filter {
            guard let quelle = quellen[$0.id] else { return false }
            return TimelineScanner.istUebungsblatt($0, relativpfad: quelle)
                && quelle.range(of: beilagenMuster, options: [.regularExpression, .caseInsensitive]) == nil
        }
        let syncIDs = Set(dateien.lazy.filter { syncDateipfade.contains($0.url.standardizedFileURL.path) }.map(\.id))
        let syncBlaetter = mitPDFVorrang(blattKandidaten.filter { syncIDs.contains($0.id) })
        var blattVerknuepfungen = lokaleBeilagen(dateien, quellen: quellen, syncBlaetter: syncBlaetter,
                                                syncIDs: syncIDs)
        let blaetter = mitPDFVorrang(blattKandidaten.filter { blattVerknuepfungen[$0.id] == nil })
        let blattIDs = Set(blaetter.map(\.id))
        let blattnummern = Dictionary(grouping: blaetter) { TerminExtraktor.blattAus(quelle: $0.name) }
        let blattOrdner = Dictionary(grouping: blaetter) { wochenordner(quellen[$0.id]) }
        for datei in dateien where !blattIDs.contains(datei.id) && blattVerknuepfungen[datei.id] == nil {
            if Task.isCancelled { return [] }
            blattVerknuepfungen[datei.id] = anhangZuBlatt(
                datei, quelle: quellen[datei.id], nummern: blattnummern, ordner: blattOrdner
            )?.id
        }
        var beilagen: [URL: [TimelineDatei]] = [:]
        var hauptdateien: [(woche: Int, datei: TimelineDatei)] = []
        for (woche, datei) in wochenDateien {
            if Task.isCancelled { return [] }
            let pdf = pdfNachPfad[datei.url.deletingPathExtension()]?.einziges
            if let ziel = blattVerknuepfungen[datei.id] {
                beilagen[ziel, default: []].append(datei)
            } else if !blattIDs.contains(datei.id), let pdf, pdf.id != datei.id, pdf.kategorie == datei.kategorie {
                let ziel = blattVerknuepfungen[pdf.id] ?? pdf.id
                beilagen[ziel, default: []].append(datei)
            } else {
                hauptdateien.append((woche, datei))
            }
        }

        let kapitel = Dictionary(uniqueKeysWithValues: hauptdateien.compactMap { _, datei -> (URL, TimelineFolienKapitel)? in
            guard folienNachKapitel, datei.kategorie == .folie,
                  let kapitel = TimelineFolienKapitel(datei) else { return nil }
            return (datei.id, kapitel)
        })
        let gruppen = Dictionary(grouping: hauptdateien) { woche, datei -> ID in
            if let kapitel = kapitel[datei.id] { return .kapitel(kapitel.nummer) }
            return .woche(datei.kategorie, woche)
        }.mapValues { $0.map(\.datei) }

        var pakete: [Self] = []
        for (id, gruppe) in gruppen {
            if Task.isCancelled { return [] }
            let blaetterImPaket = gruppe.filter { blattIDs.contains($0.id) }
            let hauptdatei: TimelineDatei
            let titel: String
            let anhaenge: [TimelineDatei]
            switch id {
            case .woche(_, let woche):
                let kandidaten = blaetterImPaket.isEmpty ? gruppe : blaetterImPaket
                hauptdatei = kandidaten.sorted(by: vorschauZuerst)[0]
                let nummer = blattIDs.contains(hauptdatei.id) ? TerminExtraktor.blattAus(quelle: hauptdatei.name) : nil
                titel = nummer.map { "Blatt \($0)" } ?? "KW \(woche % 100)"
                anhaenge = gruppe.flatMap { (beilagen[$0.id] ?? []) + ($0.id == hauptdatei.id ? [] : [$0]) }
                    .sorted(by: nameZuerst)
            case .kapitel(let nummer):
                let sortiert = gruppe.sorted { links, rechts in
                    TimelineFolienKapitel.reihenfolge(links, rechts, kapitel: kapitel)
                }
                hauptdatei = sortiert.first { kapitel[$0.id]?.annotiert == false } ?? sortiert[0]
                titel = "Kapitel \(nummer)"
                anhaenge = sortiert.flatMap { ($0.id == hauptdatei.id ? [] : [$0]) + (beilagen[$0.id] ?? []).sorted(by: nameZuerst) }
            }
            let quelle = blattIDs.contains(hauptdatei.id) ? quellen[hauptdatei.id] : nil
            let nummer = quelle.flatMap { _ in TerminExtraktor.blattAus(quelle: hauptdatei.name) }
            let beilagen = anhaenge.map(TimelineBeilage.init)
            pakete.append(Self(
                id: id,
                uebungsquelle: quelle,
                blatt: nummer,
                blattnummern: blaetterImPaket.map { TerminExtraktor.blattAus(quelle: $0.name) },
                titel: titel,
                inhalt: Inhalt(hauptdatei: hauptdatei, beilagen: beilagen, vorschauLaden: vorschauLaden),
                folienVarianten: folienVarianten(hauptdatei: hauptdatei, beilagen: beilagen,
                                                 vorschauLaden: vorschauLaden)
            ))
        }
        return pakete.sorted { links, rechts in
            switch (links.id, rechts.id) {
            case (.kapitel(let a), .kapitel(let b)): return a < b
            case (.kapitel, .woche): return true
            case (.woche, .kapitel): return false
            case (.woche, .woche): return neuerZuerst(links.hauptdatei, rechts.hauptdatei)
            }
        }
    }

    private static func mitPDFVorrang(_ dateien: [TimelineDatei]) -> [TimelineDatei] {
        let pdfs = Set(dateien.filter { $0.url.pathExtension.lowercased() == "pdf" }
            .map { $0.url.deletingPathExtension() })
        return dateien.filter {
            $0.url.pathExtension.lowercased() == "pdf" || !pdfs.contains($0.url.deletingPathExtension())
        }
    }

    private static func lokaleBeilagen(
        _ dateien: [TimelineDatei], quellen: [URL: String], syncBlaetter: [TimelineDatei], syncIDs: Set<URL>
    ) -> [URL: URL] {
        guard !syncBlaetter.isEmpty else { return [:] }
        let blattPfadeOhneEndung = Set(syncBlaetter.map { $0.url.deletingPathExtension().path })
        let originale = syncBlaetter.filter { datei in
            // Bei „Blatt2.pdf“ und „Blatt2 (1).pdf“ ist der Basisname das Ziel für die Beilage.
            let pfad = datei.url.deletingPathExtension().path
            let basis = pfad.replacingOccurrences(of: #" \(\d+\)$"#, with: "", options: .regularExpression)
            return basis == pfad || !blattPfadeOhneEndung.contains(basis)
        }
        let nummern = Dictionary(grouping: originale) { TerminExtraktor.blattAus(quelle: $0.name) }
        let ordner = Dictionary(grouping: originale) { wochenordner(quellen[$0.id]) }
        var verknuepfungen: [URL: URL] = [:]
        for datei in dateien {
            guard let quelle = quellen[datei.id], !syncIDs.contains(datei.id) else { continue }
            verknuepfungen[datei.id] = anhangZuBlatt(datei, quelle: quelle, nummern: nummern, ordner: ordner)?.id
        }
        return verknuepfungen
    }

    private static func folienVarianten(
        hauptdatei: TimelineDatei, beilagen: [TimelineBeilage], vorschauLaden: Bool
    ) -> [TimelineFolienAuswahl: Inhalt] {
        guard hauptdatei.kategorie == .folie,
              hauptdatei.istAnnotierteFolie || beilagen.contains(where: { $0.datei.istAnnotierteFolie }) else { return [:] }
        let dateien = [TimelineBeilage(hauptdatei)] + beilagen
        let (mit, ohne) = dateien.reduce(into: ([TimelineBeilage](), [TimelineBeilage]())) { gruppen, datei in
            if datei.datei.istAnnotierteFolie {
                gruppen.0.append(datei)
            } else {
                gruppen.1.append(datei)
            }
        }
        var varianten: [TimelineFolienAuswahl: Inhalt] = [:]
        for (auswahl, dateien) in [(TimelineFolienAuswahl.annotiert, mit), (.unannotiert, ohne)] {
            if let erste = dateien.first {
                varianten[auswahl] = Inhalt(hauptdatei: erste.datei, beilagen: Array(dateien.dropFirst()),
                                            vorschauLaden: vorschauLaden)
            }
        }
        return varianten
    }

    private static func anhangZuBlatt(
        _ datei: TimelineDatei, quelle: String?,
        nummern: [Int?: [TimelineDatei]], ordner: [String?: [TimelineDatei]]
    ) -> TimelineDatei? {
        let name = datei.url.deletingPathExtension().lastPathComponent
        let verweise = blattverweise(name)
        if let nummer = verweise.einziges {
            let kandidaten = nummern[nummer] ?? []
            if let blatt = kandidaten.einziges { return blatt }
            if let woche = wochenordner(quelle) {
                let ids = Set((ordner[woche] ?? []).map(\.id))
                return kandidaten.filter { ids.contains($0.id) }.einziges
            }
        }
        guard verweise.isEmpty, let woche = wochenordner(quelle) else { return nil }
        return ordner[woche]?.einziges
    }

    private static let verweisMuster = try! NSRegularExpression(
        pattern: #"(?i)(?:^|[^\p{L}])(?:übungsblatt|uebungsblatt|ueblatt|blatt|übung|uebung|exercise|sheet|assignment|aufgabe|homework|hw|serie|lab|problem|solution|lösung|loesung)[\s_-]*(\d{1,2})(?!\d)"#
    )
    private static let beilagenMuster = #"(?:^|[^\p{L}])(?:hinweise?|hints?|anleitung|anh[aä]nge?|beilagen?|attachments?|zusatzmaterial|starter)(?:$|[^\p{L}])"#

    private static func blattverweise(_ name: String) -> [Int] {
        let name = name.precomposedStringWithCanonicalMapping
        let treffer = verweisMuster.matches(in: name, range: NSRange(name.startIndex..., in: name))
        return Array(Set(treffer.compactMap { treffer in
            Range(treffer.range(at: 1), in: name).flatMap { Int(name[$0]) }
        }))
    }

    private static func wochenordner(_ quelle: String?) -> String? {
        guard let quelle, let trennung = quelle.firstIndex(of: "/") else { return nil }
        let ordner = String(quelle[..<trennung])
        return TerminExtraktor.wocheAus(quelle: ordner) == nil ? nil : ordner
    }

    private static func neuerZuerst(_ links: TimelineDatei, _ rechts: TimelineDatei) -> Bool {
        if links.datum != rechts.datum { return links.datum > rechts.datum }
        let vergleich = links.name.localizedStandardCompare(rechts.name)
        if vergleich != .orderedSame { return vergleich == .orderedDescending }
        return links.url.path < rechts.url.path
    }

    private static func vorschauZuerst(_ links: TimelineDatei, _ rechts: TimelineDatei) -> Bool {
        let linksPDF = links.url.pathExtension.lowercased() == "pdf"
        let rechtsPDF = rechts.url.pathExtension.lowercased() == "pdf"
        if linksPDF != rechtsPDF { return linksPDF }
        return neuerZuerst(links, rechts)
    }

    private static func nameZuerst(_ links: TimelineDatei, _ rechts: TimelineDatei) -> Bool {
        let vergleich = links.name.localizedStandardCompare(rechts.name)
        return vergleich == .orderedSame ? links.url.path < rechts.url.path : vergleich == .orderedAscending
    }
}

private struct TimelineFolienKapitel {
    let nummer: Int
    let abschnitt: [Int]
    let teil: Int?
    let annotiert: Bool
    let kopie: Bool

    private static let kapitelMuster = #/(?i)^(?:kapitel|kap\.?|chapter)[\s_-]*(\d{1,3})((?:\.\d{1,3})*)(?!\d)/#
    private static let teilMuster = #/(?i)(?:^|[^\p{L}])(?:teil|part)[\s_-]*(\d{1,3})(?!\d)/#

    init?(_ datei: TimelineDatei) {
        let name = datei.url.deletingPathExtension().lastPathComponent.precomposedStringWithCanonicalMapping
        guard let treffer = name.prefixMatch(of: Self.kapitelMuster),
              let nummer = Int(treffer.1) else { return nil }
        self.nummer = nummer
        abschnitt = treffer.2.split(separator: ".").compactMap { Int($0) }
        let rest = name[treffer.range.upperBound...]
        teil = rest.firstMatch(of: Self.teilMuster).flatMap { Int($0.1) }
        annotiert = datei.istAnnotierteFolie
        kopie = rest.range(of: #"\s*\(\d+\)$"#, options: .regularExpression) != nil
    }

    static func reihenfolge(_ links: TimelineDatei, _ rechts: TimelineDatei, kapitel: [URL: Self]) -> Bool {
        if let a = kapitel[links.id], let b = kapitel[rechts.id] {
            if a.abschnitt != b.abschnitt { return a.abschnitt.lexicographicallyPrecedes(b.abschnitt) }
            if a.teil != b.teil { return (a.teil ?? 0) < (b.teil ?? 0) }
            if a.annotiert != b.annotiert { return !a.annotiert }
            if a.kopie != b.kopie { return !a.kopie }
        }
        let vergleich = links.name.localizedStandardCompare(rechts.name)
        return vergleich == .orderedSame ? links.url.path < rechts.url.path : vergleich == .orderedAscending
    }
}

private extension Array {
    var einziges: Element? { count == 1 ? first : nil }
}

enum TimelineVorschauen {
    private static let cache: NSCache<NSString, NSImage> = {
        let cache = NSCache<NSString, NSImage>()
        cache.totalCostLimit = 48 * 1024 * 1024
        return cache
    }()

    static func bild(_ url: URL, maximaleKante: CGFloat = 560) -> NSImage? {
        guard url.pathExtension.lowercased() == "pdf" else { return nil }
        let attribute = try? FileManager.default.attributesOfItem(atPath: url.path)
        let mtime = (attribute?[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0
        let inode = (attribute?[.systemFileNumber] as? NSNumber)?.uint64Value ?? 0
        let groesse = (attribute?[.size] as? NSNumber)?.uint64Value ?? 0
        let schluessel = "\(url.path)#\(mtime)#\(inode)#\(groesse)#\(Int(maximaleKante))" as NSString
        if let bild = cache.object(forKey: schluessel) { return bild }

        return autoreleasepool {
            guard let dokument = PDFDocument(url: url),
                  let seite = dokument.page(at: 0) else { return nil }
            let box = seite.bounds(for: .cropBox)
            guard box.width > 0, box.height > 0 else { return nil }
            let faktor = maximaleKante / max(box.width, box.height)
            let ziel = CGSize(width: max(1, box.width * faktor), height: max(1, box.height * faktor))
            let bild = seite.thumbnail(of: ziel, for: .cropBox)
            if attribute != nil {
                cache.setObject(bild, forKey: schluessel, cost: Int(ziel.width * ziel.height * 4))
            }
            return bild
        }
    }
}

struct TimelineFrist {
    let datum: Date
    let ganztags: Bool

    static func zuordnen(pakete: [TimelinePaket], termine: [DashboardTermin]) -> [TimelinePaket.ID: Self] {
        let termineNachQuelle = Dictionary(grouping: termine) { $0.quelle.precomposedStringWithCanonicalMapping }
        return Dictionary(uniqueKeysWithValues: pakete.compactMap { paket in
            guard let quelle = paket.uebungsquelle?.precomposedStringWithCanonicalMapping,
                  let termin = termineNachQuelle[quelle]?.einziges else { return nil }
            return (paket.id, Self(datum: termin.datum, ganztags: termin.ganztags))
        })
    }

    func istUeberfaellig(jetzt: Date, kalender: Calendar) -> Bool {
        ganztags ? kalender.startOfDay(for: datum) < kalender.startOfDay(for: jetzt) : datum <= jetzt
    }
}
