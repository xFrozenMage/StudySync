import Foundation

/// Ein Paket (Hauptdatei + Beilagen) aus den Fachordnern, wie es die Insel
/// anzeigt – dieselbe Gruppierung wie im Hauptfenster, nur mit Fach-Etikett.
struct DynamicIslandPaket: Identifiable {
    struct ID: Hashable {
        let fachId: Int
        let paket: TimelinePaket.ID
        let pfad: String
    }

    let id: ID
    let paket: TimelinePaket
    let fachId: Int
    let fachName: String

    init(paket: TimelinePaket, fachId: Int, fachName: String) {
        self.paket = paket
        self.fachId = fachId
        self.fachName = fachName
        self.id = ID(fachId: fachId, paket: paket.id, pfad: paket.hauptdatei.url.path)
    }

    var dateienAnzahl: Int { 1 + paket.beilagen.count }

    /// Sucht in Titel, Hauptdatei, Beilagen und Fachnamen.
    func passt(_ woerter: [Substring]) -> Bool {
        guard !woerter.isEmpty else { return true }
        let text = ([paket.titel, paket.hauptdatei.name, fachName]
            + paket.beilagen.map(\.datei.name))
            .joined(separator: " ")
            .lowercased()
        return woerter.allSatisfy { text.contains($0) }
    }
}

/// Scannt die Zielordner aller Fächer für die Dateien-Ansicht der Insel.
///
/// Der Scan läuft abseits des Hauptthreads: `TimelineScanner` liest Ordner und
/// bildet bei Namensdopplungen Hashes. Das kann bei einem großen Semester
/// dauern und würde die Insel sonst beim Öffnen sichtbar blockieren. Das
/// Ergebnis bleibt erhalten, bis der Nutzer aktualisiert – so ist der zweite
/// Aufruf von ⌥D sofort da. Vorschaubilder werden bewusst nicht mitgebaut:
/// Sie entstehen erst, wenn eine Karte sichtbar wird.
@MainActor
final class DateienIndexStore: ObservableObject {
    @Published private(set) var pakete: [DynamicIslandPaket] = []
    @Published private(set) var laedt = false
    @Published var fehler: String?

    private var geladen = false
    private var letzteKennung: [Int] = []

    func aktualisiere(faecher: [Fach], engine: EngineClient, erzwingen: Bool = false) async {
        guard !laedt else { return }
        let kennung = faecher.map(\.id)
        // Kommt später ein Fach dazu (Konfiguration lädt asynchron), reicht der
        // einmalige Scan nicht mehr – dann neu scannen, ohne dass jemand
        // „Aktualisieren“ drücken muss.
        guard erzwingen || !geladen || kennung != letzteKennung else { return }
        guard !faecher.isEmpty else { return }
        laedt = true
        fehler = nil

        let syncPfade = engine.synchronisierteDateipfade()
        let ergebnis = await Task.detached(priority: .utility) { () -> [DynamicIslandPaket] in
            var gefunden: [DynamicIslandPaket] = []
            for fach in faecher {
                let wochen = TimelineScanner.scan(fach: fach, engine: engine)
                let ordner = TimelineScanner.fachOrdner(fach: fach, engine: engine)
                    .appendingPathComponent(fach.ziel["uebung"] ?? "Uebungen")
                let pakete = TimelinePaket.gruppiere(
                    wochen,
                    uebungsordner: ordner,
                    syncDateipfade: syncPfade,
                    folienNachKapitel: true,
                    vorschauLaden: false
                )
                gefunden += pakete.map {
                    DynamicIslandPaket(paket: $0, fachId: fach.id, fachName: fach.name)
                }
            }
            return gefunden
        }.value

        pakete = ergebnis
        geladen = true
        letzteKennung = kennung
        laedt = false
    }

    /// Nach dem Einsortieren einer Datei: erst einen laufenden Scan abwarten,
    /// dann erneut einlesen. Ohne das Warten würde `aktualisiere` den Aufruf
    /// verwerfen, weil `laedt` noch true ist – die neue Datei fehlte dann.
    func aktualisiereNachAblage(faecher: [Fach], engine: EngineClient) async {
        while laedt {
            do {
                try await Task.sleep(nanoseconds: 100_000_000)
            } catch {
                return
            }
        }
        await aktualisiere(faecher: faecher, engine: engine, erzwingen: true)
    }
}
