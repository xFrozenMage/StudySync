import SwiftUI
import UniformTypeIdentifiers

/// Alle noch nicht gespeicherten Editierwerte der Fachansicht.
/// Als KLASSE (Referenztyp) gehalten: Der Debounce-Timer und die Save-
/// Completion-Closures fangen so nie eine veraltete struct-Kopie der View
/// ein. Wenn der Nutzer innerhalb der 0,6-s-Debouncezeit weitere Felder
/// (z. B. Stichworte) ändert, liest der Timer über dieses Objekt IMMER den
/// aktuellen Stand und speichert nicht den Zustand von vorher.
final class FachEditiertState: ObservableObject {
    @Published var folieWoerter: [String] = []
    @Published var uebungWoerter: [String] = []
    @Published var ausschlussWoerter: [String] = []
    @Published var abgabeWoerter: [String] = []
    @Published var plan: [String: [String]] = [:]
    /// True, solange der Nutzer ungespeicherte Änderungen in den Editierfeldern
    /// hat. Verhindert, dass `.onChange(of: fach)` (nach jedem runFach-reloadAll)
    /// die frischen Eingaben mit dem Stand von der Platte überschreibt, bevor der
    /// Debounce-Save lief. Wird nach erfolgreichem Speichern zurückgesetzt.
    @Published var ungespeichert = false
    /// Zählt jede Nutzer-Änderung (markiereDirty). Beim Speichern wird der Zähler
    /// geschnappschusst; der Completion setzt ungespeichert nur zurück, wenn in
    /// der Zwischenzeit keine NEUE Änderung dazukam (sonst würde ein Edit, der
    /// während des Speicherns getippt wurde, fälschlich als gespeichert gelten).
    @Published var editZaehler = 0
    /// Erlaubt das Übernehmen von Modellwerten, ohne jedes Feld als "geändert"
    /// zu markieren (Schutz gegen Selbstauslösung der Feld-onChange-Handler).
    @Published var uebernehmeGerade = false
}

struct FachDetailView: View {
    @EnvironmentObject var model: AppModel
    let fach: Fach

    private let WOCHENTAGE_KEYS = ["montag", "dienstag", "mittwoch", "donnerstag",
                                   "freitag", "samstag", "sonntag"]

    @StateObject private var edit = FachEditiertState()
    @State private var syncEintraege: [SyncEintrag] = []
    @State private var zeigeOrdnerPicker = false
    @State private var sucheText = ""
    @State private var sucheBegonnen = false
    @State private var suchTreffer: [SuchTreffer] = []
    @State private var suchSuche: String?
    @State private var suchtLaeuft = false
    @State private var zeigeSuchPopover = false
    @State private var zeigeEntfernenDialog = false
    @State private var planSpeicherTimer: Timer?
    @State private var timelineWochen: [TimelineWoche] = []
    @State private var timelineSichtbar = AppEinstellungen.timelineAnzeigen
    @State private var vorlageGespeichert = false
    @State private var vorlageTimer: Timer?

