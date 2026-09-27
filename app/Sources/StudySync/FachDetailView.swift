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

// MARK: - Fach-Tabs (Apple Native Tab-Navigation)

enum FachTab: String, CaseIterable, Identifiable {
    case uebersicht = "Übersicht"
    case dateien = "Dateien"
    case abgaben = "Abgaben"
    case altklausuren = "Altklausuren"
    case regeln = "Regeln & Sync"

    var id: String { rawValue }

    var icon: String {
        switch self {
        case .uebersicht: return "square.grid.2x2"
        case .dateien: return "folder"
        case .abgaben: return "tray.and.arrow.up"
        case .altklausuren: return "graduationcap"
        case .regeln: return "slider.horizontal.3"
        }
    }
}

// MARK: - Hauptansicht

struct FachDetailView: View {
    @EnvironmentObject var model: AppModel
    let fach: Fach

    private let WOCHENTAGE_KEYS = ["montag", "dienstag", "mittwoch", "donnerstag",
                                   "freitag", "samstag", "sonntag"]

    @StateObject private var edit = FachEditiertState()
    @State private var ausgewaehlterTab: FachTab = .uebersicht
    @State private var syncEintraege: [SyncEintrag] = []
    @State private var zeigeOrdnerPicker = false
    @State private var sucheText = ""
    @State private var suchTreffer: [SuchTreffer] = []
    @State private var suchSuche: String?
    @State private var suchtLaeuft = false
    @State private var zeigeSuchPopover = false
    @State private var planSpeicherTimer: Timer?
    @State private var timelineWochen: [TimelineWoche] = []
    @State private var timelineSichtbar = AppEinstellungen.timelineAnzeigen
    @State private var cacheUpdateTrigger = UUID()

    // MARK: Berechnete Werte

    private var verfuegbareTabs: [FachTab] {
        if fach.quelle == "ilias" {
            return [.uebersicht, .dateien, .abgaben, .altklausuren, .regeln]
        } else {
            return [.uebersicht, .dateien, .altklausuren, .regeln]
        }
    }

    private var dateienAnzahl: Int {
        timelineWochen.reduce(0) { sum, woche in
            sum + woche.uebungen.count + woche.folien.count + woche.sonstiges.count
        }
    }

    private var offeneAbgaben: [IliasAssignmentEntry] {
        _ = cacheUpdateTrigger
        guard fach.quelle == "ilias",
              let daten = model.gecachteIliasAbgaben(fuer: fach) else { return [] }
        return daten.assignments.filter { $0.isOpen && !$0.isAbgegeben }
    }

    private var naechsteAbgabe: IliasAssignmentEntry? {
        offeneAbgaben.first
    }

    private var zielText: String {
        fachOrdner().path
    }

    // MARK: - Body

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            // 1. Unifizierter Liquid Glass Header (Apple Toolbar / Hero)
            VStack(alignment: .leading, spacing: 12) {
                kopfBereich
                tabLeiste
            }
            .padding(.horizontal, 22)
            .padding(.top, 14)
            .padding(.bottom, 12)
            .background(.ultraThinMaterial)
            .overlay(alignment: .bottom) {
                Divider().opacity(0.4)
            }

            // 2. Aktiver Tab-Inhalt (Pin to top!)
            Group {
                switch ausgewaehlterTab {
                case .uebersicht:
                    uebersichtTab
                case .dateien:
                    dateienTab
                case .abgaben:
                    abgabenTab
                case .altklausuren:
                    altklausurenTab
                case .regeln:
                    regelnTab
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
        .background {
            Color(nsColor: .windowBackgroundColor)
                .ignoresSafeArea(edges: .top)
        }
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
            speichern()
        }
        .onReceive(NotificationCenter.default.publisher(for: .timelineAnzeigenGeaendert)) { _ in
            timelineSichtbar = AppEinstellungen.timelineAnzeigen
            if timelineSichtbar {
                ladeTimeline()
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .abgabenCacheAktualisiert)) { _ in
            cacheUpdateTrigger = UUID()
        }
    }

