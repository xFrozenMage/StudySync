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
    @State private var sidebarBreite = AppEinstellungen.seitenleistenBreite
    @State private var archivOffen = false
    @State private var archivAusblenden = AppEinstellungen.archivierteAusblenden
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
    private var aktiveFaecher: [Fach] { faecher.filter { !$0.archiviert } }
    private var archivierteFaecher: [Fach] { faecher.filter { $0.archiviert } }

    var body: some View {
        NavigationSplitView {
            sidebar
                .navigationSplitViewColumnWidth(
                    min: sidebarBreite,
                    ideal: sidebarBreite,
                    max: sidebarBreite
                )
        } detail: {
            if let fach = ausgewaehlt {
                FachDetailView(fach: fach)
                    .id(fach.id)
            } else {
                DashboardView()
            }
        }
        .navigationTitle("StudySync")
        .onReceive(NotificationCenter.default.publisher(for: .seitenleistenBreiteGeaendert)) { _ in
            sidebarBreite = AppEinstellungen.seitenleistenBreite
        }
        .onReceive(NotificationCenter.default.publisher(for: .archivierteAnzeigeGeaendert)) { _ in
            archivAusblenden = AppEinstellungen.archivierteAusblenden
            if archivAusblenden, let fach = ausgewaehlt, fach.archiviert {
                selection = Self.dashboardID
            }
        }
        .toolbarBackground(.hidden, for: .windowToolbar)
        // Variante D ist ein Dunkel-Design mit festen Werten. Ohne diese
        // Vorgabe würden die halbtransparenten Weiß-Flächen je nach
        // Systemeinstellung auf Weiß statt auf Schwarz liegen – die Karten
        // wären dann unsichtbar statt nur hell.
        .preferredColorScheme(.dark)
        .dHintergrund()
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
            // Bei eigenem `pfad` bleibt nur die gewählte Wurzel stehen; der
            // Fachordner darin (<pfad>/<Name>) wandert wie sonst mit.
            if umbenennenZiel?.pfad != nil {
                Text("Dein eigener Zielordner bleibt als Wurzel unverändert; der Fachordner darin wird mit umbenannt, damit die vorhandenen Dateien nicht zurückbleiben.")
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
                // Solange das Manifest lädt, ist das Löschen mit Ordner
                // gesperrt: entferneFach überspringt ohne Manifest still das
                // Löschen im Dateisystem und der Ordner bliebe verwaist.
                .disabled(fachManifest == nil)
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
                    .background(D.flaecheKarte, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .strokeBorder(D.randKarte, lineWidth: 1)
                    )
                    .padding(.top, 12)
                    .transition(.move(edge: .top).combined(with: .opacity))
            }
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
        // Eigener Dialog, weil er mehr kann als „OK": hier führt ein Knopf
        // direkt zu den Anmeldungen. `errorMessage` dafür zu zweckentfremden
        // hieße, den Knopf im Fehlerfenster zu verstecken.
        .anmeldeDialog()
        .onAppear {
            if selection == nil {
                selection = Self.dashboardID
            }
        }
    }

    // MARK: - Seitenleiste

    /// Aufbau von oben nach unten: Platz für die nativen Fensterkontrollen,
    /// „Übersicht", das Sektionslabel, die Fächer, der flexible Rest und
    /// zuletzt „Fach hinzufügen".
    ///
    /// Bewusst keine `List`: die native Sidebar-Liste bringt ihre own
    /// Zeilenhöhe, ihre Auswahlfarbe und einen Vibranz-Hintergrund mit, und
    /// damit genau die drei Dinge, die Variante D nicht hat. Eigene Zeilen
    /// kosten dafür die native Tastatur-Navigation – die Liste war ohnehin
    /// nur eine Zeile hoch, seit es wenige Fächer gibt.
    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 0) {
            sidebarKopf

            uebersichtZeile
                .padding(.top, 24)

            Text("Fächer")
                .font(.system(size: 11, weight: .semibold, design: .rounded))
                .tracking(0.02)
                .foregroundStyle(D.text2)
                .padding(.horizontal, 10)
                .padding(.top, 22)
                .padding(.bottom, 6)

            if faecher.isEmpty {
                Text("Noch keine Fächer")
                    .font(.system(size: 12, design: .rounded))
                    .foregroundStyle(D.text2)
                    .padding(.horizontal, 10)
            } else {
                VStack(spacing: 2) {
                    ForEach(aktiveFaecher) { fach in
                        fachZeile(fach)
                    }
                }
            }

            if !archivAusblenden && !archivierteFaecher.isEmpty {
                archivBereich
                    .padding(.top, 12)
            }

            // Nimmt allen Rest: „Fach hinzufügen" klebt unten, egal wie viele
            // Fächer es gibt.
            Spacer(minLength: 12)

            fachHinzufuegenZeile
        }
        .padding(.top, 18)
        .padding(.horizontal, 12)
        .padding(.bottom, 12)
        .frame(maxHeight: .infinity, alignment: .top)
        // Die Titelleiste ist durchsichtig: darum darf die Sidebar nicht noch
        // einmal um deren Höhe nach unten rutschen. Der 18er-Abstand im
        // `sidebarKopf` ist der Platz für Ampel und Sidebar-Toggle.
        .ignoresSafeArea(edges: .top)
        .dHintergrund(0.04)
        .overlay(alignment: .trailing) {
            Rectangle()
                .fill(D.trennSidebar)
                .frame(width: 1)
        }
    }

    /// Reserviert Platz für Ampel und Sidebar-Toggle, ohne sie nachzubauen.
    /// Beide liegen in der durchsichtigen Titelleiste über der Sidebar; die
    /// Zeile ist genau so hoch wie ihre Icons (18) und lässt die 24 darunter
    /// frei, damit der erste Eintrag nicht daran klebt.
    private var sidebarKopf: some View {
        Color.clear
            .frame(height: 18)
            .frame(maxWidth: .infinity)
            .padding(.horizontal, 6)
            .accessibilityHidden(true)
    }

    private var uebersichtZeile: some View {
        Button {
            selection = Self.dashboardID
        } label: {
            HStack(spacing: 8) {
                Image(systemName: "house")
                    .font(.system(size: 16))
                    .foregroundStyle(D.text2)
                Text("Übersicht")
                    .font(.system(size: 14, design: .rounded))
                    .foregroundStyle(D.text)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 10)
            .frame(height: D.sidebarZeilenHoehe)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help("Gesamte Startseite")
    }

    /// Eingeklappter Bereich für archivierte Fächer. Erscheint nur, wenn es
    /// welche gibt und die Einstellung sie nicht komplett ausblendet.
    private var archivBereich: some View {
        VStack(alignment: .leading, spacing: 2) {
            Button {
                withAnimation(.easeInOut(duration: 0.15)) { archivOffen.toggle() }
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: "chevron.right")
                        .font(.system(size: 9, weight: .semibold))
                        .foregroundStyle(D.text2)
                        .rotationEffect(.degrees(archivOffen ? 90 : 0))
                    Image(systemName: "archivebox")
                        .font(.system(size: 12))
                        .foregroundStyle(D.text2)
                    Text("Archiviert")
                        .font(.system(size: 11, weight: .semibold, design: .rounded))
                        .tracking(0.02)
                        .foregroundStyle(D.text2)
                    Text("\(archivierteFaecher.count)")
                        .font(.system(size: 11, design: .rounded))
                        .foregroundStyle(D.text2.opacity(0.8))
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, 10)
                .frame(height: 26)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("Archivierte Fächer anzeigen oder einklappen")

            if archivOffen {
                ForEach(archivierteFaecher) { fach in
                    fachZeile(fach)
                }
            }
        }
    }

    private func fachZeile(_ fach: Fach) -> some View {
        let ausgewahlt = selection == fach.id.description
        return Button {
            selection = fach.id.description
        } label: {
            HStack(spacing: 8) {
                Image(systemName: fach.archiviert ? "archivebox" : "folder")
                    .font(.system(size: 16))
                    .foregroundStyle(ausgewahlt ? D.akzent : D.text2)
                Text(fach.name)
                    .font(.system(size: 14, weight: .medium, design: .rounded))
                    .foregroundStyle(fach.archiviert ? D.text2 : D.text)
                    .lineLimit(1)
                Spacer(minLength: 4)
                // „Leer" nur als schlichtes Wort – eine Pille wäre eine
                // Farbfläche, die es in Variante D nicht mehr gibt.
                if !fach.archiviert && model.leereFaecher.contains(fach.id) {
                    Text("Leer")
                        .font(.system(size: 12, design: .rounded))
                        .foregroundStyle(D.text2)
                }
            }
            .padding(.horizontal, 10)
            .frame(height: D.sidebarZeilenHoehe)
            .background(
                ausgewahlt ? D.flaecheAuswahl : .clear,
                in: RoundedRectangle(cornerRadius: D.zeilenRadiusSidebar, style: .continuous)
            )
            .contentShape(RoundedRectangle(cornerRadius: D.zeilenRadiusSidebar, style: .continuous))
        }
        .buttonStyle(.plain)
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
            .disabled(model.syncRunning || fach.archiviert)
            Button {
                model.setzeArchiviert(fach, !fach.archiviert)
            } label: {
                Label(fach.archiviert ? "Entarchivieren" : "Archivieren",
                      systemImage: fach.archiviert ? "arrow.up.bin" : "archivebox")
            }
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
                // Manifest vorab holen, damit der Dialog sagen kann, wie viele
                // Dateien es tatsächlich sind – statt allgemein „den Ordner“
                // zu versprechen.
                ladeManifest(fach)
                zeigeEntfernenDialog = true
            } label: {
                Label("Fach entfernen", systemImage: "trash")
            }
        }
    }

    // MARK: - Fußbereich (Unten: Dezent & aufgeräumt)

    private var fachHinzufuegenZeile: some View {
        Button {
            showHinzufuegen = true
        } label: {
            HStack(spacing: 8) {
                Image(systemName: "plus")
                    .font(.system(size: 16, weight: .medium))
                Text("Fach hinzufügen")
                    .font(.system(size: 13, design: .rounded))
                Spacer(minLength: 0)
            }
            .foregroundStyle(D.akzent)
            .padding(.horizontal, 10)
            .frame(height: D.sidebarZeilenHoehe)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help("Ein weiteres Fach anlegen")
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

/// Zeigt den Anmelde-Dialog dort, wo er gerade sichtbar ist.
///
/// Der Knopf „Kurse aktualisieren" liegt in zwei Sheets, nicht im Hauptfenster.
/// Auf macOS stellt ein Fenster keinen Alert, solange ein Sheet darüber liegt –
/// der Dialog wartet dann, bis der Nutzer das Sheet mit „Abbrechen" schließt,
/// und kommt erst dort. Genau deshalb hängt der Alert an den Sheets *und* am
/// Hauptfenster; es ist immer die vorderste Ansicht, die ihn zeigt.
struct AnmeldeDialog: ViewModifier {
    @EnvironmentObject var model: AppModel

    func body(content: Content) -> some View {
        content.alert(item: $model.einstellungsDialog) { dialog in
            Alert(title: Text(dialog.titel),
                  message: Text(dialog.text),
                  primaryButton: .default(Text(dialog.knopf)) {
                      model.zeigeAnmeldungen()
                  },
                  secondaryButton: .cancel())
        }
    }
}

extension View {
    func anmeldeDialog() -> some View {
        modifier(AnmeldeDialog())
    }
}
