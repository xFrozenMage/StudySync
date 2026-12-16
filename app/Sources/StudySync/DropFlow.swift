import AppKit
import Combine
import Foundation
import SwiftUI
import UniformTypeIdentifiers

extension Notification.Name {
    static let dropAppOeffnen = Notification.Name("dropAppOeffnen")
}

/// Ergebnis eines einzelnen Einlagerns.
enum DropErgebnis: Equatable {
    case ok
    case umbenannt
    case duplikat
    case amZiel
    case fehler

    var text: String {
        switch self {
        case .ok: return "Verschoben"
        case .umbenannt: return "Neu benannt kopiert"
        case .amZiel: return "Bereits am Ziel"
        case .duplikat: return "Bereits vorhanden – Duplikat aufgeräumt"
        case .fehler: return "Verschieben fehlgeschlagen"
        }
    }
}

/// Python-Vorschlag (Dry-Run-JSON) für eine abgelegte Datei.
struct DropVorschlag: Equatable, Identifiable {
    let kategorie: String       // "folie" | "uebung" | "sonstiges" | "eigen"
    let woche: Int?
    let zielPfad: String
    let dateiName: String

    var id: String { zielPfad }

    /// Die drei festen Kategorien in der Reihenfolge der Dateien-Ansicht.
    static let standardKategorien = ["folie", "uebung", "sonstiges"]

    /// Eigenes Ziel (vom Nutzer benannter Ordner) – sonst `nil`.
    var eigenerOrdner: String? {
        guard kategorie == "eigen" else { return nil }
        return URL(fileURLWithPath: zielPfad).deletingLastPathComponent().lastPathComponent
    }

    /// Kurzform für die Bestätigung, z. B. „Übungen · Woche 3“.
    var hinweis: String {
        if let eigenerOrdner { return "In \(eigenerOrdner)" }
        if kategorie == "uebung" {
            return "Übungen" + (woche.map { " · Woche \($0)" } ?? "")
        }
        return Self.kategoriesText(kategorie)
    }

    /// Wahlmöglichkeiten der Bestätigung. Bei einem eigenen Ordner steht dieser
    /// oben, darunter die drei Standardziele; sonst sind es genau die drei
    /// Kategorien, wobei der Vorschlag markiert ist.
    var wahlOptionen: [DropWahl] {
        if let eigenerOrdner {
            return [DropWahl(kategorie: "eigen", titel: "In \(eigenerOrdner)", istVorschlag: true)]
                + Self.standardKategorien.map {
                    DropWahl(kategorie: $0, titel: Self.kategoriesText($0), istVorschlag: false)
                }
        }
        return Self.standardKategorien.map {
            DropWahl(kategorie: $0, titel: Self.kategoriesText($0), istVorschlag: $0 == kategorie)
        }
    }

    static func kategoriesText(_ kategorie: String) -> String {
        switch kategorie {
        case "folie": return "Folien"
        case "uebung": return "Übungen"
        default: return "Sonstiges"
        }
    }
}

/// Eine anklickbare Zielkategorie in der Bestätigung.
struct DropWahl: Equatable {
    let kategorie: String
    let titel: String
    let istVorschlag: Bool
}

// MARK: - Zustandsmaschine

@MainActor
final class DropFlowModel: ObservableObject {
    enum DropZustand {
        /// Nichts zu tun – das Plugin zeigt seine normale Dateiliste.
        case inaktiv
        /// Datei liegt bereit, es fehlt das Fach.
        case auswahlFach
        case analysiere(URL)
        case bestaetigen(DropVorschlag, URL, fach: Fach)
        case ausfuehren(kategorie: String, url: URL, fach: Fach)
        case erledigt(kategorie: String, url: URL, fach: Fach, ergebnis: DropErgebnis)
        case fehler(String)
    }

    @Published var zustand: DropZustand = .inaktiv
    /// Datei aus dem Drop, solange das Fach gewählt wird.
    @Published private(set) var wartendeDatei: URL?
    /// Letzte Drag-Aktivität (für den Autoschluss-Watchdog im Menüleisten-Popover).
    @Published var dropAktivitaet = Date()