    var body: some View {
        VStack(alignment: .leading, spacing: 24) {
            HStack(alignment: .firstTextBaseline) {
                Text(fach.name)
                    .font(.title2.bold())
                Text("ID \(fach.id)")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                if fach.quelle == "web" || fach.quelle == "html" {
                    Text("von anderer Website")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                HStack(spacing: 6) {
                    Image(systemName: "magnifyingglass")
                        .foregroundStyle(.secondary)
                    TextField("Enter zum Durchsuchen …", text: $sucheText)
                        .textFieldStyle(.roundedBorder)
                        .frame(width: 200)
                        .onSubmit { starteSuche() }
                    if suchtLaeuft {
                        ProgressView().controlSize(.small)
                    }
                }
                .help("Suche startet mit Enter; durchsucht Dateinamen und PDF-Inhalte des Faches")
                .popover(isPresented: $zeigeSuchPopover, arrowEdge: .bottom) {
                    if let suchbegriff = suchSuche {
                        FachSucheErgebnisView(suchbegriff: suchbegriff, treffer: suchTreffer, ordner: fachOrdner())
                    }
                }
                Button("Als Vorlage speichern") {
                    model.runFach(["fach", "set-vorlage", "--id", "\(fach.id)"])
                    vorlageGespeichert = true
                    vorlageTimer?.invalidate()
                    vorlageTimer = Timer.scheduledTimer(withTimeInterval: 3, repeats: false) { _ in
                        Task { @MainActor in self.vorlageGespeichert = false }
                    }
                }
                .help("Speichert Regeln, Abgabe-Stichworte und Sync-Zeitplan dieses Faches als Vorlage für neue Fächer")
                if vorlageGespeichert {
                    Label("Vorlage gespeichert", systemImage: "checkmark")
                        .labelStyle(.iconOnly)
                        .foregroundStyle(.green)
                        .help("Vorlage gespeichert")
                }
                Button("Entfernen", role: .destructive) {
                    zeigeEntfernenDialog = true
                }
                .confirmationDialog(
                    "„\(fach.name)“ wirklich entfernen?",
                    isPresented: $zeigeEntfernenDialog,
                    titleVisibility: .visible
                ) {
                    Button("Entfernen", role: .destructive) {
                        model.runFach(["fach", "remove", "--id", "\(fach.id)"])
                    }
                    Button("Abbrechen", role: .cancel) {}
                } message: {
                    Text("Nur der Eintrag wird aus der App entfernt. Die heruntergeladenen Dateien im Zielordner bleiben erhalten.")
                }
            }

            if (fach.quelle == "web" || fach.quelle == "html"), let link = fach.link {
                Text(link)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
            }

            ScrollViewReader { proxy in
                ScrollView {
                    VStack(alignment: .leading, spacing: 24) {
                        abschnitt("Stichworte für Folien") {
                            RegelChips(woerter: $edit.folieWoerter)
                        }
                        abschnitt("Stichworte für Übungen") {
                            RegelChips(woerter: $edit.uebungWoerter)
                        }
                        abschnitt("Ausschluss (kommen nach Sonstiges/)") {
                            RegelChips(woerter: $edit.ausschlussWoerter)
                        }
                        abschnitt("Stichworte für das Abgabedatum") {
                            RegelChips(woerter: $edit.abgabeWoerter)
                            Text("Worte, nach denen das Abgabedatum steht (z. B. „Abgabe“ oder „Deadline“). Wird vor Regex und KI bevorzugt; die 5 Wörter davor und danach gehen an die Extraktion.")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        abschnitt("Sync-Zeitplan") {
                            PlanEditor(plan: $edit.plan, onAenderung: speicherePlanSofort)
                            Text(model.autoSyncInfo)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        abschnitt("Zielordner") {
                            VStack(alignment: .leading, spacing: 8) {
                                Text(zielText)
                                    .font(.body.monospaced())
                                    .textSelection(.enabled)
                                HStack {
                                    Button("Auswählen …") {
                                        zeigeOrdnerPicker = true
                                    }
                                    if fach.pfad != nil {
                                        Button("Zurücksetzen") {
                                            model.runFach(["fach", "set-pfad", "--id", "\(fach.id)", "--pfad", ""])
                                        }
                                    }
                                }
                                Text("Dieses Fach speichert dann direkt in dem gewählten Ordner – Folien/, Uebungen/ und Sonstiges/ entstehen dort.")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }
                        abschnitt("Synchronisation") {
                            VStack(alignment: .leading, spacing: 10) {
                                HStack {
                                    Button {
                                        sync()
                                    } label: {
                                        if model.syncRunning {
                                            ProgressView().controlSize(.small)
                                        } else {
                                            Text("Jetzt synchen")
                                        }
                                    }
                                    .disabled(model.syncRunning)
                                    .buttonStyle(.borderedProminent)
                                    Text("Lädt das Fach herunter und sortiert es nach den Regeln.")
                                        .font(.subheadline)
                                        .foregroundStyle(.secondary)
                                }
                                if !syncEintraege.isEmpty {
                                    syncKacheln
                                    syncVerlauf
                                }
                            }
                        }
                        if timelineSichtbar {
                            abschnitt("Semester-Historie") {
                                TimelinePanel(wochen: timelineWochen, sucheText: sucheText)
                            }
                            .id("semester-historie")
                        }
                    }
                    .padding(20)
                }
                .onChange(of: sucheText) { _, neu in
                    let leer = neu.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                    if leer {
                        sucheBegonnen = false
                    } else if sucheBegonnen == false {
                        sucheBegonnen = true
                        withAnimation(.easeInOut(duration: 0.4)) {
                            proxy.scrollTo("semester-historie", anchor: .top)
                        }
                    }
                }
            }
        }
        .padding(20)
        .onAppear {
            uebernehmeNeu(fach)
            ladeTimeline()
        }
        .onChange(of: fach) { _, neuerFach in
            // Solange ungespeichert, NICHT übernehmen (siehe ungespeichert).
            guard !edit.ungespeichert else { return }
            uebernehmeNeu(neuerFach)
            ladeTimeline()
        }
        .onChange(of: edit.folieWoerter) { _, _ in markiereDirty() }
        .onChange(of: edit.uebungWoerter) { _, _ in markiereDirty() }
        .onChange(of: edit.ausschlussWoerter) { _, _ in markiereDirty() }
        .onChange(of: edit.abgabeWoerter) { _, _ in markiereDirty() }
        .onChange(of: edit.plan) { _, _ in markiereDirty() }
        .onChange(of: model.syncRunning) { _, laeuft in
            if !laeuft {
                ladeTimeline()
            }
        }
        .fileImporter(isPresented: $zeigeOrdnerPicker, allowedContentTypes: [.folder], allowsMultipleSelection: false) { result in
            if case .success(let urls) = result, let url = urls.first {
                _ = url.startAccessingSecurityScopedResource()
                model.runFach(["fach", "set-pfad", "--id", "\(fach.id)", "--pfad", url.path])
            }
        }
        .onDisappear {
            planSpeicherTimer?.invalidate()
            planSpeicherTimer = nil
            vorlageTimer?.invalidate()
            vorlageTimer = nil
            speichern()
        }
        .onReceive(NotificationCenter.default.publisher(for: .timelineAnzeigenGeaendert)) { _ in
            timelineSichtbar = AppEinstellungen.timelineAnzeigen
            if timelineSichtbar {
                ladeTimeline()
            }
        }
    }

    // MARK: - Grafischer Sync-Verlauf

    /// Ein Eintrag im grafischen Sync-Verlauf („Was wird gerade getan“).
    private struct SyncEintrag: Identifiable {
        let id = UUID()
        let status: SyncStatus
        let name: String
    }

    private enum SyncStatus {
        case neu, aktualisiert, uebersprungen, fehler

        var symbol: String {
            switch self {
            case .neu: return "arrow.down.circle.fill"
            case .aktualisiert: return "arrow.triangle.2.circlepath.circle.fill"
            case .uebersprungen: return "minus.circle.fill"
            case .fehler: return "xmark.circle.fill"
            }
        }

        var farbe: Color {
            switch self {
            case .neu: return .green
            case .aktualisiert: return .blue
            case .uebersprungen: return .orange
            case .fehler: return .red
            }
        }

        var kurz: String {
            switch self {
            case .neu: return "neu"
            case .aktualisiert: return "aktualisiert"
            case .uebersprungen: return "übersprungen"
            case .fehler: return "fehler"
            }
        }
    }

    private struct SyncZaehler {
        var neu = 0
        var aktualisiert = 0
        var uebersprungen = 0
        var fehler = 0
    }

    private var syncZaehler: SyncZaehler {
        syncEintraege.reduce(into: SyncZaehler()) { z, eintrag in
            switch eintrag.status {
            case .neu: z.neu += 1
            case .aktualisiert: z.aktualisiert += 1
            case .uebersprungen: z.uebersprungen += 1
            case .fehler: z.fehler += 1
            }
        }
    }

    private var syncKacheln: some View {
        let z = syncZaehler
        return HStack(spacing: 8) {
            SyncKachel(icon: "arrow.down.circle.fill", farbe: .green, zahl: z.neu, label: "Neu")
            SyncKachel(icon: "arrow.triangle.2.circlepath.circle.fill", farbe: .blue, zahl: z.aktualisiert, label: "Aktualisiert")
            SyncKachel(icon: "minus.circle.fill", farbe: .orange, zahl: z.uebersprungen, label: "Übersprungen")
            SyncKachel(icon: "xmark.circle.fill", farbe: .red, zahl: z.fehler, label: "Fehler")
        }
    }

    private var syncVerlauf: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 2) {
                ForEach(syncEintraege.reversed()) { eintrag in
                    HStack(spacing: 8) {
                        Image(systemName: eintrag.status.symbol)
                            .foregroundStyle(eintrag.status.farbe)
                        Text(eintrag.name)
                            .font(.system(.footnote, design: .monospaced))
                            .lineLimit(1)
                            .truncationMode(.middle)
                        Spacer()
                        Text(eintrag.status.kurz)
                            .font(.caption2)
                            .foregroundStyle(eintrag.status.farbe)
                    }
                    .padding(.vertical, 2)
                }
            }
            .padding(8)
        }
        .frame(maxHeight: 200)
        .background(Color(nsColor: .textBackgroundColor))
        .clipShape(RoundedRectangle(cornerRadius: 6))
    }

    /// Wandelt eine Sync-Zeile des Python-Cores in einen grafischen Eintrag um.
    /// Nur eingerückte Datei-Marker (zwei Leerzeichen) werden ausgewertet –
    /// "[ok] Auto-Login …" (Spalte 0) ist kein Download. Alles andere wird
    /// ignoriert: minimale, aufgeräumte Anzeige ohne Roh-Text.
    private func parseSyncZeile(_ zeile: String) -> SyncEintrag? {
        guard zeile.hasPrefix("  [") else { return nil }
        let inhalt = String(zeile.dropFirst(3))
        guard let end = inhalt.firstIndex(of: "]") else { return nil }
        let marker = String(inhalt[..<end])
        let rest = String(inhalt[inhalt.index(after: end)...]).trimmingCharacters(in: .whitespaces)

        switch marker {
        case "ok", "neu":
            return SyncEintrag(status: .neu, name: syncDateiname(aus: rest, marker: marker))
        case "version":
            return SyncEintrag(status: .aktualisiert, name: syncVersionDatei(aus: rest) ?? rest)
        case "überspringen":
            var name = rest
            if let c = rest.range(of: ": ") {
                name = String(rest[c.upperBound...])
            }
            return SyncEintrag(status: .uebersprungen, name: name)
        case "fehler":
            return SyncEintrag(status: .fehler, name: rest)
        default:
            return nil
        }
    }

    /// Dateiname aus "[ok] name (via …)" bzw. "[neu] name -> ziel".
    private func syncDateiname(aus rest: String, marker: String) -> String {
        var name = rest
        if let pfeil = rest.range(of: " ->"), marker == "neu" {
            name = String(rest[..<pfeil.lowerBound]).trimmingCharacters(in: .whitespaces)
        } else if let klammer = rest.range(of: " ("), marker == "ok" {
            name = String(rest[..<klammer.lowerBound])
        }
        return name
    }

    /// Dateiname aus "[version] datei=<Name> pfad=<Pfad>".
    private func syncVersionDatei(aus rest: String) -> String? {
        for teil in rest.split(separator: " ") where teil.hasPrefix("datei=") {
            return String(teil.dropFirst("datei=".count))
        }
        return nil
    }

    private var zielText: String {
        fachOrdner().path
    }

    private func fachOrdner() -> URL {
        if let pfad = fach.pfad, !pfad.isEmpty {
            return URL(fileURLWithPath: pfad)
        }
        let base: URL
        if let cfg = try? model.engine.loadConfig() {
            base = URL(fileURLWithPath: cfg.download_dir)
        } else {
            base = model.engine.projectDir.appendingPathComponent("downloads")
        }
        return base.appendingPathComponent(sanitize(fach.name))
    }

    private func sanitize(_ name: String) -> String {
        var s = name
        for ch in "\\/:*?\"<>|" {
            s = s.replacingOccurrences(of: String(ch), with: "_")
        }
        let t = s.trimmingCharacters(in: .whitespacesAndNewlines)
        return t.isEmpty ? "kurs" : t
    }

    private func starteSuche(_ text: String? = nil) {
        let begriff = (text ?? sucheText).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !begriff.isEmpty else {
            zeigeSuchPopover = false
            return
        }
        suchSuche = begriff
        suchtLaeuft = true
        zeigeSuchPopover = true
        let ordner = fachOrdner()
        Task {
            let ergebnisse = await Task.detached(priority: .userInitiated) {
                SuchService().begriffeSuche(in: ordner, begriff: begriff)
            }.value
            suchTreffer = ergebnisse
            suchtLaeuft = false
        }
    }

    private func abschnitt<Content: View>(_ titel: String, @ViewBuilder inhalt: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(titel).font(.headline)
            inhalt()
        }
    }