    // MARK: - 1. Kopfbereich (Apple Native Hero Header)

    private var kopfBereich: some View {
        HStack(alignment: .center, spacing: 14) {
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 8) {
                    Text(fach.name)
                        .font(.system(size: 22, weight: .bold, design: .rounded))
                        .lineLimit(1)

                    Text("ID \(fach.id)")
                        .font(.system(size: 11, weight: .semibold, design: .monospaced))
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2)
                        .background(.ultraThinMaterial, in: Capsule())
                        .overlay(Capsule().stroke(Color.primary.opacity(0.08), lineWidth: 0.5))

                    quelleBadge
                }

                if (fach.quelle == "web" || fach.quelle == "html" || fach.quelle == "daphne" || fach.quelle == "ilias"),
                   let link = fach.link, let url = URL(string: link) {
                    Link(destination: url) {
                        HStack(spacing: 4) {
                            Image(systemName: "arrow.up.right.square")
                                .font(.system(size: 10))
                            Text(url.host ?? link)
                                .font(.system(size: 11, design: .rounded))
                        }
                        .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                    .help("Im Browser öffnen")
                }
            }

            Spacer()

            // Aktionen rechts
            HStack(spacing: 8) {
                // Suchfeld
                suchFeld

                // Finder Button
                Button {
                    model.oeffneImFinder(fach: fach)
                } label: {
                    Image(systemName: "folder")
                        .font(.system(size: 12, weight: .medium))
                        .frame(width: 14, height: 14)
                }
                .buttonStyle(.bordered)
                .controlSize(.regular)
                .help("Im Finder öffnen")

                // Primary Sync Button
                Button {
                    sync()
                } label: {
                    if model.syncRunning {
                        ProgressView().controlSize(.small)
                            .frame(width: 50)
                    } else {
                        Label("Sync", systemImage: "arrow.triangle.2.circlepath")
                            .font(.system(size: 12, weight: .semibold, design: .rounded))
                    }
                }
                .disabled(model.syncRunning)
                .buttonStyle(.borderedProminent)
                .controlSize(.regular)
                .help("Fach synchronisieren und neu sortieren")
            }
        }
    }

    private var quelleBadge: some View {
        Group {
            if fach.quelle == "daphne" {
                HStack(spacing: 4) {
                    Image(systemName: "chevron.left.forwardslash.chevron.right")
                        .font(.system(size: 9, weight: .bold))
                    Text("DaphneTF")
                        .font(.system(size: 10, weight: .semibold, design: .rounded))
                }
                .foregroundStyle(.purple)
                .padding(.horizontal, 7)
                .padding(.vertical, 2.5)
                .background(Color.purple.opacity(0.12), in: Capsule())
                .overlay(Capsule().stroke(Color.purple.opacity(0.25), lineWidth: 0.5))
            } else if fach.quelle == "web" || fach.quelle == "html" {
                HStack(spacing: 4) {
                    Image(systemName: "globe")
                        .font(.system(size: 9, weight: .bold))
                    Text("Website")
                        .font(.system(size: 10, weight: .semibold, design: .rounded))
                }
                .foregroundStyle(.teal)
                .padding(.horizontal, 7)
                .padding(.vertical, 2.5)
                .background(Color.teal.opacity(0.12), in: Capsule())
                .overlay(Capsule().stroke(Color.teal.opacity(0.25), lineWidth: 0.5))
            } else if fach.quelle == "ilias" {
                HStack(spacing: 4) {
                    Image(systemName: "books.vertical.fill")
                        .font(.system(size: 9, weight: .bold))
                    Text("ILIAS")
                        .font(.system(size: 10, weight: .semibold, design: .rounded))
                }
                .foregroundStyle(.blue)
                .padding(.horizontal, 7)
                .padding(.vertical, 2.5)
                .background(Color.blue.opacity(0.12), in: Capsule())
                .overlay(Capsule().stroke(Color.blue.opacity(0.25), lineWidth: 0.5))
            }
        }
    }

    private var suchFeld: some View {
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(.secondary)
            TextField("Dateien & PDFs suchen …", text: $sucheText)
                .textFieldStyle(.plain)
                .font(.system(size: 11, design: .rounded))
                .frame(width: 150)
                .onSubmit { starteSuche() }

            if suchtLaeuft {
                ProgressView().controlSize(.mini)
            } else if !sucheText.isEmpty {
                Button {
                    sucheText = ""
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 9)
        .padding(.vertical, 5)
        .background(.ultraThinMaterial, in: Capsule())
        .overlay(Capsule().stroke(Color.primary.opacity(0.08), lineWidth: 0.8))
        .help("Enter startet Volltextsuche in PDFs & Dateinamen")
        .popover(isPresented: $zeigeSuchPopover, arrowEdge: .bottom) {
            if let suchbegriff = suchSuche {
                FachSucheErgebnisView(suchbegriff: suchbegriff, treffer: suchTreffer, ordner: fachOrdner())
            }
        }
    }

    // MARK: - 2. Liquid Glass Tab Bar

    private var tabLeiste: some View {
        HStack(spacing: 3) {
            ForEach(verfuegbareTabs) { tab in
                let aktiv = ausgewaehlterTab == tab
                Button {
                    withAnimation(.spring(response: 0.28, dampingFraction: 0.8)) {
                        ausgewaehlterTab = tab
                    }
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: tab.icon)
                            .font(.system(size: 11, weight: aktiv ? .semibold : .regular))

                        Text(tab.rawValue)
                            .font(.system(size: 12, weight: aktiv ? .semibold : .medium, design: .rounded))

                        // Dynamischer Abgaben-Badge
                        if tab == .abgaben && !offeneAbgaben.isEmpty {
                            Text("\(offeneAbgaben.count)")
                                .font(.system(size: 9, weight: .bold, design: .rounded))
                                .foregroundStyle(.white)
                                .padding(.horizontal, 5)
                                .padding(.vertical, 1)
                                .background(Color.orange, in: Capsule())
                        }
                    }
                    .foregroundStyle(aktiv ? Color.primary : Color.secondary)
                    .padding(.horizontal, 11)
                    .padding(.vertical, 5.5)
                    .background {
                        if aktiv {
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .fill(.regularMaterial)
                                .shadow(color: Color.black.opacity(0.08), radius: 3, y: 1)
                                .overlay(
                                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                                        .stroke(Color.primary.opacity(0.08), lineWidth: 0.5)
                                )
                        }
                    }
                }
                .buttonStyle(.plain)
            }
        }
        .padding(3)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 11, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 11, style: .continuous)
                .stroke(
                    LinearGradient(
                        colors: [Color.white.opacity(0.18), Color.primary.opacity(0.06)],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    ),
                    lineWidth: 0.8
                )
        )
    }

    // MARK: - Tab 1: Übersicht (Glanceable Apple Dashboard)

    private var uebersichtTab: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                // 3 Liquid Glass Metric-Kacheln
                HStack(spacing: 12) {
                    // Kachel 1: Abgabe-Status
                    if fach.quelle == "ilias" {
                        QuickMetricCard(
                            icon: "tray.and.arrow.up.fill",
                            iconColor: offeneAbgaben.isEmpty ? .green : .orange,
                            title: "Nächste Frist",
                            value: naechsteAbgabe?.title ?? "Keine offenen",
                            subtitle: naechsteAbgabe?.deadlineStr ?? "Alle Blätter abgegeben ✓",
                            badgeText: offeneAbgaben.isEmpty ? "Erledigt" : "Offen (\(offeneAbgaben.count))",
                            badgeColor: offeneAbgaben.isEmpty ? .green : .orange
                        ) {
                            withAnimation(.spring(response: 0.28, dampingFraction: 0.8)) {
                                ausgewaehlterTab = .abgaben
                            }
                        }
                    } else {
                        QuickMetricCard(
                            icon: "slider.horizontal.3",
                            iconColor: .teal,
                            title: "Sortier-Status",
                            value: "Aktiv",
                            subtitle: "\(fach.regeln.folie.count) Folien- / \(fach.regeln.uebung.count) Übungs-Regeln",
                            badgeText: "Bereit",
                            badgeColor: .teal
                        ) {
                            withAnimation(.spring(response: 0.28, dampingFraction: 0.8)) {
                                ausgewaehlterTab = .regeln
                            }
                        }
                    }

                    // Kachel 2: Vorlesungsmaterial
                    QuickMetricCard(
                        icon: "folder.fill",
                        iconColor: .blue,
                        title: "Materialien",
                        value: "\(dateienAnzahl) Dateien",
                        subtitle: "\(timelineWochen.count) Semester-Wochen",
                        badgeText: "Lokal",
                        badgeColor: .blue
                    ) {
                        withAnimation(.spring(response: 0.28, dampingFraction: 0.8)) {
                            ausgewaehlterTab = .dateien
                        }
                    }

                    // Kachel 3: Altklausuren
                    QuickMetricCard(
                        icon: "graduationcap.fill",
                        iconColor: .purple,
                        title: "Prüfungen",
                        value: "KlaDaBa",
                        subtitle: "Klausuren & Protokolle",
                        badgeText: "Verfügbar",
                        badgeColor: .purple
                    ) {
                        withAnimation(.spring(response: 0.28, dampingFraction: 0.8)) {
                            ausgewaehlterTab = .altklausuren
                        }
                    }
                }

                // Synchronisations-Statuskarte (Liquid Glass)
                VStack(alignment: .leading, spacing: 14) {
                    HStack(alignment: .center) {
                        HStack(spacing: 8) {
                            Circle()
                                .fill(model.syncRunning ? Color.orange : Color.green)
                                .frame(width: 8, height: 8)
                            Text(model.syncRunning ? "Synchronisation läuft …" : "Synchronisation bereit")
                                .font(.system(size: 14, weight: .semibold, design: .rounded))
                        }

                        Spacer()

                        Button {
                            sync()
                        } label: {
                            if model.syncRunning {
                                ProgressView().controlSize(.small)
                            } else {
                                Label("Jetzt synchronisieren", systemImage: "arrow.clockwise")
                                    .font(.system(size: 12, weight: .semibold, design: .rounded))
                            }
                        }
                        .disabled(model.syncRunning)
                        .buttonStyle(.borderedProminent)
                        .controlSize(.regular)
                    }

                    if !syncEintraege.isEmpty {
                        Divider()
                            .opacity(0.3)
                        syncKacheln
                        syncVerlauf
                    } else {
                        HStack(spacing: 12) {
                            Label {
                                Text(aktiveTagePlanText)
                                    .font(.system(size: 12, design: .rounded))
                                    .foregroundStyle(.secondary)
                            } icon: {
                                Image(systemName: "clock.arrow.2.circlepath")
                                    .font(.system(size: 12))
                                    .foregroundStyle(.secondary)
                            }

                            Spacer()

                            Button {
                                withAnimation { ausgewaehlterTab = .regeln }
                            } label: {
                                Text("Zeitplan anpassen")
                                    .font(.system(size: 11, weight: .medium, design: .rounded))
                            }
                            .buttonStyle(.link)
                        }
                        .padding(.top, 2)
                    }
                }
                .liquidGlassCard(cornerRadius: 14, padding: 16)

                // Speicherort & Schnellzugriff (Liquid Glass)
                VStack(alignment: .leading, spacing: 10) {
                    HStack(spacing: 8) {
                        Image(systemName: "externaldrive.fill")
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(.secondary)
                        Text("Lokaler Speicherort")
                            .font(.system(size: 13, weight: .semibold, design: .rounded))
                        Spacer()
                    }

                    HStack(spacing: 12) {
                        Text(zielText)
                            .font(.system(size: 11, design: .monospaced))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                            .textSelection(.enabled)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 6)
                            .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 8, style: .continuous))

                        Spacer()

                        Button {
                            model.oeffneImFinder(fach: fach)
                        } label: {
                            Label("Im Finder öffnen", systemImage: "folder")
                                .font(.system(size: 11, weight: .medium, design: .rounded))
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)

                        Button("Ändern …") {
                            zeigeOrdnerPicker = true
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                    }
                }
                .liquidGlassCard(cornerRadius: 14, padding: 14)
            }
            .padding(24)
        }
    }

    private var aktiveTagePlanText: String {
        let tage = WOCHENTAGE_KEYS.filter { !(edit.plan[$0] ?? []).isEmpty }
        if tage.isEmpty { return "Kein automatischer Sync-Zeitplan konfiguriert" }
        return "Automatischer Sync: " + tage.map { $0.prefix(2).capitalized }.joined(separator: ", ")
    }

    // MARK: - Tab 2: Dateien & Historie (Timeline in voller Höhe)

    private var dateienTab: some View {
        Group {
            if timelineSichtbar {
                TimelinePanel(wochen: timelineWochen, sucheText: sucheText)
                    .padding(20)
            } else {
                VStack(spacing: 12) {
                    Image(systemName: "chart.bar.doc.horizontal")
                        .font(.system(size: 36))
                        .foregroundStyle(.secondary)
                    Text("Semester-Historie ist deaktiviert")
                        .font(.system(size: 14, weight: .semibold, design: .rounded))
                    Text("Du kannst die Historie in den Einstellungen aktivieren.")
                        .font(.system(size: 12, design: .rounded))
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    // MARK: - Tab 3: Abgaben (ILIAS)

    private var abgabenTab: some View {
        ScrollView {
            IliasAbgabePanel(fach: fach)
                .padding(20)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    // MARK: - Tab 4: Altklausuren (KlaDaBa)

    private var altklausurenTab: some View {
        ScrollView {
            AltklausurenPanel(fach: fach)
                .padding(20)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    // MARK: - Tab 5: Regeln & Einstellungen (macOS Grouped Form)

    private var regelnTab: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                // 1. Automatische Dateisortierung
                VStack(alignment: .leading, spacing: 14) {
                    HStack(spacing: 8) {
                        Image(systemName: "tray.full.fill")
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(.blue)
                        Text("Automatische Dateisortierung")
                            .font(.system(size: 14, weight: .semibold, design: .rounded))
                        Spacer()
                    }

                    Text("Dateien mit diesen Stichworten werden beim Download automatisch in die entsprechenden Unterordner verschoben.")
                        .font(.system(size: 11, design: .rounded))
                        .foregroundStyle(.secondary)

                    VStack(alignment: .leading, spacing: 12) {
                        VStack(alignment: .leading, spacing: 6) {
                            Label("Stichworte für Folien", systemImage: "doc.text")
                                .font(.system(size: 12, weight: .medium, design: .rounded))
                                .foregroundStyle(.secondary)
                            RegelChips(woerter: $edit.folieWoerter)
                        }

                        Divider().opacity(0.3)

                        VStack(alignment: .leading, spacing: 6) {
                            Label("Stichworte für Übungen", systemImage: "pencil.and.outline")
                                .font(.system(size: 12, weight: .medium, design: .rounded))
                                .foregroundStyle(.secondary)
                            RegelChips(woerter: $edit.uebungWoerter)
                        }

                        Divider().opacity(0.3)

                        VStack(alignment: .leading, spacing: 6) {
                            Label("Ausschluss (kommen nach Sonstiges/)", systemImage: "nosign")
                                .font(.system(size: 12, weight: .medium, design: .rounded))
                                .foregroundStyle(.secondary)
                            RegelChips(woerter: $edit.ausschlussWoerter)
                        }
                    }
                }
                .liquidGlassCard(cornerRadius: 14, padding: 18)

                // 2. Abgabe- und Fristenerkennung
                VStack(alignment: .leading, spacing: 12) {
                    HStack(spacing: 8) {
                        Image(systemName: "calendar.badge.clock")
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(.orange)
                        Text("Abgabe- und Fristenerkennung")
                            .font(.system(size: 14, weight: .semibold, design: .rounded))
                        Spacer()
                    }

                    Text("Worte, nach denen das Abgabedatum im PDF steht (z. B. „Abgabe“ oder „Deadline“). Wird vor Regex und KI bevorzugt.")
                        .font(.system(size: 11, design: .rounded))
                        .foregroundStyle(.secondary)

                    RegelChips(woerter: $edit.abgabeWoerter)
                }
                .liquidGlassCard(cornerRadius: 14, padding: 18)

                // 3. Automatischer Sync-Zeitplan
                VStack(alignment: .leading, spacing: 12) {
                    HStack(spacing: 8) {
                        Image(systemName: "clock.arrow.2.circlepath")
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(.green)
                        Text("Sync-Zeitplan")
                            .font(.system(size: 14, weight: .semibold, design: .rounded))
                        Spacer()
                    }

                    Text(model.autoSyncInfo)
                        .font(.system(size: 11, design: .rounded))
                        .foregroundStyle(.secondary)

                    PlanEditor(plan: $edit.plan, onAenderung: speicherePlanSofort)
                }
                .liquidGlassCard(cornerRadius: 14, padding: 18)

                // 4. Zielordner
                VStack(alignment: .leading, spacing: 12) {
                    HStack(spacing: 8) {
                        Image(systemName: "folder.fill")
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(.teal)
                        Text("Zielordner auf der Festplatte")
                            .font(.system(size: 14, weight: .semibold, design: .rounded))
                        Spacer()
                    }

                    Text("Folien/, Uebungen/ und Sonstiges/ entstehen direkt in diesem Verzeichnis.")
                        .font(.system(size: 11, design: .rounded))
                        .foregroundStyle(.secondary)

                    VStack(alignment: .leading, spacing: 8) {
                        Text(zielText)
                            .font(.system(size: 11, design: .monospaced))
                            .foregroundStyle(.secondary)
                            .textSelection(.enabled)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 7)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 8, style: .continuous))

                        HStack(spacing: 8) {
                            Button("Auswählen …") {
                                zeigeOrdnerPicker = true
                            }
                            .controlSize(.small)

                            Button {
                                model.oeffneImFinder(fach: fach)
                            } label: {
                                Label("Im Finder anzeigen", systemImage: "folder")
                            }
                            .controlSize(.small)

                            if fach.pfad != nil {
                                Button("Zurücksetzen") {
                                    model.runFach(["fach", "set-pfad", "--id", "\(fach.id)", "--pfad", ""])
                                }
                                .controlSize(.small)
                            }
                        }
                    }
                }
                .liquidGlassCard(cornerRadius: 14, padding: 18)
            }
            .padding(24)
        }
    }

    // MARK: - Grafischer Sync-Verlauf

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
            LazyVStack(alignment: .leading, spacing: 4) {
                ForEach(syncEintraege.reversed()) { eintrag in
                    HStack(spacing: 8) {
                        Image(systemName: eintrag.status.symbol)
                            .font(.system(size: 11))
                            .foregroundStyle(eintrag.status.farbe)
                        Text(eintrag.name)
                            .font(.system(size: 11, design: .monospaced))
                            .lineLimit(1)
                            .truncationMode(.middle)
                        Spacer()
                        Text(eintrag.status.kurz)
                            .font(.system(size: 9, weight: .bold, design: .rounded))
                            .foregroundStyle(eintrag.status.farbe)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(eintrag.status.farbe.opacity(0.12), in: Capsule())
                    }
                    .padding(.vertical, 2.5)
                    .padding(.horizontal, 6)
                }
            }
            .padding(10)
        }
        .frame(maxHeight: 180)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .stroke(Color.primary.opacity(0.08), lineWidth: 0.5)
        )
    }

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

    private func syncDateiname(aus rest: String, marker: String) -> String {
        var name = rest
        if let pfeil = rest.range(of: " ->"), marker == "neu" {
            name = String(rest[..<pfeil.lowerBound]).trimmingCharacters(in: .whitespaces)
        } else if let klammer = rest.range(of: " ("), marker == "ok" {
            name = String(rest[..<klammer.lowerBound])
        }
        return name
    }

    private func syncVersionDatei(aus rest: String) -> String? {
        for teil in rest.split(separator: " ") where teil.hasPrefix("datei=") {
            return String(teil.dropFirst("datei=".count))
        }
        return nil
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

    private func markiereDirty() {
        guard !edit.uebernehmeGerade else { return }
        edit.editZaehler += 1
        edit.ungespeichert = true
    }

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
        var args = [
            "fach", "set-all", "--id", "\(fach.id)",
            "--folie", edit.folieWoerter.joined(separator: ", "),
            "--uebung", edit.uebungWoerter.joined(separator: ", "),
            "--ausschluss", edit.ausschlussWoerter.joined(separator: ", "),
            "--woerter", edit.abgabeWoerter.joined(separator: ", "),
        ]
        for tag in WOCHENTAGE_KEYS {
            args += ["--\(tag)", (edit.plan[tag] ?? []).joined(separator: ", ")]
        }
        let zaehlerBeimStart = edit.editZaehler
        model.runFach(args) {
            if edit.editZaehler == zaehlerBeimStart {
                edit.ungespeichert = false
            }
            kette?()
        }
    }

    private func speicherePlanSofort() {
        planSpeicherTimer?.invalidate()
        planSpeicherTimer = Timer.scheduledTimer(withTimeInterval: 0.6, repeats: false) { _ in
            Task { @MainActor in
                self.speichern()
            }
        }
    }

    private func sync() {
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

// MARK: - UI Bausteine (Liquid Glass & Apple Native)

private struct LiquidGlassCardModifier: ViewModifier {
    var cornerRadius: CGFloat = 14
    var padding: CGFloat = 16

    func body(content: Content) -> some View {
        content
            .padding(padding)
            .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .stroke(
                        LinearGradient(
                            colors: [
                                Color.white.opacity(0.18),
                                Color.primary.opacity(0.06)
                            ],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        ),
                        lineWidth: 0.8
                    )
            )
            .shadow(color: Color.black.opacity(0.04), radius: 6, y: 2)
    }
}

