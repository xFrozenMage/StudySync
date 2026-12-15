import AppKit
import Foundation

/// Ein Eintrag der Datei-Ablage der dynamischen Insel.
///
/// Die Datei selbst liegt im App-Support-Ordner; `dateiname` ist ihr Name
/// dort. `name` ist der Name, den der Nutzer sieht – bei einem Namenskonflikt
/// wird die Kopie umnummeriert („Skript 2.pdf“), und dann soll auch die Liste
/// den neuen Namen zeigen, sonst öffnet ein Klick scheinbar die falsche Datei.
struct AblageEintrag: Codable, Identifiable, Equatable {
    let id: UUID
    var name: String
    var dateiname: String
    var hinzugefuegt: Date
    var groesse: Int64
}

/// Ablage für Dateien, die man „kurz mal“ braucht.
///
/// Die abgelegten Dateien werden in den App-Support-Ordner kopiert, nicht
/// verlinkt: Originale dürfen verschoben oder gelöscht werden, ohne dass die
/// Ablage ins Leere zeigt. Ein JSON-Index hält Reihenfolge und Metadaten; die
/// Dateien selbst sind die Wahrheit – fehlt eine, fällt sie beim Laden raus.
@MainActor
final class AblageStore: ObservableObject {
    @Published private(set) var eintraege: [AblageEintrag] = []
    /// Letzte Rückmeldung, z. B. wenn eine Datei nicht kopiert werden konnte.
    @Published var meldung: String?

    let ordner: URL
    private let indexDatei: URL
    private let fm = FileManager.default

    init(ordner: URL = AblageStore.standardOrdner) {
        self.ordner = ordner
        indexDatei = ordner.appendingPathComponent("ablage.json")
        try? fm.createDirectory(at: ordner, withIntermediateDirectories: true)
        lade()
    }

    nonisolated static var standardOrdner: URL {
        FileManager.default
            .urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("StudySync", isDirectory: true)
            .appendingPathComponent("Ablage", isDirectory: true)
    }

    /// Bundle-Kennung der Teilen-Erweiterung. Sie bestimmt den Sandbox-Container,
    /// in dem die Erweiterung ihre Dateien hinterlegt.
    nonisolated static let teilenKennung = "de.studysync.ablage-share"

    /// Ordner, über die die Teilen-Erweiterung Dateien an die App übergibt.
    ///
    /// Die Erweiterung darf nur in ihren eigenen Container schreiben, deshalb
    /// ist der erste Pfad der Regelfall. Der zweite deckt den Fall ab, dass die
    /// Erweiterung ohne Sandbox läuft – dann ist `NSHomeDirectory()` das echte
    /// Zuhause und der Eingang liegt direkt darin.
    nonisolated static var geteilteEingaenge: [URL] {
        let home = FileManager.default.homeDirectoryForCurrentUser
        return [
            home.appendingPathComponent(
                "Library/Containers/\(teilenKennung)/Data/Ablage-Eingang",
                isDirectory: true
            ),
            home.appendingPathComponent("Ablage-Eingang", isDirectory: true),
        ]
    }

    func url(fuer eintrag: AblageEintrag) -> URL {
        ordner.appendingPathComponent(eintrag.dateiname)
    }

    // MARK: - Aktionen

    /// Kopiert die gezogenen Dateien in die Ablage. Ordner werden mitkopiert;
    /// was sich nicht kopieren lässt, wird gesammelt gemeldet, statt den
    /// restlichen Stapel abzubrechen.
    func hinzufuegen(_ quellen: [URL]) {
        var fehlgeschlagen: [String] = []
        for quelle in quellen {
            let zugriff = quelle.startAccessingSecurityScopedResource()
            defer { if zugriff { quelle.stopAccessingSecurityScopedResource() } }
            do {
                let ziel = freierPlatz(fuer: quelle.lastPathComponent)
                try fm.copyItem(at: quelle, to: ziel)
                let eintrag = AblageEintrag(
                    id: UUID(),
                    name: ziel.lastPathComponent,
                    dateiname: ziel.lastPathComponent,
                    hinzugefuegt: Date(),
                    groesse: Self.groesse(ziel)
                )
                eintraege.insert(eintrag, at: 0)
            } catch {
                fehlgeschlagen.append(quelle.lastPathComponent)
            }
        }
        speichere()
        meldung = fehlgeschlagen.isEmpty
            ? nil
            : "Konnte nicht ablegen: \(fehlgeschlagen.joined(separator: ", "))"
    }