    /// Ein Nutzer hat in einem Editierfeld etwas geändert → ab jetzt nicht mehr
    /// von `.onChange(of: fach)` überschreiben lassen (bis zum nächsten Speichern).
    private func markiereDirty() {
        guard !edit.uebernehmeGerade else { return }
        edit.editZaehler += 1
        edit.ungespeichert = true
    }

    /// Übernimmt Modellwerte in die Editierfelder, ohne Dirty zu markieren
    /// (uebernehmeGerade unterdrückt die Feld-onChange-Handler).
    private func uebernehmeNeu(_ neuerFach: Fach) {
        edit.uebernehmeGerade = true
        edit.folieWoerter = neuerFach.regeln.folie
        edit.uebungWoerter = neuerFach.regeln.uebung
        edit.ausschlussWoerter = neuerFach.regeln.ausschluss
        edit.abgabeWoerter = neuerFach.extraktion?.suchbegriffe ?? []
        edit.plan = neuerFach.plan
        edit.uebernehmeGerade = false
        edit.ungespeichert = false
    }

    private func speichern(kette: (() -> Void)? = nil) {
        // Ein kombinierter Python-Aufruf statt drei getrennten (set-regeln →
        // set-extraktion → set-plan): Die Fachansicht schreibt alles in einem
        // Schreibvorgang (run.py fach set-all), das macht Speichern spürbar
        // flüssiger und vermeidet drei reloadAll()-Zyklen.
        var args = [
            "fach", "set-all", "--id", "\(fach.id)",
            "--folie", edit.folieWoerter.joined(separator: ", "),
            "--uebung", edit.uebungWoerter.joined(separator: ", "),
            "--ausschluss", edit.ausschlussWoerter.joined(separator: ", "),
            "--woerter", edit.abgabeWoerter.joined(separator: ", "),
        ]
        // Alle 7 Tage explizit übergeben – deaktivierte (leere) Tage erhalten
        // ein leeres "" und werden so in der config.json entfernt.
        for tag in WOCHENTAGE_KEYS {
            args += ["--\(tag)", (edit.plan[tag] ?? []).joined(separator: ", ")]
        }
        let zaehlerBeimStart = edit.editZaehler
        model.runFach(args) {
            // Save abgeschlossen (reloadAll lief bereits). Doch nur zurücksetzen,
            // wenn der Nutzer während des Speichervorgangs NICHTS weiter editiert
            // hat – sonst bleibt ungespeichert aktiv und schützt den neuen Stand.
            if edit.editZaehler == zaehlerBeimStart {
                edit.ungespeichert = false
            }
            kette?()
        }
    }