private extension View {
    func liquidGlassCard(cornerRadius: CGFloat = 14, padding: CGFloat = 16) -> some View {
        modifier(LiquidGlassCardModifier(cornerRadius: cornerRadius, padding: padding))
    }
}

private struct QuickMetricCard: View {
    let icon: String
    let iconColor: Color
    let title: String
    let value: String
    let subtitle: String?
    let badgeText: String?
    let badgeColor: Color?
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 8) {
                HStack(alignment: .center) {
                    ZStack {
                        Circle()
                            .fill(iconColor.opacity(0.12))
                            .frame(width: 28, height: 28)
                        Image(systemName: icon)
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(iconColor)
                    }

                    Spacer()

                    if let badgeText, let badgeColor {
                        Text(badgeText)
                            .font(.system(size: 10, weight: .bold, design: .rounded))
                            .foregroundStyle(badgeColor)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(badgeColor.opacity(0.12), in: Capsule())
                            .overlay(Capsule().stroke(badgeColor.opacity(0.2), lineWidth: 0.5))
                    }
                }

                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .font(.system(size: 11, weight: .medium, design: .rounded))
                        .foregroundStyle(.secondary)
                    Text(value)
                        .font(.system(size: 15, weight: .bold, design: .rounded))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                    if let subtitle {
                        Text(subtitle)
                            .font(.system(size: 11, design: .rounded))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .liquidGlassCard(cornerRadius: 12, padding: 12)
        }
        .buttonStyle(.plain)
    }
}

private struct SyncKachel: View {
    let icon: String
    let farbe: Color
    let zahl: Int
    let label: String

    var body: some View {
        VStack(spacing: 3) {
            Image(systemName: icon)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(farbe)
            Text("\(zahl)")
                .font(.system(size: 14, weight: .bold, design: .rounded))
                .monospacedDigit()
            Text(label)
                .font(.system(size: 10, weight: .medium, design: .rounded))
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 8)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .stroke(farbe.opacity(0.2), lineWidth: 0.8)
        )
    }
}