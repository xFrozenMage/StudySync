import SwiftUI
import UniformTypeIdentifiers

struct FachDetailView: View {
    @EnvironmentObject var model: AppModel
    let fach: Fach

    private let WOCHENTAGE_KEYS = ["montag", "dienstag", "mittwoch", "donnerstag",
                                   "freitag", "samstag", "sonntag"]

    @State private var folieWoerter: [String] = []
    @State private var uebungWoerter: [String] = []
    @State private var ausschlussWoerter: [String] = []
    @State private var abgabeWoerter: [String] = []
    @State private var plan: [String: String] = [:]
    @State private var syncZeilen: [String] = []
    @State private var zeigeOrdnerPicker = false
    @State private var sucheText = ""
    @State private var suchTreffer: [SuchTreffer] = []
    @State private var suchSuche: String?
    @State private var suchtLaeuft = false
    @State private var zeigeSuchPopover = false
    @State private var zeigeEntfernenDialog = false
    @State private var planSpeicherTimer: Timer?
    /// True, solange der Nutzer ungespeicherte Änderungen in den Editierfeldern
    /// hat. Verhindert, dass `.onChange(of: fach)` (nach jedem runFach-reloadAll)
    /// die frischen Eingaben mit dem Stand von der Platte überschreibt, bevor der
    /// Debounce-Save lief. Wird nach erfolgreichem Speichern zurückgesetzt.
    @State private var ungespeichert = false
    /// Zählt jede Nutzer-Änderung (markiereDirty). Beim Speichern wird der Zähler
    /// geschnappschusst; der Completion setzt ungespeichert nur zurück, wenn in
    /// der Zwischenzeit keine NEUE Änderung dazukam (sonst würde ein Edit, der
    /// während des Speicherns getippt wurde, fälschlich als gespeichert gelten).
    @State private var editZaehler = 0
    /// Erlaubt das Übernehmen von Modellwerten, ohne jedes Feld als "geändert"
    /// zu markieren (Schutz gegen Selbstauslösung der Feld-onChange-Handler).
    @State private var uebernehmeGerade = false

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
                    TextField("Dateien durchsuchen …", text: $sucheText)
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

            ScrollView {
                VStack(alignment: .leading, spacing: 24) {
                    abschnitt("Stichworte für Folien") {
                        RegelChips(woerter: $folieWoerter)
                    }
                    abschnitt("Stichworte für Übungen") {
                        RegelChips(woerter: $uebungWoerter)
                    }
                    abschnitt("Ausschluss (kommen nach Sonstiges/)") {
                        RegelChips(woerter: $ausschlussWoerter)
                    }
                    abschnitt("Stichworte für das Abgabedatum") {
                        RegelChips(woerter: $abgabeWoerter)
                        Text("Worte, nach denen das Abgabedatum steht (z. B. „Abgabe“ oder „Deadline“). Wird vor Regex und KI bevorzugt; die 5 Wörter davor und danach gehen an die Extraktion.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    abschnitt("Sync-Zeitplan") {
                        PlanEditor(plan: $plan, onAenderung: speicherePlanSofort)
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
                            if syncLogNotEmpty {
                                ScrollView {
                                    Text(syncLogText)
                                        .font(.system(.footnote, design: .monospaced))
                                        .frame(maxWidth: .infinity, alignment: .leading)
                                }
                                .frame(maxHeight: 200)
                                .background(Color(nsColor: .textBackgroundColor))
                                .clipShape(RoundedRectangle(cornerRadius: 6))
                            }
                        }
                    }
                }
                .padding(20)
            }
        }
        .padding(20)
        .onAppear {
            uebernehmeNeu(fach)
        }
        .onChange(of: fach) { _, neuerFach in
            // Solange ungespeichert, NICHT übernehmen (siehe ungespeichert).
            guard !ungespeichert else { return }
            uebernehmeNeu(neuerFach)
        }
        .onChange(of: folieWoerter) { _, _ in markiereDirty() }
        .onChange(of: uebungWoerter) { _, _ in markiereDirty() }
        .onChange(of: ausschlussWoerter) { _, _ in markiereDirty() }
        .onChange(of: abgabeWoerter) { _, _ in markiereDirty() }
        .onChange(of: plan) { _, _ in markiereDirty() }
        .fileImporter(isPresented: $zeigeOrdnerPicker, allowedContentTypes: [.folder], allowsMultipleSelection: false) { result in
            if case .success(let urls) = result, let url = urls.first {
                _ = url.startAccessingSecurityScopedResource()
                model.runFach(["fach", "set-pfad", "--id", "\(fach.id)", "--pfad", url.path])
            }
        }
        .onDisappear {
            planSpeicherTimer?.invalidate()
            planSpeicherTimer = nil
            speichern()
        }
    }

    private var syncLogNotEmpty: Bool { !syncZeilen.isEmpty }
    private var syncLogText: String { syncZeilen.joined(separator: "\n") }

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
        guard !uebernehmeGerade else { return }
        editZaehler += 1
        ungespeichert = true
    }

    /// Übernimmt Modellwerte in die @State-Felder, ohne Dirty zu markieren
    /// (uebernehmeGerade unterdrückt die Feld-onChange-Handler).
    private func uebernehmeNeu(_ neuerFach: Fach) {
        uebernehmeGerade = true
        folieWoerter = neuerFach.regeln.folie
        uebungWoerter = neuerFach.regeln.uebung
        ausschlussWoerter = neuerFach.regeln.ausschluss
        abgabeWoerter = neuerFach.extraktion?.suchbegriffe ?? []
        plan = neuerFach.plan
        uebernehmeGerade = false
        ungespeichert = false
    }

    private func speichern(kette: (() -> Void)? = nil) {
        // Ein kombinierter Python-Aufruf statt drei getrennten (set-regeln →
        // set-extraktion → set-plan): Die Fachansicht schreibt alles in einem
        // Schreibvorgang (run.py fach set-all), das macht Speichern spürbar
        // flüssiger und vermeidet drei reloadAll()-Zyklen.
        var args = [
            "fach", "set-all", "--id", "\(fach.id)",
            "--folie", folieWoerter.joined(separator: ", "),
            "--uebung", uebungWoerter.joined(separator: ", "),
            "--ausschluss", ausschlussWoerter.joined(separator: ", "),
            "--woerter", abgabeWoerter.joined(separator: ", "),
        ]
        // Alle 7 Tage explizit übergeben – deaktivierte (leere) Tage erhalten
        // ein leeres "" und werden so in der config.json entfernt.
        for tag in WOCHENTAGE_KEYS {
            args += ["--\(tag)", plan[tag] ?? ""]
        }
        let zaehlerBeimStart = editZaehler
        model.runFach(args) {
            // Save abgeschlossen (reloadAll lief bereits). Doch nur zurücksetzen,
            // wenn der Nutzer während des Speichervorgangs NICHTS weiter editiert
            // hat – sonst bleibt ungespeichert aktiv und schützt den neuen Stand.
            if editZaehler == zaehlerBeimStart {
                ungespeichert = false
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
        // Struktur (kein weak möglich); @State liest über die State-Storage
        // immer die AKTUELLEN Werte, und onDisappear invalidiert den Timer.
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
        syncZeilen = []
        speichern {
            self.model.syncFach(id: id, onLine: { zeile in
                syncZeilen.append(zeile)
            }, completion: { _ in })
        }
    }
}