    /// Wird nach einem erfolgreichen Verschieben aufgerufen. Die Dateien-Ansicht
    /// springt damit auf das Fach und liest den Ordner neu ein, sodass die
    /// abgelegte Datei sofort an ihrem Platz erscheint.
    var beiErfolg: ((Fach, String) -> Void)?
    /// Schließt das Menüleisten-Popover (Drop & Ask ohne Dynamische Insel).
    var schliessen: (() -> Void)?

    let engine: EngineClient

    private var ausfuehrungTask: Task<Void, Never>?

    init(engine: EngineClient) {
        self.engine = engine
    }

    var zeigtFlow: Bool {
        if case .inaktiv = zustand { return false }
        return true
    }

    /// True, solange der Nutzer ein Fach auswählen kann. Nur dann darf der
    /// Watchdog das Popover automatisch schließen (die übrigen Zustände laufen
    /// selbst ab und beenden sich über `schliessen`).
    var zeigtFachAuswahl: Bool {
        if case .auswahlFach = zustand { return true }
        return false
    }

    func dragGesehen() {
        dropAktivitaet = Date()
    }

    /// Drop auf der Menüleisten-Fläche (nicht auf einer Fach-Kachel): wird
    /// ignoriert – die Datei wird nur über die SwiftUI-Kacheln übernommen.
    func fangDropAb(_ sender: NSDraggingInfo) -> Bool {
        dragGesehen()
        return false
    }

    // MARK: Einstieg

    /// Öffnet die Fachauswahl im Menüleisten-Popover, bevor die Datei abgelegt
    /// wurde (Drag & Ask).
    func zeigeFachAuswahl() {
        ausfuehrungTask?.cancel()
        ausfuehrungTask = nil
        wartendeDatei = nil
        dropAktivitaet = Date()
        zustand = .auswahlFach
    }

    /// Eine gezogene Datei annehmen und nach dem Fach fragen.
    func starteMitDatei(_ url: URL) {
        guard pruefeDatei(url) else { return }
        ausfuehrungTask?.cancel()
        wartendeDatei = url
        zustand = .auswahlFach
    }

    /// Datei direkt auf eine Fachzeile gezogen: das Fach ist damit gewählt,
    /// die Kategorie fragt der nächste Schritt trotzdem ab.
    func starte(fach: Fach, datei url: URL) {
        guard pruefeDatei(url) else { return }
        ausfuehrungTask?.cancel()
        wartendeDatei = url
        fachGewaehlt(fach, url: url)
    }

    func waehleFach(_ fach: Fach) {
        guard let url = wartendeDatei else { return }
        fachGewaehlt(fach, url: url)
    }

    /// Meldung von außen, etwa bei mehreren Dateien in einem Drop.
    func melde(_ text: String) {
        ausfuehrungTask?.cancel()
        wartendeDatei = nil
        zustand = .fehler(text)
    }

    /// Bricht den Vorgang ab und blendet die Karte aus. Ein bereits laufender
    /// Engine-Aufruf läuft im Hintergrund zu Ende; seine Meldung wird ignoriert.
    func abbrechen() {
        ausfuehrungTask?.cancel()
        ausfuehrungTask = nil
        wartendeDatei = nil
        zustand = .inaktiv
    }

    func reset() {
        abbrechen()
    }

    // MARK: Fach -> Vorschlag

    private func fachGewaehlt(_ fach: Fach, url: URL) {
        ausfuehrungTask?.cancel()
        zustand = .analysiere(url)
        ausfuehrungTask = Task { [weak self] in
            await self?.analysiere(url: url, fach: fach)
        }
    }

