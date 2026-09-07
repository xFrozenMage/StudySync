import SwiftUI
import UniformTypeIdentifiers

struct FachDetailView: View {
    @EnvironmentObject var model: AppModel
    let fach: Fach

    @State private var folieWoerter: [String] = []
    @State private var uebungWoerter: [String] = []
    @State private var ausschlussWoerter: [String] = []
    @State private var plan: [String: String] = [:]
    @State private var syncZeilen: [String] = []
    @State private var zeigeOrdnerPicker = false
    @State private var sucheText = ""
    @State private var suchTreffer: [SuchTreffer] = []
    @State private var suchSuche: String?
    @State private var suchtLaeuft = false
    @State private var zeigeSuchPopover = false
    @State private var abgaben: [Abgabetermin] = []
    @State private var abgabenBestaetigt: Set<String> = []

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
                    model.runFach(["fach", "remove", "--name", fach.name])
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
                    abschnitt("Sync-Zeitplan") {
                        PlanEditor(plan: $plan)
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
                                        model.runFach(["fach", "set-pfad", "--name", fach.name, "--pfad", ""])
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
                            if sycLogNotEmpty {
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
                    abschnitt("Nächste Abgaben") {
                        abgabenInhalt
                    }
                }
                .padding(20)
            }
        }
        .padding(20)
        .onAppear {
            folieWoerter = fach.regeln.folie
            uebungWoerter = fach.regeln.uebung
            ausschlussWoerter = fach.regeln.ausschluss
            plan = fach.plan
            ladeAbgaben()
        }
        .fileImporter(isPresented: $zeigeOrdnerPicker, allowedContentTypes: [.folder], allowsMultipleSelection: false) { result in
            if case .success(let urls) = result, let url = urls.first {
                _ = url.startAccessingSecurityScopedResource()
                model.runFach(["fach", "set-pfad", "--name", fach.name, "--pfad", url.path])
            }
        }
        .onChange(of: fach) { _, _ in
            folieWoerter = fach.regeln.folie
            uebungWoerter = fach.regeln.uebung
            ausschlussWoerter = fach.regeln.ausschluss
            plan = fach.plan
            ladeAbgaben()
        }
        .onChange(of: model.abgabenRevision) { _, _ in
            ladeAbgaben()
        }
        .onDisappear {
            speichern()
        }
    }

    private var sycLogNotEmpty: Bool { syncZeilen.count > 1 }
    private var syncLogText: String { syncZeilen.joined(separator: "\n") }

    private var zielText: String {
        if let pfad = fach.pfad, !pfad.isEmpty {
            return pfad
        }
        let base = model.engine.projectDir.appendingPathComponent("downloads")
        return base.appendingPathComponent(fach.name).path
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

    // MARK: - Abgabetermine

    @ViewBuilder
    private var abgabenInhalt: some View {
        VStack(alignment: .leading, spacing: 8) {
            if abgaben.isEmpty {
                Text("Keine Abgabetermine erkannt (durchsucht Uebungen/ der Downloads).")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            } else {
                ForEach(abgaben) { termin in
                    HStack(alignment: .top, spacing: 10) {
                        Image(systemName: abgabenBestaetigt.contains(termin.quelle) ? "checkmark.circle.fill" : "clock.badge.exclamationmark")
                            .foregroundStyle(abgabenBestaetigt.contains(termin.quelle) ? Color.green : Color.orange)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(termin.titel)
                                .font(.body)
                            Text(termin.quelle)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            if let hinweis = termin.hinweis, !abgabenBestaetigt.contains(termin.quelle) {
                                Text("⚠ \(hinweis)")
                                    .font(.caption)
                                    .foregroundStyle(.orange)
                            }
                        }
                        Spacer()
                        if abgabenBestaetigt.contains(termin.quelle) {
                            Text("In Erinnerungen")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        } else {
                            Button("Bestätigen", action: { bestaetigeAbgabe(termin) })
                                .buttonStyle(.bordered)
                        }
                    }
                    .padding(.vertical, 2)
                }
                Button {
                    ErinnerungenStore.shared.oeffneErinnerungen()
                } label: {
                    Label("Erinnerungen öffnen", systemImage: "arrow.up.right")
                }
                .padding(.top, 4)
            }
            Text("Erkannte Termine nach jedem Sync. „Bestätigen“ legt eine Erinnerung an.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    private func ladeAbgaben() {
        let id = fach.id
        let ordner = fachOrdner().appendingPathComponent("Uebungen")
        let speicher = AbgabenSpeicher(projektDir: model.engine.projectDir)
        Task {
            let ergebnisse = await Task.detached(priority: .userInitiated) {
                TerminExtraktor.extrahiereUebungen(in: ordner)
            }.value
            abgaben = ergebnisse
            abgabenBestaetigt = speicher.bestaetigteQuellen(fachId: id)
            sendeAbgabeVorschlaegeWennNeu(speicher: speicher, termine: ergebnisse)
        }
    }

    /// Benachrichtigt einmalig über neue, noch unbestätigte Termine (mit „In Erinnerungen“-Aktion).
    private func sendeAbgabeVorschlaegeWennNeu(speicher: AbgabenSpeicher, termine: [Abgabetermin]) {
        let offen = termine.filter { !abgabenBestaetigt.contains($0.quelle) }
        guard !offen.isEmpty else { return }
        let fingerprint = speicher.vorschlagsFingerprint(fachId: fach.id, termine: termine)
        guard speicher.markiereVorgeschlagen(fachId: fach.id, fingerprint: fingerprint) else { return }
        let quellen = offen.map { $0.quelle }
        let zeilen = offen.prefix(4).map { "• \($0.titel)" }.joined(separator: "\n")
        let mehr = offen.count > 4 ? "\n… und \(offen.count - 4) weitere" : ""
        Benachrichtigung.sendeAbgabenVorschlag(
            titel: "Abgabetermine gefunden",
            body: "\(fach.name):\n\(zeilen)\(mehr)",
            fachId: fach.id,
            quellen: quellen
        )
    }

    private func bestaetigeAbgabe(_ termin: Abgabetermin) {
        abgabenBestaetigt.insert(termin.quelle)
        let speicher = AbgabenSpeicher(projektDir: model.engine.projectDir)
        speicher.markiereBestaetigt(fachId: fach.id, quelle: termin.quelle)
        ErinnerungenStore.shared.bestaetige(
            termin: termin,
            fachName: fach.name,
            hinweisDatum: "\(termin.datumKurz), \(termin.zeitKurz.isEmpty ? "ganztags" : termin.zeitKurz + " Uhr")"
        )
        model.abgabenRevision += 1
    }

    private func abschnitt<Content: View>(_ titel: String, @ViewBuilder inhalt: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(titel).font(.headline)
            inhalt()
        }
    }

    private func speichern(kette: (() -> Void)? = nil) {
        let args = [
            "fach", "set-regeln", "--name", fach.name,
            "--folie", folieWoerter.joined(separator: ", "),
            "--uebung", uebungWoerter.joined(separator: ", "),
            "--ausschluss", ausschlussWoerter.joined(separator: ", "),
        ]
        model.runFach(args) {
            speicherePlan(kette: kette)
        }
    }

    private func speicherePlan(kette: (() -> Void)? = nil) {
        var args = ["fach", "set-plan", "--name", fach.name]
        for (tag, zeit) in plan {
            args += ["--\(tag)", zeit]
        }
        model.runFach(args, completion: kette)
    }

    private func sync() {
        // Erst Regeln/Plan gespeichert abwarten, dann dieses Fach über die ID synchronisieren -
        // sonst kann der Sync mit den alten Regeln starten.
        let id = fach.id
        syncZeilen = []
        speichern {
            self.model.syncFach(id: id, onLine: { zeile in
                syncZeilen.append(zeile)
            }, completion: {
                self.ladeAbgaben()
            })
        }
    }
}