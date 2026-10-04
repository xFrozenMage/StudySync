import SwiftUI

struct FachListeView: View {
    @EnvironmentObject var model: AppModel
    @State private var selection: String?
    @State private var showHinzufuegen = false
    @State private var fachContextMenu: Fach?
    @State private var zeigeEntfernenDialog = false
    @State private var umbenennenZiel: Fach?
    @State private var umbenennText: String = ""
    @State private var zeigeUmbenennenDialog = false
    @State private var vorlageFeedback: String?
    @State private var entfernenFehler: String?
    @State private var fachManifest: AppModel.FachManifest?
    @StateObject private var faecherStore = KartenFaecherStore()
    private static let dashboardID = "__dashboard__"

    private var ausgewaehlt: Fach? {
        guard let selection, selection != Self.dashboardID, let id = Int(selection) else { return nil }
        return faecher.first { $0.id == id }
    }

    private func umbenennenDurchfuehren() {
        guard let fach = umbenennenZiel else { return }
        model.benenneFachUm(id: fach.id, neuerName: umbenennText)
        umbenennenZiel = nil
    }

    private var faecher: [Fach] { model.faecher.sorted { $0.name < $1.name } }

    var body: some View {
        NavigationSplitView {
            VStack(spacing: 0) {
                // Header oben links: Minimalistisches Emblem & Taktile Steuerkapsel
                sidebarKopf
                    .padding(.horizontal, 14)
                    .padding(.top, 10)
                    .padding(.bottom, 8)

                List(selection: $selection) {
                    Section {
                        SidebarUebersichtEintrag()
                            .tag(Self.dashboardID)
                    }

                    Section {
                        ForEach(faecher) { fach in
                            SidebarFachEintrag(
                                fach: fach,
                                istLeer: model.leereFaecher.contains(fach.id)
                            )
                            .tag(fach.id.description)
                            .contextMenu {
                                Button {
                                    umbenennenZiel = fach
                                    umbenennText = fach.name
                                    zeigeUmbenennenDialog = true
                                } label: {
                                    Label("Umbenennen…", systemImage: "pencil")
                                }
                                Divider()
                                Button {
                                    model.oeffneImFinder(fach: fach)
                                } label: {
                                    Label("Im Finder anzeigen", systemImage: "folder")
                                }
                                Button {
                                    model.syncFach(id: fach.id)
                                } label: {
                                    Label("Jetzt synchronisieren", systemImage: "arrow.clockwise")
                                }
                                .disabled(model.syncRunning)
                                Divider()
                                Button {
                                    model.runFach(["fach", "set-vorlage", "--id", "\(fach.id)"])
                                    withAnimation { vorlageFeedback = fach.name }
                                    Task { @MainActor in
                                        try? await Task.sleep(nanoseconds: 2_000_000_000)
                                        withAnimation { if vorlageFeedback == fach.name { vorlageFeedback = nil } }
                                    }
                                } label: {
                                    Label("Als Vorlage speichern", systemImage: "square.and.arrow.down")
                                }
                                Divider()
                                Button(role: .destructive) {
                                    fachContextMenu = fach
                                    // Manifest vorab holen, damit der Dialog
                                    // sagen kann, wie viele Dateien es
                                    // tatsächlich sind – statt allgemein
                                    // „den Ordner“ zu versprechen.
                                    ladeManifest(fach)
                                    zeigeEntfernenDialog = true
                                } label: {
                                    Label("Fach entfernen", systemImage: "trash")
                                }
                            }
                        }
                        if faecher.isEmpty {
                            Text("Noch keine Fächer")
                                .font(.system(size: 12, design: .rounded))
                                .foregroundStyle(.secondary)
                                .padding(.vertical, 4)
                        }
                    } header: {
                        HStack {
                            Text("Fächer")
                                .font(.system(size: 11, weight: .semibold, design: .rounded))
                                .foregroundStyle(.secondary)
                            Spacer()
                            if !faecher.isEmpty {
                                Text("\(faecher.count)")
                                    .font(.system(size: 10, weight: .bold, design: .monospaced))
                                    .foregroundStyle(.tertiary)
                            }
                        }
                    }
                }
                .listStyle(.sidebar)

                // Unten: Linear/Things-Stil Aktionsleiste
                sidebarFuss
            }
            .navigationSplitViewColumnWidth(min: 180, ideal: AppEinstellungen.seitenleistenBreite, max: 400)
        } detail: {
            if let fach = ausgewaehlt {
                FachDetailView(fach: fach)
                    .id(fach.id)
            } else {
                DashboardView()
            }
        }
        .navigationTitle("StudySync")
        .toolbarBackground(.hidden, for: .windowToolbar)
        .environmentObject(faecherStore)
        .coordinateSpace(name: TimelineKoordinaten.fenster)
        .sheet(isPresented: $showHinzufuegen) {
            FachHinzufuegenView()
        }
        .alert("Fach umbenennen", isPresented: $zeigeUmbenennenDialog) {
            TextField("Neuer Name", text: $umbenennText)
            Button("Umbenennen") { umbenennenDurchfuehren() }
                .keyboardShortcut(.defaultAction)
                .disabled(umbenennText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            Button("Abbrechen", role: .cancel) { umbenennenZiel = nil }
                .keyboardShortcut(.cancelAction)
        } message: {
            // Der Name ist auch der Ordnername – deshalb wird der Ordner
            // mitverschoben, damit die bisherigen Dateien nicht zurückbleiben.
            if umbenennenZiel?.pfad != nil {
                Text("Dein eigener Zielordner bleibt unverändert.")
            } else {
                Text("Der Download-Ordner wird mitbenannt, damit die vorhandenen Dateien nicht zurückbleiben.")
            }
        }
        .confirmationDialog(
            "\u{201E}\(fachContextMenu?.name ?? "")\u{201C} wirklich entfernen?",
            isPresented: $zeigeEntfernenDialog,
            titleVisibility: .visible
        ) {
            if fachOrdnerHatInhalt {
                Button("Fach samt Ordner entfernen", role: .destructive) {
                    entferne(fachContextMenu, mitOrdner: true)
                }
                // Ohne zweite Wahl wäre der Knopf gefährlich, mit zweiter
                // Wahl ist er die harmlose Variante – und rot markieren beide
                // nebeneinander beantwortet die Frage nicht, welcher wie
                // gefährlich ist.
                Button("Nur Eintrag entfernen", role: nil) {
                    entferne(fachContextMenu, mitOrdner: false)
                }
            } else {
                Button("Entfernen", role: .destructive) {
                    entferne(fachContextMenu, mitOrdner: false)
                }
            }
            Button("Abbrechen", role: .cancel) { fachContextMenu = nil }
        } message: {
            if fachOrdnerHatInhalt {
                Text(entfernenText)
            } else {
                Text("Nur der Eintrag wird aus der App entfernt. Im Zielordner liegt nichts zum Löschen.")
            }
        }
        .overlay(alignment: .top) {
            if let fehler = entfernenFehler {
                Text(fehler)
                    .font(.system(size: 12, weight: .medium, design: .rounded))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 8)
                    .background(Color.red.opacity(0.92), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                    .shadow(color: .black.opacity(0.12), radius: 6, y: 3)
                    .padding(.top, 12)
                    .padding(.horizontal, 10)
                    .transition(.move(edge: .top).combined(with: .opacity))
                    .task(id: fehler) {
                        try? await Task.sleep(nanoseconds: 6_000_000_000)
                        withAnimation { if entfernenFehler == fehler { entfernenFehler = nil } }
                    }
            } else if let name = vorlageFeedback {
                Text("\u{201E}\(name)\u{201C} als Vorlage gespeichert.")
                    .font(.system(size: 12, weight: .medium, design: .rounded))
                    .padding(.horizontal, 14)
                    .padding(.vertical, 8)
                    .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .stroke(Color.primary.opacity(0.1), lineWidth: 0.5)
                    )
                    .shadow(color: .black.opacity(0.12), radius: 6, y: 3)
                    .padding(.top, 12)
                    .transition(.move(edge: .top).combined(with: .opacity))
            }
        }
        // Der Karten-Fächer hängt hier am Split-View-Root statt im Detail-Pane:
        // nur so ragt er über die Seitenleiste statt an ihr abgeschnitten zu werden.
        .overlay {
            if let inhalt = faecherStore.inhalt, let anker = faecherStore.anker {
                Color.clear
                    .frame(width: 1, height: 1)
                    .overlay(alignment: .bottom) {
                        KartenFaecher(
                            dateien: inhalt.dateien,
                            farbe: inhalt.farbe,
                            sucheText: inhalt.sucheText,
                            inhaltsIndex: inhalt.inhaltsIndex,
                            onDateiDiff: { faecherStore.diffAnfrage = $0 },
                            isExpanded: Binding(
                                get: { faecherStore.istOffen },
                                set: { if $0 == false { faecherStore.schliesse() } }
                            )
                        )
                        .alignmentGuide(.bottom) { d in d[.bottom] + 15 }
                    }
                    .position(anker)
                    .zIndex(10_000)
            }
        }
        .onPreferenceChange(KnotenAnkerKey.self) { positionen in
            guard let inhalt = faecherStore.inhalt, let punkt = positionen[inhalt.id] else { return }
            // Identische Punkte vermeiden, damit die Animation nicht neu anläuft.
            if faecherStore.anker != punkt { faecherStore.anker = punkt }
        }
        .onReceive(NotificationCenter.default.publisher(for: .fachHinzufuegenOeffnen)) { _ in
            showHinzufuegen = true
        }
        .alert("Fehler", isPresented: Binding(
            get: { model.errorMessage != nil },
            set: { if !$0 { model.errorMessage = nil } }
        )) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(model.errorMessage ?? "")
        }
        .onAppear {
            if selection == nil {
                selection = Self.dashboardID
            }
        }
    }

    // MARK: - Kopfbereich (Oben links: Ruhiges Emblem)

    private var sidebarKopf: some View {
        HStack(spacing: 8) {
            ZStack {
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(LinearGradient(
                        colors: [Color(red: 0.12, green: 0.82, blue: 0.88), Color(red: 0.05, green: 0.58, blue: 0.85)],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    ))
                    .frame(width: 26, height: 26)
                    .shadow(color: Color(red: 0.1, green: 0.8, blue: 0.9).opacity(0.35), radius: 6, x: 0, y: 1.5)
                Image(systemName: "graduationcap.fill")
                    .font(.system(size: 12, weight: .bold))
                    .foregroundStyle(.white)
            }
            Text("StudySync")
                .font(.system(size: 14, weight: .bold, design: .rounded))

            Spacer()

            if model.syncRunning {
                ProgressView()
                    .controlSize(.mini)
                    .help("Synchronisation läuft …")
            }
        }
    }

    // MARK: - Fußbereich (Unten: Dezent & aufgeräumt)

    private var sidebarFuss: some View {
        VStack(spacing: 6) {
            Divider()
                .opacity(0.3)
            Button {
                showHinzufuegen = true
            } label: {
                HStack(spacing: 7) {
                    Image(systemName: "plus")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(.secondary)
                    Text("Fach hinzufügen")
                        .font(.system(size: 12, weight: .medium, design: .rounded))
                        .foregroundStyle(.secondary)
                    Spacer()
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 7)
                .background {
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(Color.primary.opacity(0.04))
                }
            }
            .buttonStyle(.plain)
            .padding(.horizontal, 10)
            .padding(.bottom, 8)
        }
    }

    // MARK: - Entfernen

    /// Liegt im Fachordner überhaupt etwas, das man löschen könnte? Sonst gibt
    /// es nur die Wahl, und der Dialog braucht keine zweite Zeile.
    private var fachOrdnerHatInhalt: Bool {
        guard let fach = fachContextMenu else { return false }
        return model.enthaeltDateien(model.fachOrdner(fuer: fach))
    }

    /// Was beim Entfernen mit Ordner tatsächlich passiert. Aus dem Manifest des
    /// Backends, nicht geraten: es zählt die Dateien, die StudySync
    /// nachweislich geschrieben hat, und die, die es nicht zuordnen kann.
    private var entfernenText: String {
        guard let manifest = fachManifest else {
            return "Prüfe gerade, welche Dateien StudySync angelegt hat …"
        }
        var text = "\(manifest.dateien.count) Datei(en) hat StudySync heruntergeladen. "
            + "„Fach samt Ordner entfernen“ schickt genau sie in den Papierkorb – "
            + "von dort ist es wiederherstellbar."
        if manifest.unbekannt > 0 {
            text += "\n\n\(manifest.unbekannt) weitere Datei(en) kann StudySync nicht "
                + "zuordnen – sie bleiben stehen, auch wenn sie in einem der "
                + "Sortierordner liegen."
        }
        text += "\n\nLeere Ordner verschwinden mit. Ist danach noch etwas übrig, "
            + "bleibt der Fachordner stehen."
        return text
    }

    private func ladeManifest(_ fach: Fach) {
        // Sofort auf `nil`, sonst zeigt der Dialog die Zahlen des zuletzt
        // geöffneten Kontextmenüs, bis die Antwort da ist.
        fachManifest = nil
        Task {
            let manifest = await model.ladeManifest(fuer: fach)
            // Zwischen Anfrage und Antwort kann der Nutzer woanders klicken;
            // ein verspätetes Manifest gehört dann nicht mehr in den Dialog.
            guard fachContextMenu?.id == fach.id else { return }
            fachManifest = manifest
        }
    }

    private func entferne(_ fach: Fach?, mitOrdner: Bool) {
        guard let fach else {
            fachContextMenu = nil
            fachManifest = nil
            return
        }
        let manifest = fachManifest
        fachContextMenu = nil
        fachManifest = nil
        entfernenFehler = nil
        model.entferneFach(fach, mitOrdner: mitOrdner, manifest: manifest) { zeile in
            // Das Engine meldet Probleme mit `[!]`; ohne Rückweg stünden sie
            // nur im Log und der Nutzer hielte das Fach für entfernt.
            guard zeile.hasPrefix("[!]") else { return }
            entfernenFehler = zeile
                .replacingOccurrences(of: "[!] ", with: "")
                .trimmingCharacters(in: .whitespaces)
        }
    }
}