    private func analysiere(url: URL, fach: Fach) async {
        var ausgabe = ""
        do {
            try await engine.runAsync(
                ["sortieren", "--datei", url.path, "--fach-id", "\(fach.id)", "--dry-run"]
            ) { zeile in
                ausgabe += zeile + "\n"
            }
        } catch {
            guard !Task.isCancelled else { return }
            zustand = .fehler(error.localizedDescription)
            return
        }
        guard !Task.isCancelled else { return }
        guard let json = Self.ersteJsonZeile(ausgabe),
              let data = json.data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            zustand = .fehler("Keine Antwort von run.py erhalten:\n" + ausgabe)
            return
        }
        let vorschlag = DropVorschlag(
            kategorie: obj["kategorie"] as? String ?? "sonstiges",
            woche: (obj["woche"] as? NSNumber)?.intValue,
            zielPfad: obj["pfad"] as? String ?? "",
            dateiName: obj["datei"] as? String ?? url.lastPathComponent
        )
        zustand = .bestaetigen(vorschlag, url, fach: fach)
    }

    // MARK: Vorschlag -> ausführen

    func waehleZiel(_ kategorie: String, url: URL, fach: Fach) {
        ausfuehrungTask?.cancel()
        zustand = .ausfuehren(kategorie: kategorie, url: url, fach: fach)
        // „eigen“ ist kein gültiges --ziel: Dort bleibt der vom Trockenlauf
        // ermittelte Ordner stehen, sonst würde argparse den Aufruf ablehnen.
        let ziel = kategorie == "eigen" ? nil : kategorie
        ausfuehrungTask = Task { [weak self] in
            guard let self else { return }
            let ergebnis = await self.fuehreAus(ziel: ziel, url: url, fach: fach)
            guard !Task.isCancelled else { return }
            self.zustand = .erledigt(kategorie: kategorie, url: url, fach: fach, ergebnis: ergebnis)
            if ergebnis != .fehler {
                self.beiErfolg?(fach, kategorie)
            }
            try? await Task.sleep(nanoseconds: 1_800_000_000)
            guard !Task.isCancelled else { return }
            self.abbrechen()
            self.schliessen?()
        }
    }

    private func fuehreAus(ziel: String?, url: URL, fach: Fach) async -> DropErgebnis {
        var ausgabe = ""
        do {
            try await engine.runAsync(
                ["sortieren", "--datei", url.path, "--fach-id", "\(fach.id)"]
                    + (ziel.map { ["--ziel", $0] } ?? [])
            ) { zeile in
                ausgabe += zeile + "\n"
            }
        } catch {
            return .fehler
        }
        for zeile in ausgabe.components(separatedBy: "\n") where zeile.hasPrefix("ERGEBNIS=") {
            switch zeile.dropFirst("ERGEBNIS=".count) {
            case "ok": return .ok
            case "umbenannt": return .umbenannt
            case "am-ziel": return .amZiel
            case "duplikat": return .duplikat
            default: return .fehler
            }
        }
        return .fehler
    }

    // MARK: Prüfungen

    /// Nur einzelne Dateien lassen sich einsortieren. Ordner und fehlende
    /// Pfade bekommen eine Meldung, bevor der halbe Dialog aufgeht.
    private func pruefeDatei(_ url: URL) -> Bool {
        guard url.isFileURL else {
            melde("Nur Dateien aus dem Finder lassen sich einsortieren.")
            return false
        }
        var istOrdner: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &istOrdner),
              !istOrdner.boolValue else {
            melde("Ordner lassen sich nicht einsortieren – ziehe eine einzelne Datei.")
            return false
        }
        return true
    }

    private static func ersteJsonZeile(_ text: String) -> String? {
        for zeile in text.components(separatedBy: "\n") {
            let t = zeile.trimmingCharacters(in: .whitespaces)
            if t.hasPrefix("{") { return t }
        }
        return nil
    }
}

// MARK: - Popover-Ansicht

struct DropPopoverView: View {
    @ObservedObject var dropdown: DropFlowModel
    @EnvironmentObject var model: AppModel

    /// Fach, über dessen Kachel die Datei gerade schwebt (Hover-Highlight).
    @State private var hoveredFachId: Int?

    var body: some View {
        Group {
            switch dropdown.zustand {
            case .inaktiv, .auswahlFach:
                fachAuswahl
            case .analysiere(let url):
                analysiereView(url: url)
            case .bestaetigen(let vorschlag, let url, let fach):
                bestaetigenView(vorschlag: vorschlag, url: url, fach: fach)
            case .ausfuehren(let kategorie, let url, let fach):
                ausfuehrenView(kategorie: kategorie, url: url, fach: fach)
            case .erledigt(let kategorie, let url, _, let ergebnis):
                erledigtView(kategorie: kategorie, datei: url, ergebnis: ergebnis)
            case .fehler(let meldung):
                fehlerView(meldung: meldung)
            }
        }
        .frame(width: 270)
        .padding(.all, 16)
    }

