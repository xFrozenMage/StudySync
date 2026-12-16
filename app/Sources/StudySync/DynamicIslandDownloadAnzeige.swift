import AppKit
import Darwin
import SwiftUI

/// Zustand der Download-Anzeige an der Notch, geteilt zwischen Fenster und
/// Insel-Kopf. Sie lebt wie der Sync-Ring außerhalb der Insel: man sieht sie
/// auch bei geschlossener Insel, solange ein Browser-Download läuft.
@MainActor
final class DynamicIslandDownloadInfo: ObservableObject {
    @Published var laeuft = false
    @Published var titel = ""
    @Published var groesseText = ""
    /// Anteil (0…1), sofern der Browser die Gesamtgröße mitführt. `nil` heißt
    /// unbekannt – dann dreht der Ring, statt sich zu füllen.
    @Published var fortschritt: Double?
    @Published var zeigtNamen = false

    /// Text für Tooltip/Hilfe: Name (bzw. Anzahl) und die bisher geladene Größe.
    var beschreibung: String {
        guard laeuft, !titel.isEmpty else { return "" }
        guard !groesseText.isEmpty else { return titel }
        return "\(titel) · \(groesseText)"
    }
}

/// Was gerade in `~/Downloads` angefangen, aber noch nicht fertig ist.
///
/// Bewusst rein über die Dateiendungen der Browser (Chrome/Edge/Opera `.crdownload`,
/// Safari `.download`, Firefox `.part`): Die Datei selbst ist schon da, während
/// der Browser noch schreibt. So braucht die Anzeige weder Browser-Erweiterung
/// noch Systemrechte. Die erwartete Gesamtgröße kommt – wenn verfügbar – aus
/// den lokalen Download-Metadaten des Browsers.
struct DynamicIslandDownloadStand: Equatable {
    let anzahl: Int
    let name: String
    let groesse: Int64
    /// Summierte Zielgröße aller laufenden Downloads. `nil`, solange mindestens
    /// einer der Browser keine Gesamtgröße nennt.
    let gesamt: Int64?

    /// Anteil der schon geladenen Bytes. Bleibt knapp unter 1, damit der Ring
    /// erst mit dem Verschwinden der Teil-Datei als abgeschlossen gilt.
    var anteil: Double? {
        guard let gesamt, gesamt > 0 else { return nil }
        return min(0.999, max(0, Double(groesse) / Double(gesamt)))
    }

    var titel: String {
        anzahl == 1 ? name : "\(anzahl) Downloads"
    }

    var groesseText: String {
        let geladen = ByteCountFormatter.string(fromByteCount: groesse, countStyle: .file)
        guard let gesamt, gesamt > 0 else { return geladen }
        let ziel = ByteCountFormatter.string(fromByteCount: gesamt, countStyle: .file)
        return "\(geladen) von \(ziel)"
    }

    var beschreibung: String {
        groesseText.isEmpty ? titel : "\(titel) · \(groesseText)"
    }
}

enum DynamicIslandDownloads {
    /// Endungen, die ein Browser beim Herunterladen vergibt.
    static let teilEndungen = [".crdownload", ".download", ".part", ".opdownload", ".dtapart"]

    /// Der Name ohne die Teil-Endung – so steht in der Anzeige schon der
    /// spätere Dateiname. `nil`, wenn die Datei kein laufender Download ist.
    static func anzeigeName(_ datei: String) -> String? {
        let klein = datei.lowercased()
        for endung in teilEndungen where klein.hasSuffix(endung) {
            let roh = String(datei.dropLast(endung.count))
            return roh.isEmpty ? datei : roh
        }
        return nil
    }

    /// Sucht in `ordner` nach laufenden Downloads und fasst sie zusammen.
    ///
    /// `gesamtgroesse` liefert die erwartete Zielgröße je Teil-Datei; für Tests
    /// lässt sie sich ersetzen. Standard ist die Auswertung der Browser-Metadaten.
    static func ermittle(in ordner: URL,
                         gesamtgroesse: (URL, String) -> Int64? = { teil, name in
                             DynamicIslandDownloadMetadaten.gesamtgroesse(
                                teil: teil, anzeigeName: name)
                         }) -> DynamicIslandDownloadStand? {
        let fm = FileManager.default
        guard let namen = try? fm.contentsOfDirectory(atPath: ordner.path) else { return nil }
        var groesste: (name: String, datum: Date, groesse: Int64)?
        var anzahl = 0
        var gesamt: Int64 = 0
        var zielGesamt: Int64 = 0
        var alleZieleBekannt = true
        for datei in namen {
            guard let name = anzeigeName(datei) else { continue }
            let url = ordner.appendingPathComponent(datei)
            guard let attrs = try? fm.attributesOfItem(atPath: url.path) else { continue }
            var groesse: Int64 = 0
            if (attrs[.type] as? FileAttributeType) == .typeDirectory {
                // Safari legt `.download` als Paket-Ordner an.
                if let enumerator = fm.enumerator(at: url,
                                                  includingPropertiesForKeys: [.fileSizeKey],
                                                  options: [.skipsHiddenFiles]) {
                    for case let teil as URL in enumerator {
                        let wert = (try? teil.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
                        groesse += Int64(wert)
                    }
                }
            } else {
                groesse = (attrs[.size] as? NSNumber)?.int64Value ?? 0
            }
            anzahl += 1
            gesamt += groesse
            if let ziel = gesamtgroesse(url, name), ziel > 0 {
                zielGesamt += ziel
            } else {
                alleZieleBekannt = false
            }
            let datum = (attrs[.modificationDate] as? Date) ?? .distantPast
            if groesste == nil || datum > groesste!.datum {
                groesste = (name, datum, groesse)
            }
        }
        guard anzahl > 0, let groesste else { return nil }
        let bekannt = alleZieleBekannt && zielGesamt > 0 ? zielGesamt : nil
        return DynamicIslandDownloadStand(anzahl: anzahl, name: groesste.name,
                                          groesse: gesamt, gesamt: bekannt)
    }
}

/// Beobachtet `~/Downloads` auf laufende Browser-Downloads.
///
/// Ein Verzeichnis-Watcher meldet neue und verschwundene Dateien sofort; ein
/// langsamer Timer (nur solange etwas läuft) zieht die Größe nach, weil
/// wachsende Dateien keinen Verzeichnis-Event auslösen.
@MainActor
final class DynamicIslandDownloadBeobachter {
    var beiAenderung: ((DynamicIslandDownloadStand?) -> Void)?