// MARK: - Übersicht-Zeile (Monochrom, ruhig)

private struct SidebarUebersichtEintrag: View {
    var body: some View {
        HStack(spacing: 9) {
            ZStack {
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(Color.primary.opacity(0.07))
                    .frame(width: 22, height: 22)
                Image(systemName: "house.fill")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(.primary)
            }
            Text("Übersicht")
                .font(.system(size: 13, weight: .medium, design: .rounded))
        }
        .padding(.vertical, 2)
    }
}

// MARK: - Kurs-Monogramm-Zeile (Kein Rainbow-Gradient)

private struct SidebarFachEintrag: View {
    let fach: Fach
    let istLeer: Bool

    /// Berechnet ein prägnantes, elegantes Monogramm (z. B. "M2", "C++", "AL")
    private var monogramm: String {
        let name = fach.name.trimmingCharacters(in: .whitespacesAndNewlines)
        if name.lowercased().hasPrefix("c++") {
            return "C++"
        }
        let teile = name.split(whereSeparator: { $0 == " " || $0 == "-" || $0 == "_" })
        if teile.count >= 2 {
            let er = teile[0].prefix(1)
            let zw = teile[1].prefix(1)
            // Wenn die zweite Komponente eine römische Ziffer ist (z. B. II)
            if teile[1].uppercased().hasPrefix("II") {
                return "\(er)2".uppercased()
            } else if teile[1].uppercased().hasPrefix("I") {
                return "\(er)1".uppercased()
            }
            return "\(er)\(zw)".uppercased()
        } else if let einz = teile.first {
            return String(einz.prefix(2)).uppercased()
        }
        return "FA"
    }

    var body: some View {
        HStack(spacing: 9) {
            // Typografisches Monogramm-Badge
            ZStack {
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(Color.primary.opacity(0.06))
                    .frame(width: 24, height: 22)
                    .overlay(
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .stroke(Color.primary.opacity(0.08), lineWidth: 0.5)
                    )
                Text(monogramm)
                    .font(.system(size: 10, weight: .bold, design: .rounded))
                    .foregroundStyle(.primary.opacity(0.85))
            }

            Text(fach.name)
                .font(.system(size: 13, weight: .medium, design: .rounded))
                .lineLimit(1)

            Spacer()

            if istLeer {
                Text("Leer")
                    .font(.system(size: 9, weight: .semibold, design: .rounded))
                    .foregroundStyle(.tertiary)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(Color.primary.opacity(0.04), in: Capsule())
            }
        }
        .padding(.vertical, 2)
    }
}