    // MARK: Zustand A – Fach auswählen

    private var fachAuswahl: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Drop & Ask")
                .font(.headline)
            Text("Datei auf ein Fach ablegen")
                .font(.caption)
                .foregroundStyle(.secondary)
            if model.faecher.isEmpty {
                VStack(spacing: 8) {
                    Text("Noch keine Fächer konfiguriert.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Button("App öffnen und Fächer anlegen") {
                        NotificationCenter.default.post(name: .dropAppOeffnen, object: nil)
                        dropdown.schliessen?()
                    }
                    .font(.caption)
                }
                .frame(maxWidth: .infinity, alignment: .center)
                .padding(.vertical, 12)
            } else {
                LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 8) {
                    ForEach(Array(model.faecher.enumerated()), id: \.element.id) { index, fach in
                        fachKachel(fach, farbe: farbeFuerIndex(index), isHovered: hoveredFachId == fach.id)
                            .onDrop(of: [.fileURL], isTargeted: Binding(
                                get: { hoveredFachId == fach.id },
                                set: { inFrame in
                                    if inFrame {
                                        hoveredFachId = fach.id
                                        dropdown.dragGesehen()
                                    } else if hoveredFachId == fach.id {
                                        hoveredFachId = nil
                                    }
                                }
                            )) { providers in
                                guard providers.count == 1, let provider = providers.first else {
                                    dropdown.melde("Bitte eine Datei pro Vorgang ablegen.")
                                    return false
                                }
                                _ = provider.loadObject(ofClass: URL.self) { url, _ in
                                    guard let url else { return }
                                    Task { @MainActor in
                                        dropdown.starte(fach: fach, datei: url)
                                    }
                                }
                                return true
                            }
                    }
                }
            }
        }
    }

    private func farbeFuerIndex(_ index: Int) -> Color {
        let palette: [Color] = [
            .blue, .green, .orange, .purple, .red, .teal, .indigo, .pink
        ]
        return palette[index % palette.count]
    }

    private func fachKachel(_ fach: Fach, farbe: Color, isHovered: Bool) -> some View {
        VStack(spacing: 6) {
            Image(systemName: "folder.fill")
                .font(.system(size: 15))
                .foregroundStyle(farbe)
                .scaleEffect(isHovered ? 1.15 : 1.0)
            Text(fach.name)
                .font(.system(size: 11, weight: isHovered ? .bold : .medium))
                .lineLimit(1)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 10)
        .scaleEffect(isHovered ? 1.06 : 1.0)
        .background(
            RoundedRectangle(cornerRadius: 8)
                .fill(.regularMaterial)
                .overlay(
                    RoundedRectangle(cornerRadius: 8)
                        .stroke(isHovered ? farbe : Color.white.opacity(0.2), lineWidth: isHovered ? 2.5 : 1)
                )
                .shadow(color: farbe.opacity(isHovered ? 0.5 : 0), radius: isHovered ? 9 : 0)
        )
        .animation(.easeOut(duration: 0.15), value: isHovered)
    }

    // MARK: Zustand B – Analysiere

    private func analysiereView(url: URL) -> some View {
        HStack(spacing: 10) {
            ProgressView()
                .controlSize(.small)
            VStack(alignment: .leading, spacing: 2) {
                Text("Analysiere Datei …")
                    .font(.headline)
                Text(url.lastPathComponent)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
        }
        .padding(.vertical, 8)
    }

    // MARK: Zustand C – Bestätigen

    private func bestaetigenView(vorschlag: DropVorschlag, url: URL, fach: Fach) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(url.lastPathComponent)
                .font(.subheadline)
                .lineLimit(1)
            Text("in \(fach.name) ablegen?")
                .font(.caption)
                .foregroundStyle(.secondary)
            Text("Vorschlag: \(vorschlag.hinweis)")
                .font(.caption2)
                .foregroundStyle(.secondary)

            LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 8) {
                ForEach(vorschlag.wahlOptionen, id: \.kategorie) { wahl in
                    zielKnopf(wahl, url: url, fach: fach)
                }
            }

            HStack {
                Spacer()
                Button("Abbrechen") {
                    dropdown.schliessen?()
                }
                .font(.caption)
            }
        }
        .padding(.vertical, 4)
    }

    @ViewBuilder
    private func zielKnopf(_ wahl: DropWahl, url: URL, fach: Fach) -> some View {
        let knopf = Button {
            dropdown.waehleZiel(wahl.kategorie, url: url, fach: fach)
        } label: {
            HStack(spacing: 4) {
                if wahl.istVorschlag {
                    Image(systemName: "checkmark")
                        .font(.system(size: 9, weight: .bold))
                }
                Text(wahl.titel)
                    .font(.caption)
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 7)
        }
        if wahl.istVorschlag {
            knopf.buttonStyle(.borderedProminent)
        } else {
            knopf.buttonStyle(.bordered)
        }
    }

    // MARK: Zustand D – Ausführen

    private func ausfuehrenView(kategorie: String, url: URL, fach: Fach) -> some View {
        HStack(spacing: 10) {
            ProgressView()
                .controlSize(.small)
            VStack(alignment: .leading, spacing: 2) {
                Text("Verschiebe nach \(DropVorschlag.kategoriesText(kategorie)) …")
                    .font(.headline)
                Text(url.lastPathComponent)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
        }
        .padding(.vertical, 8)
    }

    private func erledigtView(kategorie: String, datei: URL, ergebnis: DropErgebnis) -> some View {
        HStack(spacing: 10) {
            Image(systemName: ergebnis == .fehler ? "xmark.circle.fill" : "checkmark.circle.fill")
                .font(.system(size: 20))
                .foregroundStyle(ergebnis == .fehler ? Color.red : Color.green)
            VStack(alignment: .leading, spacing: 2) {
                Text(ergebnis.text)
                    .font(.headline)
                Text("in \(DropVorschlag.kategoriesText(kategorie)) · \(datei.lastPathComponent)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
        }
        .padding(.vertical, 8)
    }

    private func fehlerView(meldung: String) -> some View {
        VStack(spacing: 10) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.system(size: 20))
                .foregroundStyle(.orange)
            Text(meldung)
                .font(.caption)
                .multilineTextAlignment(.center)
            Button("Schließen") {
                dropdown.schliessen?()
            }
            .font(.caption)
        }
        .padding(.vertical, 8)
    }
}

