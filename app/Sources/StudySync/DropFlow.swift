import AppKit
import SwiftUI
import UniformTypeIdentifiers

extension Notification.Name {
    static let dropAppOeffnen = Notification.Name("dropAppOeffnen")
}

/// Ergebnis eines einzelnen "Drop & Ask"-Verschiebens.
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
struct DropVorschlag: Identifiable {
    let kategorie: String       // "folie" | "uebung" | "sonstiges"
    let woche: Int?
    let zielPfad: String
    let dateiName: String

    var id: String { zielPfad }

    var hauptText: String {
        if kategorie == "eigen" { return "➔ In " + URL(fileURLWithPath: zielPfad).deletingLastPathComponent().lastPathComponent }
        if kategorie == "uebung" {
            return "➔ Übungen" + (woche.map { " / Woche \($0)" } ?? "")
        }
        return "➔ In \(Self.kategoriesText(kategorie))"
    }

    var alternativen: [String] {
        ["folie", "uebung", "sonstiges"].filter { $0 != kategorie }
    }

    static func kategoriesText(_ kategorie: String) -> String {
        switch kategorie {
        case "folie": return "Folien"
        case "uebung": return "Übungen"
        default: return "Sonstiges"
        }
    }
}

// MARK: - Zustandsmaschine

@MainActor
final class DropFlowModel: ObservableObject {
    enum DropZustand {
        case auswahlFach
        case analysiere(URL)
        case bestaetigen(DropVorschlag, URL, fach: Fach)
        case ausfuehren(kategorie: String, url: URL, fach: Fach)
        case erledigt(kategorie: String, ergebnis: DropErgebnis)
        case fehler(String)
    }

    @Published var zustand: DropZustand = .auswahlFach
    /// letzte Drag-Aktivität (für den Autoschluss-Watchdog).
    @Published var dropAktivitaet = Date()

    let engine: EngineClient
    var schliessen: (() -> Void)?

    /// True, solange der Nutzer ein Fach auswählen kann. Nur in diesem Zustand
    /// darf der Watchdog das Popover automatisch schließen (Zustände B–D
    /// laufen selbst ab und beenden sich über `schliessen`).
    var zeigtFachAuswahl: Bool {
        if case .auswahlFach = zustand { return true }
        return false
    }

    private var ausfuehrungTask: Task<Void, Never>?

    init(engine: EngineClient) {
        self.engine = engine
    }

    // MARK: Drag-Ziel-Meldungen (DropZielView)

    func dragGesehen() {
        dropAktivitaet = Date()
    }

    /// Drop auf der Menüleisten-Fläche (nicht auf einer Fach-Kachel): wird
    /// ignoriert – die FileURL wird nur über die SwiftUI-Kacheln übernommen.
    func fangDropAb(_ sender: NSDraggingInfo) -> Bool {
        dragGesehen()
        return false
    }

    static func dropUrlAus(_ info: NSDraggingInfo) -> URL? {
        guard let objekte = info.draggingPasteboard.readObjects(
            forClasses: [NSURL.self],
            options: [.urlReadingFileURLsOnly: true]
        ) as? [URL] else { return nil }
        return objekte.count == 1 ? objekte.first : nil
    }

    // MARK: A -> B

    func fachGewaehlt(_ fach: Fach, url: URL) {
        ausfuehrungTask?.cancel()
        zustand = .analysiere(url)
        ausfuehrungTask = Task { [weak self] in
            await self?.analysiere(url: url, fach: fach)
        }
    }

    // MARK: B -> C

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

    // MARK: C -> D

    func waehleZiel(_ kategorie: String, url: URL, fach: Fach, automatisch: Bool = false) {
        zustand = .ausfuehren(kategorie: kategorie, url: url, fach: fach)
        ausfuehrungTask = Task { [weak self] in
            guard let self else { return }
            let ergebnis = await self.fuehreAus(ziel: automatisch ? nil : kategorie, url: url, fach: fach)
            guard !Task.isCancelled else { return }
            self.zustand = .erledigt(kategorie: kategorie, ergebnis: ergebnis)
            try? await Task.sleep(nanoseconds: 1_500_000_000)
            if !Task.isCancelled {
                self.schliessen?()
            }
        }
    }