    func entferne(_ eintrag: AblageEintrag) {
        let datei = url(fuer: eintrag)
        if (try? fm.trashItem(at: datei, resultingItemURL: nil)) == nil {
            try? fm.removeItem(at: datei)
        }
        eintraege.removeAll { $0.id == eintrag.id }
        speichere()
    }

    func oeffnen(_ eintrag: AblageEintrag) {
        NSWorkspace.shared.open(url(fuer: eintrag))
    }

    func zeigeImFinder(_ eintrag: AblageEintrag) {
        NSWorkspace.shared.activateFileViewerSelecting([url(fuer: eintrag)])
    }

    func oeffneOrdnerImFinder() {
        try? fm.createDirectory(at: ordner, withIntermediateDirectories: true)
        NSWorkspace.shared.open(ordner)
    }

    // MARK: - Teilen-Menü

    /// Übernimmt alles, was über das macOS-Teilen-Menü („Zu Island hinzufügen“)
    /// hinterlegt wurde. Rückgabe: Anzahl übernommener Dateien.
    @discardableResult
    func importiereGeteilteDateien() -> Int {
        Self.geteilteEingaenge.reduce(0) { summe, eingang in
            summe + importiere(eingang)
        }
    }

    /// Liest einen Eingangsordner der Teilen-Erweiterung.
    ///
    /// Jede Datei liegt dort in einem eigenen Unterordner, damit gleiche Namen
    /// nicht kollidieren. Nach dem Übernehmen wird der Unterordner entfernt;
    /// so bleibt der Eingang auch dann sauber, wenn eine Datei nicht kopiert
    /// werden konnte.
    @discardableResult
    func importiere(_ eingang: URL) -> Int {
        guard let pakete = try? fm.contentsOfDirectory(
            at: eingang,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: [.skipsHiddenFiles]
        ) else { return 0 }

        var anzahl = 0
        for paket in pakete {
            let dateien = (try? fm.contentsOfDirectory(
                at: paket,
                includingPropertiesForKeys: nil,
                options: [.skipsHiddenFiles]
            )) ?? []
            if !dateien.isEmpty {
                hinzufuegen(dateien)
                anzahl += dateien.count
            }
            try? fm.removeItem(at: paket)
        }
        return anzahl
    }

    // MARK: - Speicher

    private func lade() {
        guard let daten = try? Data(contentsOf: indexDatei),
              let geladen = try? JSONDecoder().decode([AblageEintrag].self, from: daten) else {
            eintraege = []
            return
        }
        eintraege = geladen
            .filter { fm.fileExists(atPath: url(fuer: $0).path) }
            .sorted { $0.hinzugefuegt > $1.hinzugefuegt }
    }

    private func speichere() {
        guard let daten = try? JSONEncoder().encode(eintraege) else { return }
        try? daten.write(to: indexDatei, options: .atomic)
    }

    private func freierPlatz(fuer name: String) -> URL {
        let sichererName = name.isEmpty ? "Datei" : name
        var kandidat = ordner.appendingPathComponent(sichererName)
        guard fm.fileExists(atPath: kandidat.path) else { return kandidat }

        let nsName = sichererName as NSString
        let basis = nsName.deletingPathExtension
        let endung = nsName.pathExtension
        var nummer = 2
        while true {
            let neuerName = endung.isEmpty ? "\(basis) \(nummer)" : "\(basis) \(nummer).\(endung)"
            kandidat = ordner.appendingPathComponent(neuerName)
            if !fm.fileExists(atPath: kandidat.path) { return kandidat }
            nummer += 1
        }
    }

    /// Größe einer Datei oder eines Ordners (rekursiv, ohne Paket-Inhalte).
    static func groesse(_ url: URL) -> Int64 {
        let werte = try? url.resourceValues(forKeys: [.isDirectoryKey, .fileSizeKey])
        if werte?.isDirectory != true {
            return Int64(werte?.fileSize ?? 0)
        }
        guard let enumerator = FileManager.default.enumerator(
            at: url,
            includingPropertiesForKeys: [.isRegularFileKey, .fileSizeKey],
            options: [.skipsHiddenFiles, .skipsPackageDescendants]
        ) else { return 0 }
        var summe: Int64 = 0
        for case let datei as URL in enumerator {
            if let groesse = try? datei.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]),
               groesse.isRegularFile == true {
                summe += Int64(groesse.fileSize ?? 0)
            }
        }
        return summe
    }
}