    private let ordner = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first
        ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Downloads")
    private var quelle: DispatchSourceFileSystemObject?
    private var deskriptor: Int32 = -1
    private var entprellung: DispatchWorkItem?
    private var groessenTimer: Timer?
    private var letzterStand: DynamicIslandDownloadStand?
    private var gestartet = false

    func start() {
        guard !gestartet else { return }
        gestartet = true
        beobachteOrdner()
        aktualisiere()
    }

    private func beobachteOrdner() {
        deskriptor = open(ordner.path, O_EVTONLY)
        guard deskriptor >= 0 else { return }
        let quelle = DispatchSource.makeFileSystemObjectSource(
            fileDescriptor: deskriptor,
            eventMask: [.write, .rename, .delete, .extend, .attrib],
            queue: .main
        )
        quelle.setEventHandler { [weak self] in
            Task { @MainActor in self?.planeAktualisierung() }
        }
        quelle.setCancelHandler { [weak self] in
            guard let self else { return }
            if self.deskriptor >= 0 {
                close(self.deskriptor)
                self.deskriptor = -1
            }
        }
        quelle.resume()
        self.quelle = quelle
    }

    private func planeAktualisierung() {
        entprellung?.cancel()
        let arbeit = DispatchWorkItem { [weak self] in
            Task { @MainActor in self?.aktualisiere() }
        }
        entprellung = arbeit
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25, execute: arbeit)
    }

    private func aktualisiere() {
        let stand = DynamicIslandDownloads.ermittle(in: ordner)
        if stand != letzterStand {
            letzterStand = stand
            beiAenderung?(stand)
        }
        if stand != nil {
            starteGroessenTimer()
        } else {
            groessenTimer?.invalidate()
            groessenTimer = nil
        }
    }

    private func starteGroessenTimer() {
        guard groessenTimer == nil else { return }
        let timer = Timer(timeInterval: 1.0, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.aktualisiere() }
        }
        RunLoop.main.add(timer, forMode: .common)
        groessenTimer = timer
    }

    deinit {
        groessenTimer?.invalidate()
        quelle?.cancel()
    }
}

/// Die schwarze Erweiterung an der Notch für laufende Downloads. Aufbau wie
/// die Sync-Anzeige: links der Ring (mit bekannter Zielgröße füllt er sich,
/// sonst dreht er), rechts ein Pfeil nach unten. Beim Überfahren erscheint
/// darunter Dateiname und Größe.
struct DynamicIslandDownloadAnzeige: View {
    @ObservedObject var info: DynamicIslandDownloadInfo

    let notchBreite: CGFloat
    let erweiterung: CGFloat
    let hoehe: CGFloat
    let tooltipHoehe: CGFloat

    private var fluegelBreite: CGFloat { notchBreite + 2 * erweiterung }
    private var panelBreite: CGFloat { max(fluegelBreite, 420) }

    var body: some View {
        VStack(spacing: 3) {
            ZStack {
                form.fill(Color.black)

                HStack(spacing: 0) {
                    DynamicIslandSyncRing(groesse: 14, fortschritt: info.fortschritt)
                        .frame(width: erweiterung, alignment: .center)

                    Color.clear
                        .frame(width: notchBreite)

                    Image(systemName: "arrow.down.circle.fill")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(Color.white.opacity(info.zeigtNamen ? 1 : 0.62))
                        .frame(width: erweiterung, alignment: .center)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            .frame(width: fluegelBreite, height: hoehe)
            .clipShape(form)

            ZStack(alignment: .top) {
                Color.clear
                if info.zeigtNamen {
                    Text(info.beschreibung)
                        .font(.system(size: 11.5, weight: .medium, design: .rounded))
                        .foregroundStyle(Color.white.opacity(0.95))
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)
                        .padding(.horizontal, 11)
                        .padding(.vertical, 5)
                        .background(Capsule().fill(Color.black.opacity(0.94)))
                        .overlay(Capsule().strokeBorder(Color.white.opacity(0.14), lineWidth: 1))
                        .shadow(color: .black.opacity(0.35), radius: 6, y: 2)
                        .transition(.opacity.combined(with: .offset(y: -3)))
                }
            }
            .frame(width: panelBreite, height: tooltipHoehe, alignment: .top)
            .animation(.easeOut(duration: 0.12), value: info.zeigtNamen)
        }
        .frame(width: panelBreite, height: hoehe + 3 + tooltipHoehe, alignment: .top)
    }

    private var form: UnevenRoundedRectangle {
        UnevenRoundedRectangle(
            topLeadingRadius: 0,
            bottomLeadingRadius: 16,
            bottomTrailingRadius: 16,
            topTrailingRadius: 0,
            style: .continuous
        )
    }
}