    /// Speichert den Plan sofort (debounced), damit ein schnelles Fach-Wechseln
    /// den Zustand nicht verliert – nicht erst im onDisappear warten.
    ///
    /// Wichtig: Dabei werden auch die Stichworte (folieWoerter/uebungWoerter/
    /// ausschlussWoerter) mitgespeichert. runFach ruft nach jedem Schreiben
    /// reloadAll() auf, und `.onChange(of: fach)` überschreibt die @State-Felder
    /// mit dem Stand von der Platte – ein reines set-plan würde also die noch
    /// NICHT gespeicherten Stichwort-Änderungen des Nutzers verwerfen.
    private func speicherePlanSofort() {
        planSpeicherTimer?.invalidate()
        // Die Timer-Closure hält zwar eine struct-Kopie von self, aber alle
        // Editierwerte sind Referenzen (edit: FachEditiertState, model):
        // Kopien teilen exakt dasselbe Objekt → speichern() liest und schreibt
        // IMMER den aktuellen Stand, auch wenn der Nutzer in den 0,6 s noch
        // weitere Felder ändert (kein veralteter Captured State).
        planSpeicherTimer = Timer.scheduledTimer(withTimeInterval: 0.6, repeats: false) { _ in
            Task { @MainActor in
                self.speichern()
            }
        }
    }