// MARK: - AppKit-Drag-Ziel (Status-Item-Overlay)

/// Transparente Fläche, die Datei-Drags empfängt. Als Overlay auf dem
/// Status-Item-Button werden Klicks durchgereicht (Menü öffnet normal);
/// nur während eines Drags fängt sich die View selbst per hitTest ab.
final class DropZielView: NSView {
    weak var flow: DropFlowModel?
    /// Wird beim ersten Eintreten eines Datei-Drags aufgerufen (Popover öffnen).
    var beimEintreten: (() -> Void)?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        registerForDraggedTypes([.fileURL])
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    /// Klicks (mouseDown) gehen an das darunterliegende Status-Item-Button ->
    /// das normale Menü öffnet weiterhin. Nur während eines Drags landet der
    /// Event in dieser View, damit die Drag-Ziel-Methoden greifen.
    override func hitTest(_ point: NSPoint) -> NSView? {
        guard let event = NSApp.currentEvent else { return super.hitTest(point) }
        switch event.type {
        case .leftMouseDragged, .rightMouseDragged, .otherMouseDragged:
            return self
        default:
            return super.hitTest(point)
        }
    }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        flow?.dragGesehen()
        beimEintreten?()
        return [.copy]
    }

    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
        flow?.dragGesehen()
        return [.copy]
    }

    override func draggingExited(_ sender: NSDraggingInfo?) {
        flow?.dragGesehen()
    }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        return flow?.fangDropAb(sender) ?? false
    }
}