    // MARK: D (ausführen)

    private func fuehreAus(ziel: String?, url: URL, fach: Fach) async -> DropErgebnis {
        var ausgabe = ""
        do {
            try await engine.runAsync(
                ["sortieren", "--datei", url.path, "--fach-id", "\(fach.id)"] + (ziel.map { ["--ziel", $0] } ?? [])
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

    // MARK: Reset

    func reset() {
        ausfuehrungTask?.cancel()
        zustand = .auswahlFach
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
            case .auswahlFach:
                fachAuswahl
            case .analysiere(let url):
                analysiereView(url: url)
            case .bestaetigen(let vorschlag, let url, let fach):
                bestaetigenView(vorschlag: vorschlag, url: url, fach: fach)
            case .ausfuehren(let kategorie, let url, let fach):
                ausfuehrenView(kategorie: kategorie, url: url, fach: fach)
            case .erledigt(let kategorie, let ergebnis):
                erledigtView(kategorie: kategorie, ergebnis: ergebnis)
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
                                    dropdown.zustand = .fehler("Bitte eine Datei pro Vorgang ablegen.")
                                    return false
                                }
                                _ = provider.loadObject(ofClass: URL.self) { url, _ in
                                    guard let url else { return }
                                    Task { @MainActor in
                                        dropdown.fachGewaehlt(fach, url: url)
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

    private func farbeFuerKategorie(_ kategorie: String) -> Color {
        switch kategorie {
        case "folie": return .blue
        case "uebung": return .green
        default: return .indigo
        }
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

    // MARK: Zustand C – Bestätigen (Kernstück)

    private func bestaetigenView(vorschlag: DropVorschlag, url: URL, fach: Fach) -> some View {
        let zielFarbe = farbeFuerKategorie(vorschlag.kategorie)
        return VStack(alignment: .leading, spacing: 10) {
            Text(url.lastPathComponent)
                .font(.subheadline)
                .lineLimit(1)
            Text("in \(fach.name) ablegen?")
                .font(.caption)
                .foregroundStyle(.secondary)

            Button {
                dropdown.waehleZiel(vorschlag.kategorie, url: url, fach: fach, automatisch: true)
            } label: {
                Text(vorschlag.hauptText)
                    .font(.headline)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 10)
            }
            .buttonStyle(.borderedProminent)
            // Leichte Umrandung in der Kategorie-Farbe: kennzeichnet den
            // automatisch erkannten Zielordner (ohne den Button zu füllen).
            .overlay(
                RoundedRectangle(cornerRadius: 7)
                    .stroke(zielFarbe.opacity(0.7), lineWidth: 1.5)
                    .padding(1)
            )

            HStack(spacing: 8) {
                ForEach(vorschlag.alternativen, id: \.self) { alt in
                    Button("In \(DropVorschlag.kategoriesText(alt))") {
                        dropdown.waehleZiel(alt, url: url, fach: fach)
                    }
                    .font(.caption)
                    .buttonStyle(.bordered)
                }
                Spacer()
                Button("Abbrechen") {
                    dropdown.schliessen?()
                }
                .font(.caption)
            }
        }
        .padding(.vertical, 4)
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

    private func erledigtView(kategorie: String, ergebnis: DropErgebnis) -> some View {
        HStack(spacing: 10) {
            Image(systemName: ergebnis == .fehler ? "xmark.circle.fill" : "checkmark.circle.fill")
                .font(.system(size: 20))
                .foregroundStyle(ergebnis == .fehler ? Color.red : Color.green)
            VStack(alignment: .leading, spacing: 2) {
                Text(ergebnis.text)
                    .font(.headline)
                Text("in \(DropVorschlag.kategoriesText(kategorie))")
                    .font(.caption)
                    .foregroundStyle(.secondary)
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

// MARK: - AppKit-Drag-Ziel (Status-Item-Overlay und Popover-Inhalt)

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