    private func sync() {
        // Erst Regeln/Plan gespeichert abwarten, dann dieses Fach über die ID synchronisieren -
        // sonst kann der Sync mit den alten Regeln starten.
        let id = fach.id
        syncEintraege = []
        speichern {
            self.model.syncFach(id: id, onLine: { zeile in
                if let eintrag = self.parseSyncZeile(zeile) {
                    self.syncEintraege.append(eintrag)
                }
            }, completion: { _ in })
        }
    }

    /// Baut die Semester-Historie aus dem Fach-Zielordner neu auf (Hintergrund-Scan).
    private func ladeTimeline() {
        let fach = self.fach
        let engine = self.model.engine
        Task.detached(priority: .utility) {
            let wochen = TimelineScanner.scan(fach: fach, engine: engine)
            await MainActor.run {
                self.timelineWochen = wochen
            }
        }
    }
}

/// Kleine Zähler-Kachel im grafischen Sync-Verlauf („3 Neu“, „1 Fehler“ …).
private struct SyncKachel: View {
    let icon: String
    let farbe: Color
    let zahl: Int
    let label: String

    var body: some View {
        VStack(spacing: 4) {
            Image(systemName: icon)
                .foregroundStyle(farbe)
            Text("\(zahl)")
                .font(.headline.monospacedDigit())
            Text(label)
                .font(.caption2)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 8)
        .background(Color(nsColor: .textBackgroundColor).opacity(0.5))
        .clipShape(RoundedRectangle(cornerRadius: 8))
    }
}