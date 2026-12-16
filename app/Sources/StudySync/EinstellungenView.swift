import ServiceManagement
import SwiftUI
import UniformTypeIdentifiers
import UserNotifications
import AppKit

/// Rückmeldung nach Config-Import/-Export (als Alert angezeigt).
private struct ConfigHinweis: Identifiable {
    let id = UUID()
    let text: String
    let fehler: Bool
}

/// Der aktuell angezeigte Hilfetext, ausgelagert in ein eigenes Observable.
///
/// Läge er als `@State` im Wurzel-View, würde jedes Hover-Ereignis (auch beim
/// Scrollen) den kompletten Einstellungsbaum neu auswerten – das ruckelt hörbar.
/// So aktualisiert sich nur die Statusleiste unten.
private final class HilfeZustand: ObservableObject {
    @Published var text: String?
}

/// Einheitliche Einstellungs-Hilfe: **ein** Text pro Zeile, der sowohl als
/// Tooltip (`.help`) als auch in der Statusleiste unten erscheint. So gibt es
/// nur eine Quelle der Wahrheit statt dreier getrennt gepflegter Sätze.
private extension View {
    func einstellungsHilfe(_ text: String, zustand: HilfeZustand) -> some View {
        self
            .help(text)
            .onHover { hovered in
                if hovered {
                    zustand.text = text
                } else if zustand.text == text {
                    zustand.text = nil
                }
            }
    }
}

/// Die Statusleiste am unteren Rand – beobachtet nur den Hilfezustand.
private struct HilfeLeiste: View {
    @ObservedObject var zustand: HilfeZustand

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: zustand.text != nil ? "info.circle.fill" : "cursorarrow.rays")
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(zustand.text != nil ? D.akzent : D.text2)
            Text(zustand.text ?? "Fahre über eine Einstellung, um hier eine Erklärung zu sehen.")
                .font(.system(size: 11, weight: zustand.text != nil ? .medium : .regular, design: .rounded))
                .foregroundStyle(zustand.text != nil ? D.text : D.text2)
                .lineLimit(2)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .frame(minHeight: 38)
        .background(D.flaecheKarte)
        .overlay(alignment: .top) { Rectangle().fill(D.trennSidebar).frame(height: 1) }
    }
}

/// Ein Suchtreffer für die Einstellungs-Suche: Titel, Stichworte und Ziel-Reiter.
private struct SuchEintrag: Identifiable {
    let id = UUID()
    let titel: String
    let stichworte: String
    let reiter: Int
    let symbol: String
}

struct EinstellungenView: View {
    private let engine = EngineClient(projectDir: EngineClient.defaultProjectDir)

    /// Der gemeinsame Anmeldezustand. Beobachtet, damit Statuspunkt und
    /// Formular reagieren, wenn die Anmeldung im Add-Dialog eingegeben wurde.
    @ObservedObject private var anmelden = AnmeldeSpeicher.shared

    @StateObject private var hilfe = HilfeZustand()
    @State private var suche = ""

    // Allgemein
    @State private var downloadOrdnerUrl: URL
    @State private var autoSyncAktiv = AppEinstellungen.autoSyncAktiv
    @State private var serverSchonung = AppEinstellungen.serverSchonung
    @State private var pruefIntervallStunden = AppEinstellungen.pruefIntervallStunden

    // Oberfläche
    @State private var dropAndAskAktiv = AppEinstellungen.dropAndAskAktiv
    @State private var timelineAnzeigen = AppEinstellungen.timelineAnzeigen
    @State private var archivierteAusblenden = AppEinstellungen.archivierteAusblenden
    @State private var seitenleistenBreite = AppEinstellungen.seitenleistenBreite
    @State private var dashboardSyncKarte = AppEinstellungen.dashboardSyncKarte
    @State private var dashboardAutoSyncKarte = AppEinstellungen.dashboardAutoSyncKarte
    @State private var dashboardStatistikKarte = AppEinstellungen.dashboardStatistikKarte
    @State private var dashboardAbgabenKarte = AppEinstellungen.dashboardAbgabenKarte

    // Dynamische Insel
    @State private var inselAktiv = DynamicIslandEinstellungen.aktiv
    @State private var inselDownloadAnzeige = DynamicIslandEinstellungen.downloadAnzeigeAktiv
    @State private var inselPlugins: [String: Bool] = Dictionary(
        uniqueKeysWithValues: DynamicIslandPluginKatalog.alle.map {
            ($0.id, DynamicIslandEinstellungen.pluginAktiv($0.id))
        }
    )

    // Benachrichtigungen
    @State private var abgabenVorschlaege = AppEinstellungen.abgabenVorschlaege
    @State private var abgabeAutomatischErinnerung = AppEinstellungen.abgabeAutomatischErinnerung
    @State private var abgabeVorwarnzeitTage = AppEinstellungen.abgabeVorwarnzeitTage
    @State private var benachrichtigungsTon = AppEinstellungen.benachrichtigungsTon
    @State private var benachrichtigeSyncAbgeschlossen = AppEinstellungen.benachrichtigeSyncAbgeschlossen
    @State private var benachrichtigeBlattAktualisiert = AppEinstellungen.benachrichtigeBlattAktualisiert
    @State private var hinweisStil = "…"
    @State private var erinnerungsListen: [(id: String, titel: String)] = []
    @State private var erinnerungsListeId = AppEinstellungen.erinnerungenListeId ?? ""

    // Anmeldungen
    @State private var quellen: [QuellenEintrag] = Quellen.offline

    // Wartung
    @State private var beimAnmeldenStarten = AppEinstellungen.beimAnmeldenStarten
    @State private var cacheGeloeschtHinweis: String?
    @State private var configHinweis: ConfigHinweis?
    @State private var zeigeBeendenWarnung = false

    @State private var reiter = EinstellungenOeffnen.Reiter.allgemein.rohwert

    init() {
        _downloadOrdnerUrl = State(initialValue: EngineClient.defaultProjectDir)
    }

    // MARK: - Suchkatalog

    private var katalog: [SuchEintrag] {
        [
            .init(titel: "Download-Ordner", stichworte: "speicherort pfad ordner dateien ablegen", reiter: 1, symbol: "folder"),
            .init(titel: "Automatischer Sync", stichworte: "hintergrund zeitplan automatisch sync", reiter: 1, symbol: "arrow.triangle.2.circlepath"),
            .init(titel: "Server-Schonung", stichworte: "netz abstand drossel last server schonen", reiter: 1, symbol: "tortoise"),
            .init(titel: "Prüf-Intervall", stichworte: "netz prüfabstand nachschauen stunden", reiter: 1, symbol: "clock"),
            .init(titel: "Drop & Ask", stichworte: "menüleiste icon ziehen pdf ablegen", reiter: 2, symbol: "hand.draw"),
            .init(titel: "Semester-Zeitstrahl", stichworte: "timeline fach woche fortschritt", reiter: 2, symbol: "chart.bar"),
            .init(titel: "Archivierte Fächer ausblenden", stichworte: "archiv faecher ausblenden seitenleiste", reiter: 2, symbol: "archivebox"),
            .init(titel: "Seitenleisten-Breite", stichworte: "faecher liste breite spalte sidebar", reiter: 2, symbol: "rectangle.split.2x1"),
            .init(titel: "Dashboard-Karten", stichworte: "startseite übersicht kacheln", reiter: 2, symbol: "square.grid.2x2"),
            .init(titel: "Dynamische Insel", stichworte: "island notch option d hotkey kurzbefehl", reiter: 3, symbol: "menubar.rectangle"),
            .init(titel: "Ablage-Plugin", stichworte: "island tray dateien ablegen teilen menü", reiter: 3, symbol: "tray.full"),
            .init(titel: "Dateien-Plugin", stichworte: "island suche fächer dateien einlagern ziehen ablegen", reiter: 3, symbol: "folder"),
            .init(titel: "Sync-Ring", stichworte: "island notch sync ring anzeige", reiter: 3, symbol: "arrow.triangle.2.circlepath"),
            .init(titel: "Download-Anzeige", stichworte: "island notch download browser upload ring anzeige", reiter: 3, symbol: "arrow.down.circle"),
            .init(titel: "Fristen vorschlagen", stichworte: "fristen erkennung benachrichtigung", reiter: 4, symbol: "bell.badge"),
            .init(titel: "Erinnerungen automatisch anlegen", stichworte: "erinnerung automatisch bestätigen reminders neu blatt", reiter: 4, symbol: "checklist"),
            .init(titel: "Vorwarnzeit", stichworte: "erinnerung tage vorher frist aufgabe", reiter: 4, symbol: "calendar.badge.clock"),
            .init(titel: "Ton bei Hinweisen", stichworte: "sound systemton benachrichtigung", reiter: 4, symbol: "speaker.wave.2"),
            .init(titel: "Sync-Zustände", stichworte: "island notch fehler wartet netzwerk session anzeige", reiter: 3, symbol: "exclamationmark.triangle"),
            .init(titel: "Neue Dateien in der Insel", stichworte: "island notch meldung neue dateien aktualisiert blatt", reiter: 3, symbol: "arrow.down.doc"),
            .init(titel: "Hinweisstil", stichworte: "banner dauerhaft mitteilung macos", reiter: 4, symbol: "rectangle.on.rectangle"),
            .init(titel: "Erinnerungs-Liste", stichworte: "apple reminders liste aufgaben", reiter: 4, symbol: "list.bullet"),
            .init(titel: "Anmeldungen", stichworte: "passwort login shibboleth zugang quelle", reiter: 5, symbol: "person.badge.key"),
            .init(titel: "Autostart", stichworte: "anmelden hintergrund starten login item", reiter: 6, symbol: "power"),
            .init(titel: "Caches leeren", stichworte: "wartung sitzung session löschen", reiter: 6, symbol: "trash"),
            .init(titel: "Config Export & Import", stichworte: "sicherung backup json exportieren importieren", reiter: 6, symbol: "arrow.up.arrow.down"),
            .init(titel: "App beenden", stichworte: "schließen quit beenden", reiter: 6, symbol: "xmark.circle"),
        ]
    }

    private var suchtreffer: [SuchEintrag] {
        let q = suche.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !q.isEmpty else { return [] }
        return katalog.filter {
            $0.titel.lowercased().contains(q) || $0.stichworte.lowercased().contains(q)
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            suchleiste

            if suche.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                TabView(selection: $reiter) {
                    allgemeinTab
                        .tabItem { Label("Allgemein", systemImage: "gearshape") }
                        .tag(EinstellungenOeffnen.Reiter.allgemein.rohwert)
                    oberflaecheTab
                        .tabItem { Label("Oberfläche", systemImage: "paintbrush") }
                        .tag(EinstellungenOeffnen.Reiter.oberflaeche.rohwert)
                    inselTab
                        .tabItem { Label("Insel", systemImage: "menubar.rectangle") }
                        .tag(EinstellungenOeffnen.Reiter.insel.rohwert)
                    benachrichtigungenTab
                        .tabItem { Label("Benachrichtigungen", systemImage: "bell") }
                        .tag(EinstellungenOeffnen.Reiter.benachrichtigungen.rohwert)
                    anmeldungenTab
                        .tabItem { Label("Anmeldungen", systemImage: "person.badge.key") }
                        .tag(EinstellungenOeffnen.Reiter.anmeldungen.rohwert)
                    wartungTab
                        .tabItem { Label("Wartung", systemImage: "wrench.and.screwdriver") }
                        .tag(EinstellungenOeffnen.Reiter.wartung.rohwert)
                }
            } else {
                suchErgebnisse
            }

            HilfeLeiste(zustand: hilfe)
        }
        .formStyle(.grouped)
        .scrollContentBackground(.hidden)
        // Variante D ist ein festes Dunkel-Design: ohne diese Vorgabe kämen
        // Schalter und Regler in Systemblau bzw. Systemorange statt im Akzent.
        .preferredColorScheme(.dark)
        .tint(D.akzent)
        // Die Reiterleiste des Settings-Fensters ist eine Fenster-Toolbar: ohne
        // diese Zeile bliebe darüber ein grauer Systemstreifen stehen, während
        // der Rest des Fensters den dunklen Verlauf zeigt.
        .toolbarBackground(.hidden, for: .windowToolbar)
        .dHintergrund()
        .frame(minWidth: 560, idealWidth: 620, maxWidth: 720,
               minHeight: 600, idealHeight: 680, maxHeight: .infinity)
        .onAppear(perform: beimErscheinen)
        .alert(item: $configHinweis) { hinweis in
            Alert(
                title: Text(hinweis.fehler ? "Config abgelehnt" : "Config übernommen"),
                message: Text(hinweis.text),
                dismissButton: .default(Text("OK"))
            )
        }
        .onReceive(NotificationCenter.default.publisher(for: .reiterOeffnen)) { meldung in
            guard let wert = meldung.object as? NSNumber else { return }
            suche = ""
            reiter = wert.intValue
        }
    }

    private func beimErscheinen() {
        downloadOrdnerUrl = engine.leseDownloadOrdner()
        aktualisiereStil()
        ladeErinnerungsListen()
        Task {
            quellen = await engine.holeQuellen()
        }
        if let wunsch = AppEinstellungen.wunschReiter {
            reiter = wunsch
            AppEinstellungen.wunschReiter = nil
        }
    }

    // MARK: - Suche

    private var suchleiste: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(D.text2)
            TextField("Einstellung suchen …", text: $suche)
                .textFieldStyle(.plain)
                .font(.system(size: 12, design: .rounded))
            if !suche.isEmpty {
                Button {
                    suche = ""
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundStyle(D.text2)
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 9)
        .background(D.flaecheKarte)
        .overlay(alignment: .bottom) { Rectangle().fill(D.trennSidebar).frame(height: 1) }
    }

    private var suchErgebnisse: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 6) {
                if suchtreffer.isEmpty {
                    Text("Keine Einstellung gefunden.")
                        .font(.system(size: 12, design: .rounded))
                        .foregroundStyle(D.text2)
                        .padding(.top, 24)
                        .frame(maxWidth: .infinity, alignment: .center)
                } else {
                    ForEach(suchtreffer) { treffer in
                        Button {
                            suche = ""
                            reiter = treffer.reiter
                        } label: {
                            HStack(spacing: 10) {
                                Image(systemName: treffer.symbol)
                                    .frame(width: 20)
                                    .foregroundStyle(D.akzent)
                                Text(treffer.titel)
                                    .font(.system(size: 13, weight: .medium, design: .rounded))
                                Spacer()
                                Text(EinstellungenOeffnen.Reiter.bezeichnung(treffer.reiter))
                                    .font(.system(size: 11, design: .rounded))
                                    .foregroundStyle(D.text2)
                                Image(systemName: "chevron.right")
                                    .font(.system(size: 10, weight: .semibold))
                                    .foregroundStyle(D.text2)
                            }
                            .padding(.horizontal, 14)
                            .padding(.vertical, 10)
                            .background(D.flaecheKarte)
                            .clipShape(RoundedRectangle(cornerRadius: 10))
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
            .padding(16)
        }
    }

    // MARK: - Reiter 1: Allgemein

    private var allgemeinTab: some View {
        Form {
            Section {
                LabeledContent {
                    VStack(alignment: .trailing, spacing: 6) {
                        Text(downloadOrdnerUrl.path)
                            .font(.system(size: 10, design: .monospaced))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                        HStack(spacing: 8) {
                            Button("Im Finder öffnen") { NSWorkspace.shared.activateFileViewerSelecting([downloadOrdnerUrl]) }
                            Button("Ändern…") { waehleDownloadOrdner() }
                        }
                    }
                } label: {
                    Text("Download-Ordner")
                }
                .einstellungsHilfe("Der Ordner auf deiner Festplatte, in dem alle heruntergeladenen Skripte, Übungsblätter und Altklausuren abgelegt werden.", zustand: hilfe)
            } header: {
                Text("Speicherort")
            }

            Section {
                Toggle("Automatischen Sync im Hintergrund ausführen", isOn: $autoSyncAktiv)
                    .onChange(of: autoSyncAktiv) { _, neu in AppEinstellungen.autoSyncAktiv = neu }
                    .einstellungsHilfe("Schaltet die Hintergrund-Automatik global ein oder aus. Die Zeitpläne deiner Fächer bleiben erhalten und greifen wieder, sobald du den Schalter erneut aktivierst.", zustand: hilfe)
            } header: {
                Text("Automatischer Sync")
            } footer: {
                Text("Wann welches Fach synchronisiert wird, stellst du pro Fach unter „Zeitpläne“ ein.")
            }

            Section {
                Toggle("Uni-Server schonen", isOn: $serverSchonung)
                    .onChange(of: serverSchonung) { _, neu in AppEinstellungen.serverSchonung = neu }
                    .einstellungsHilfe("Vergrößert den Mindestabstand zwischen zwei Anfragen an denselben Uni-Server (1,5 statt 0,5 Sekunden). Schont die Server und wirkt ab dem nächsten Sync.", zustand: hilfe)

                Picker("Prüf-Intervall", selection: $pruefIntervallStunden) {
                    Text("Alle 1 Stunde").tag(1)
                    Text("Alle 3 Stunden (empfohlen)").tag(3)
                    Text("Alle 6 Stunden").tag(6)
                    Text("Alle 12 Stunden").tag(12)
                }
                .onChange(of: pruefIntervallStunden) { _, neu in AppEinstellungen.pruefIntervallStunden = neu }
                .einstellungsHilfe("Wie oft eine unveränderte Datei frühestens erneut beim Server nachgeschaut wird. Größere Werte sparen Last, verzögern aber die Entdeckung stiller Updates.", zustand: hilfe)
            } header: {
                Text("Netz & Server")
            } footer: {
                Text("Beide Werte greifen ab dem nächsten Sync. Sie sind die schonende Voreinstellung für fremde Uni-Server.")
            }
        }
    }

    // MARK: - Reiter 2: Oberfläche

    private var oberflaecheTab: some View {
        Form {
            Section {
                if !inselAktiv {
                    Toggle("Drop & Ask (Menüleisten-Icon)", isOn: $dropAndAskAktiv)
                        .onChange(of: dropAndAskAktiv) { _, neu in
                            AppEinstellungen.dropAndAskAktiv = neu
                            NotificationCenter.default.post(name: .dropAndAskEinstellungGeaendert, object: nil)
                        }
                        .einstellungsHilfe("Ziehe eine PDF auf das StudySync-Symbol in der Menüleiste, um sie sofort dem richtigen Fachordner zuzuordnen. Sichtbar, solange die Dynamische Insel ausgeschaltet ist.", zustand: hilfe)
                }

                Toggle("Semester-Zeitstrahl in Fächern zeigen", isOn: $timelineAnzeigen)
                    .onChange(of: timelineAnzeigen) { _, neu in
                        AppEinstellungen.timelineAnzeigen = neu
                        NotificationCenter.default.post(name: .timelineAnzeigenGeaendert, object: nil)
                    }
                    .einstellungsHilfe("Blendet in jeder Fach-Detailansicht eine Wochen-Zeitleiste ein, sodass du siehst, in welcher Vorlesungswoche du gerade bist.", zustand: hilfe)

                Toggle("Archivierte Fächer ausblenden", isOn: $archivierteAusblenden)
                    .onChange(of: archivierteAusblenden) { _, neu in
                        AppEinstellungen.archivierteAusblenden = neu
                        NotificationCenter.default.post(name: .archivierteAnzeigeGeaendert, object: nil)
                    }
                    .einstellungsHilfe("Aus: Archivierte Fächer stehen eingeklappt unter „Archiviert“ in der Seitenleiste. An: Sie verschwinden ganz aus der Seitenleiste. In beiden Fällen bleiben Ordner und Dateien erhalten.", zustand: hilfe)

                LabeledContent {
                    HStack(spacing: 10) {
                        Slider(value: $seitenleistenBreite, in: 160...400, step: 8)
                            .frame(maxWidth: 200)
                        Text("\(Int(seitenleistenBreite)) pt")
                            .monospacedDigit()
                            .frame(width: 44, alignment: .trailing)
                    }
                } label: {
                    Text("Seitenleisten-Breite")
                }
                .onChange(of: seitenleistenBreite) { _, neu in
                    AppEinstellungen.seitenleistenBreite = neu
                    NotificationCenter.default.post(name: .seitenleistenBreiteGeaendert, object: nil)
                }
                .einstellungsHilfe("Bestimmt die Breite der Fächerliste links im Hauptfenster (160–400 pt). Änderungen sind sofort sichtbar.", zustand: hilfe)
            } header: {
                Text("Darstellung")
            }

            Section {
                Toggle("Karte „Letzter Sync“", isOn: $dashboardSyncKarte)
                    .onChange(of: dashboardSyncKarte) { _, neu in posteDashboardEinstellung(AppEinstellungen.dashboardSyncKarte = neu) }
                    .einstellungsHilfe("Blendet auf der Startseite eine Kachel mit dem Zeitstempel des letzten erfolgreichen Downloads ein.", zustand: hilfe)

                Toggle("Karte „Nächster Auto-Sync“", isOn: $dashboardAutoSyncKarte)
                    .onChange(of: dashboardAutoSyncKarte) { _, neu in posteDashboardEinstellung(AppEinstellungen.dashboardAutoSyncKarte = neu) }
                    .einstellungsHilfe("Blendet auf der Startseite eine Kachel mit dem nächsten geplanten Hintergrund-Lauf ein.", zustand: hilfe)

                Toggle("Karte „Statistik“", isOn: $dashboardStatistikKarte)
                    .onChange(of: dashboardStatistikKarte) { _, neu in posteDashboardEinstellung(AppEinstellungen.dashboardStatistikKarte = neu) }
                    .einstellungsHilfe("Zeigt Zahlen wie synchronisierte Dateien, Fächeranzahl und lokalen Speicherverbrauch.", zustand: hilfe)

                Toggle("Karte „Nächste Fristen“", isOn: $dashboardAbgabenKarte)
                    .onChange(of: dashboardAbgabenKarte) { _, neu in posteDashboardEinstellung(AppEinstellungen.dashboardAbgabenKarte = neu) }
                    .einstellungsHilfe("Fasst alle anstehenden ILIAS-Übungsblätter mit Fälligkeitsdatum und Status auf dem Dashboard zusammen.", zustand: hilfe)
            } header: {
                Text("Dashboard-Karten")
            } footer: {
                Text("Bestimmt, welche Info-Karten auf der Startseite („Übersicht“) erscheinen.")
            }
        }
    }

    // MARK: - Reiter 3: Insel

    private var inselTab: some View {
        Form {
            Section {
                Toggle("Dynamische Insel aktivieren", isOn: $inselAktiv)
                    .onChange(of: inselAktiv) { _, neu in
                        DynamicIslandEinstellungen.aktiv = neu
                        sendeInselEinstellung()
                    }
                    .einstellungsHilfe("Mit ⌥D öffnest du die Insel am oberen Bildschirmrand. Aus: Der Kurzbefehl wird freigegeben, die Insel und der Sync-Ring bleiben verborgen.", zustand: hilfe)
            } header: {
                Text("Dynamische Insel")
            } footer: {
                Text("Die Insel erscheint nur auf Displays mit Notch und ist über ⌥D erreichbar.")
            }

            Section {
                ForEach(DynamicIslandPluginKatalog.alle) { plugin in
                    Toggle(isOn: pluginSchalter(plugin.id)) {
                        HStack(spacing: 9) {
                            Image(systemName: plugin.symbol)
                                .font(.system(size: 13, weight: .medium))
                                .foregroundStyle(D.akzent)
                                .frame(width: 20)
                            VStack(alignment: .leading, spacing: 1) {
                                Text(plugin.titel)
                                    .font(.system(size: 13, weight: .medium, design: .rounded))
                                Text(plugin.beschreibung)
                                    .font(.system(size: 10.5, design: .rounded))
                                    .foregroundStyle(D.text2)
                            }
                        }
                    }
                    .toggleStyle(.switch)
                    .disabled(!inselAktiv || istLetztesPlugin(plugin.id))
                    .einstellungsHilfe(plugin.hilfe, zustand: hilfe)
                }
            } header: {
                Text("Plugins")
            } footer: {
                Text("Mindestens ein Plugin bleibt aktiv – zum vollständigen Abschalten den Hauptschalter oben nutzen. "
                     + "Die Ablage auszuschalten entfernt auch „Zu Island hinzufügen“ aus dem Teilen-Menü.")
            }

            Section {
                Toggle(isOn: $inselDownloadAnzeige) {
                    HStack(spacing: 9) {
                        Image(systemName: "arrow.down.circle.fill")
                            .font(.system(size: 13, weight: .medium))
                            .foregroundStyle(D.akzent)
                            .frame(width: 20)
                        VStack(alignment: .leading, spacing: 1) {
                            Text("Download-Anzeige an der Notch")
                                .font(.system(size: 13, weight: .medium, design: .rounded))
                            Text("Zeigt laufende Browser-Downloads als kleinen Ring mit Pfeil nach unten.")
                                .font(.system(size: 10.5, design: .rounded))
                                .foregroundStyle(D.text2)
                        }
                    }
                }
                .toggleStyle(.switch)
                .disabled(!inselAktiv)
                .onChange(of: inselDownloadAnzeige) { _, neu in
                    DynamicIslandEinstellungen.downloadAnzeigeAktiv = neu
                    sendeInselEinstellung()
                }
                .einstellungsHilfe("Erkennt angefangene Dateien in deinem Download-Ordner (Chrome, Safari, Firefox) und zeigt links an der Notch einen Ring mit Pfeil. Kennt der Browser die Zielgröße, füllt sich der Ring; sonst dreht er. Beim Überfahren erscheinen Dateiname und geladene Größe. Läuft gerade ein Sync, hat die Sync-Anzeige Vorrang.", zustand: hilfe)
            } header: {
                Text("Download-Anzeige")
            } footer: {
                Text("Sichtbar nur bei geschlossener Insel und ohne laufenden Sync. Die Dateien werden nur gelesen, nicht verändert.")
            }

            Section {
                HStack(spacing: 9) {
                    Image(systemName: "arrow.triangle.2.circlepath")
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(D.akzent)
                        .frame(width: 20)
                    VStack(alignment: .leading, spacing: 1) {
                        Text("Sync-Ring an der Notch")
                            .font(.system(size: 13, weight: .medium, design: .rounded))
                        Text("Füllt sich mit dem geschätzten Fortschritt des laufenden Syncs und verschwindet danach.")
                            .font(.system(size: 10.5, design: .rounded))
                            .foregroundStyle(D.text2)
                    }
                }
                .einstellungsHilfe("Zeigt den Fortschritt als Ring links und rechts der Notch – ersetzt die frühere Animation im Menüleisten-Icon. Ab dem zweiten Sync eines Fachs füllt er sich: Die erwartete Arbeit stammt aus dem letzten Lauf, die Wochenrate der neuen Blätter aus dem Sync-Verlauf; beim allerersten Sync dreht er. Dazu erscheinen Pause-/Wartezustand, Fehler mit Anmeldehinweis sowie nach erfolgreichem Sync kurz neue und aktualisierte Dateien. Fachname, Restzeit und Dateinamen zeigt das Überfahren.", zustand: hilfe)
            } header: {
                Text("Sync-Anzeige")
            } footer: {
                Text("Ist die Insel ausgeschaltet, bleibt auch der Sync-Ring verborgen.")
            }
        }
    }

    private func pluginSchalter(_ id: String) -> Binding<Bool> {
        Binding(
            get: { inselPlugins[id] ?? true },
            set: { neu in
                inselPlugins[id] = neu
                DynamicIslandEinstellungen.setzePlugin(id, aktiv: neu)
                sendeInselEinstellung()
            }
        )
    }

    /// Das letzte verbleibende Plugin lässt sich nicht abschalten – dafür gibt
    /// es den Hauptschalter. Sonst stünde eine leere Insel ohne Inhalt da.
    private func istLetztesPlugin(_ id: String) -> Bool {
        let aktive = DynamicIslandPluginKatalog.alle.filter { inselPlugins[$0.id] ?? true }
        return aktive.count == 1 && aktive.first?.id == id
    }

    private func sendeInselEinstellung() {
        DynamicIslandEinstellungen.meldeAenderung()
        DynamicIslandTeilen.aktualisiere()
    }

    // MARK: - Reiter 4: Benachrichtigungen

    private var benachrichtigungenTab: some View {
        Form {
            Section {
                Toggle("Fristen vorschlagen", isOn: $abgabenVorschlaege)
                    .onChange(of: abgabenVorschlaege) { _, neu in AppEinstellungen.abgabenVorschlaege = neu }
                    .einstellungsHilfe("Findet die App in einer neuen PDF eine Frist, schlägt sie dir per Benachrichtigung vor, den Termin mit einem Klick in deine Aufgabenliste zu übernehmen.", zustand: hilfe)

                if abgabenVorschlaege {
                    Toggle("Erinnerungen automatisch anlegen", isOn: $abgabeAutomatischErinnerung)
                        .onChange(of: abgabeAutomatischErinnerung) { _, neu in AppEinstellungen.abgabeAutomatischErinnerung = neu }
                        .einstellungsHilfe("Legt für jedes neu erkannte Übungsblatt sofort eine Erinnerung in Apples Erinnerungen-App an – ohne dass du in der Benachrichtigung noch „Hinzufügen“ klicken musst. Aus: Du entscheidest selbst über „Hinzufügen“ in der Benachrichtigung.", zustand: hilfe)

                    Picker("Vorwarnzeit", selection: $abgabeVorwarnzeitTage) {
                        Text("Am Vortag").tag(1)
                        Text("2 Tage vorher").tag(2)
                        Text("3 Tage vorher").tag(3)
                        Text("Genau zur Frist").tag(0)
                    }
                    .onChange(of: abgabeVorwarnzeitTage) { _, neu in AppEinstellungen.abgabeVorwarnzeitTage = neu }
                    .einstellungsHilfe("Wie viele Tage vor der Frist die Erinnerung in deiner Aufgabenliste fällig wird, damit genug Puffer bleibt.", zustand: hilfe)
                }

                Toggle("Ton bei Hinweisen abspielen", isOn: $benachrichtigungsTon)
                    .onChange(of: benachrichtigungsTon) { _, neu in AppEinstellungen.benachrichtigungsTon = neu }
                    .einstellungsHilfe("Gibt einen dezenten Systemton aus, wenn neue Übungsblätter entdeckt wurden oder eine Frist bevorsteht.", zustand: hilfe)

                if !inselAktiv {
                    Toggle("Sync fehlerfrei abgeschlossen", isOn: $benachrichtigeSyncAbgeschlossen)
                        .onChange(of: benachrichtigeSyncAbgeschlossen) { _, neu in AppEinstellungen.benachrichtigeSyncAbgeschlossen = neu }
                        .einstellungsHilfe("Kurze Erfolgsmeldung im macOS Mitteilungszentrum, sobald ein Sync fehlerfrei durchlief. Erscheint nur, solange die Dynamische Insel ausgeschaltet ist.", zustand: hilfe)

                    Toggle("Blatt wurde aktualisiert (Silent Update)", isOn: $benachrichtigeBlattAktualisiert)
                        .onChange(of: benachrichtigeBlattAktualisiert) { _, neu in AppEinstellungen.benachrichtigeBlattAktualisiert = neu }
                        .einstellungsHilfe("Warnt dich, wenn Dozenten eine Datei still ausgetauscht oder eine korrigierte Version eines Übungsblatts hochgeladen haben. Erscheint nur, solange die Dynamische Insel ausgeschaltet ist.", zustand: hilfe)
                }

            } header: {
                Text("Benachrichtigungen")
            } footer: {
                Text("Mit Dynamischer Insel erscheinen Sync-Zustand, Fehler sowie neue und aktualisierte Dateien direkt an der Notch. Ohne Insel kommen die Mitteilungen aus dem macOS-Mitteilungszentrum; „Sync fehlgeschlagen“ ist immer aktiv.")
            }

            Section {
                LabeledContent("Hinweisstil", value: hinweisStil)
                    .einstellungsHilfe("Zeigt, ob macOS-Mitteilungen nach wenigen Sekunden verschwinden (Banner) oder stehen bleiben (Hinweise).", zustand: hilfe)

                Button("Systemeinstellungen öffnen") { oeffneHinweisStilEinstellungen() }
                    .einstellungsHilfe("Öffnet die macOS-Mitteilungseinstellungen, um StudySync auf „Dauerhaft“ zu stellen, damit Frist-Vorschläge nicht übersehen werden.", zustand: hilfe)
            } header: {
                Text("System-Hinweise")
            } footer: {
                Text("„Dauerhaft“ hält die Vorschläge stehen, bis du reagierst. Das lässt sich in den macOS-Systemeinstellungen umstellen.")
            }

            Section {
                Picker("Erinnerungs-Liste", selection: $erinnerungsListeId) {
                    Text("Standard (System wählt)").tag("")
                    ForEach(erinnerungsListen, id: \.id) { liste in
                        Text(liste.titel).tag(liste.id)
                    }
                }
                .onChange(of: erinnerungsListeId) { _, neu in
                    AppEinstellungen.erinnerungenListeId = neu.isEmpty ? nil : neu
                }
                .einstellungsHilfe("Wählt die Liste in Apples Erinnerungen-App, in die bestätigte Fristen eingetragen werden (z. B. „Uni Aufgaben“).", zustand: hilfe)
            } header: {
                Text("Apple Erinnerungen")
            } footer: {
                Text(erinnerungsListen.isEmpty
                     ? "Keine Listen gefunden – bitte den Zugriff unter Systemeinstellungen → Datenschutz & Sicherheit → Erinnerungen erlauben."
                     : "Bestätigte Termine werden in dieser Liste der macOS-Erinnerungen-App eingetragen.")
            }
        }
    }

    // MARK: - Reiter 5: Anmeldungen

    private var quellenMitAnmeldung: [QuellenEintrag] {
        quellen.filter { $0.brauchtAnmeldung && $0.fehler == nil }
    }

    private var anmeldungenTab: some View {
        Form {
            Section {
                ForEach(quellenMitAnmeldung) { quelle in
                    DisclosureGroup {
                        anmeldungFelder(quelle)
                    } label: {
                        quellenZeile(quelle)
                    }
                }
            } header: {
                Text("Anmeldungen")
            } footer: {
                Text("Jede Quelle hat ihr eigenes Passwort, gespeichert im Apple Schlüsselbund. "
                     + "Beim Hinzufügen eines Fachs fragt StudySync die Anmeldung direkt im "
                     + "Dialog ab; hier pflegst und änderst du sie.")
            }
        }
    }

    private func quellenZeile(_ quelle: QuellenEintrag) -> some View {
        HStack(spacing: 8) {
            Image(systemName: quelle.symbol)
                .font(.system(size: 13))
                .foregroundStyle(Quellen.farbe(quelle.farbe))
                .frame(width: 18)
            VStack(alignment: .leading, spacing: 1) {
                Text(quelle.label)
                    .font(.system(size: 13, weight: .medium, design: .rounded))
                Text(beschreibungFuer(quelle))
                    .font(.system(size: 10, design: .rounded))
                    .foregroundStyle(.secondary)
            }
            Spacer()
            Image(systemName: anmelden.hatAnmeldung(quelle)
                  ? "checkmark.circle.fill" : "circle.dashed")
                .foregroundStyle(anmelden.hatAnmeldung(quelle) ? D.statusGruen : D.text2)
                .font(.system(size: 12))
                .accessibilityLabel(anmelden.hatAnmeldung(quelle)
                    ? "Anmeldung eingerichtet" : "Noch keine Anmeldung eingerichtet")
        }
    }

    private func beschreibungFuer(_ quelle: QuellenEintrag) -> String {
        switch quelle.auth {
        case "browser_login": return "Browser-Anmeldung (Shibboleth / myLogin)"
        case "form_login": return "Formular-Anmeldung"
        default: return "Keine Anmeldung nötig"
        }
    }

    @ViewBuilder
    private func anmeldungFelder(_ quelle: QuellenEintrag) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            if quelle.auth == "browser_login" {
                Text("Diese Anmeldung gilt für alle Fächer aus \(quelle.label).")
                    .font(.system(size: 11, design: .rounded))
                    .foregroundStyle(D.text2)
                    .fixedSize(horizontal: false, vertical: true)
            }
            AnmeldeFormular(quelle: quelle, engine: engine)
        }
    }

    // MARK: - Reiter 6: Wartung

    private var wartungTab: some View {
        Form {
            Section {
                Toggle("Beim Anmelden im Hintergrund starten", isOn: $beimAnmeldenStarten)
                    .onChange(of: beimAnmeldenStarten) { _, neu in AppEinstellungen.beimAnmeldenStarten = neu }
                    .einstellungsHilfe("Registriert StudySync als macOS-Anmeldeobjekt, sodass die automatische Synchronisation nach dem Hochfahren läuft.", zustand: hilfe)

                if beimAnmeldenStarten && SMAppService.mainApp.status == .requiresApproval {
                    Button("Systemeinstellungen öffnen") { AppEinstellungen.oeffneAnmeldeobjekteEinstellungen() }
                        .einstellungsHilfe("Öffnet die Systemeinstellungen unter „Anmeldeobjekte“, um den Autostart freizuschalten.", zustand: hilfe)
                }
            } header: {
                Text("Hintergrund & Autostart")
            } footer: {
                Text(loginItemFooterText)
            }

            Section {
                LabeledContent {
                    HStack {
                        if let hinweis = cacheGeloeschtHinweis {
                            Text(hinweis).font(.caption).foregroundStyle(.secondary)
                        }
                        Button {
                            let geloescht = engine.loescheCaches()
                            cacheGeloeschtHinweis = geloescht.isEmpty
                                ? "Caches waren bereits leer."
                                : "\(geloescht.count) Cache-Dateien bereinigt."
                        } label: {
                            Label("Caches leeren", systemImage: "trash")
                        }
                    }
                } label: {
                    Text("Sitzungs- und Katalog-Cache")
                }
                .einstellungsHilfe("Löscht gespeicherte Browser-Sitzungen und gecachte Übungsblatt-Listen. Hilft, wenn ILIAS eine veraltete Ansicht zeigt.", zustand: hilfe)
            } header: {
                Text("Wartung")
            } footer: {
                Text("Bereinigt temporäre Sitzungs-Cookies, Kurslisten und den Altklausuren-Katalog.")
            }

            Section {
                HStack {
                    Button("Exportieren…") { exportiereConfig() }
                    Button("Importieren…") { importiereConfig() }
                }
            } header: {
                Text("Sichern & Übertragen")
            } footer: {
                Text("Exportiert deine config.json (Fächer, Zeitpläne, Ordner) in den Downloads-Ordner bzw. übernimmt eine solche Datei.")
            }

            Section {
                Button(role: .destructive) {
                    zeigeBeendenWarnung = true
                } label: {
                    Label("App beenden", systemImage: "power")
                }
                .alert("App wirklich beenden?", isPresented: $zeigeBeendenWarnung) {
                    Button("Beenden", role: .destructive) {
                        AppQuit.erlaubt = true
                        NSApp.terminate(nil)
                    }
                    Button("Abbrechen", role: .cancel) {}
                } message: {
                    Text("Die App wird vollständig beendet – danach laufen kein Auto-Sync und keine Fristenerinnerungen mehr.")
                }
            } header: {
                Text("App beenden")
            } footer: {
                Text("StudySync ist für den Dauerbetrieb gedacht (⌘Q wird abgefangen); hier kannst du sie explizit schließen.")
            }
        }
    }

    // MARK: - Hilfsfunktionen

    private func posteDashboardEinstellung(_ schreibe: @autoclosure () -> Void) {
        schreibe()
        NotificationCenter.default.post(name: .dashboardEinstellungGeaendert, object: nil)
    }

    private func waehleDownloadOrdner() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        panel.prompt = "Als Speicherort wählen"
        panel.message = "Wähle den Ordner für deine Uni-Dateien:"
        if panel.runModal() == .OK, let url = panel.url {
            do {
                try engine.setzeDownloadOrdner(url)
                downloadOrdnerUrl = url
                NotificationCenter.default.post(name: .configImportiert, object: nil)
            } catch {
                configHinweis = ConfigHinweis(text: "Ordner konnte nicht gespeichert werden: \(error.localizedDescription)", fehler: true)
            }
        }
    }

    private var loginItemFooterText: String {
        if !beimAnmeldenStarten {
            return "Aus – die App startet beim Anmelden nicht automatisch."
        }
        switch SMAppService.mainApp.status {
        case .requiresApproval:
            return "Erlaubnis nötig: Systemeinstellungen → Allgemein → Anmeldeobjekte → StudySync aktivieren."
        case .notRegistered, .notFound:
            return "Wird beim nächsten App-Start automatisch registriert."
        default:
            return "Aktiv – die App startet automatisch mit macOS und läuft im Hintergrund."
        }
    }

    private func aktualisiereStil() {
        UNUserNotificationCenter.current().getNotificationSettings { settings in
            let banner = settings.alertStyle == .banner
            DispatchQueue.main.async {
                hinweisStil = banner ? "Vorübergehend (Banner) – verschwindet" : "Dauerhaft – bleibt stehen"
            }
        }
    }

    private func oeffneHinweisStilEinstellungen() {
        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.Notifications-Settings.extension")!)
    }

    private func ladeErinnerungsListen() {
        erinnerungsListen = ErinnerungenStore.shared.verfuegbareListen()
        // Bug 115: Ohne Berechtigung (oder leserlichem Ergebnis) ist die
        // Liste leer – dann darf die gespeicherte Auswahl NICHT gelöscht
        // werden, sonst löscht das bloße Öffnen der Einstellungen die
        // angelegte Erinnerungs-Liste.
        if !erinnerungsListen.isEmpty,
           !erinnerungsListeId.isEmpty,
           !erinnerungsListen.contains(where: { $0.id == erinnerungsListeId }) {
            erinnerungsListeId = ""
            AppEinstellungen.erinnerungenListeId = nil
        }
    }

    private func exportiereConfig() {
        guard FileManager.default.fileExists(atPath: engine.configUrl.path) else {
            configHinweis = ConfigHinweis(
                text: "Keine config.json gefunden (unter „\(engine.configUrl.path)“).",
                fehler: true
            )
            return
        }
        guard let downloads = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first else {
            configHinweis = ConfigHinweis(text: "Downloads-Ordner wurde nicht gefunden.", fehler: true)
            return
        }
        do {
            let ziel = downloads.appendingPathComponent("ilias-config.json")
            try Data(contentsOf: engine.configUrl).write(to: ziel, options: .atomic)
            configHinweis = ConfigHinweis(
                text: "Deine Config wurde nach „\(ziel.path)“ exportiert.\nDu kannst sie dort kopieren oder zum Teilen nutzen.",
                fehler: false
            )
        } catch {
            configHinweis = ConfigHinweis(
                text: "Export fehlgeschlagen: \(error.localizedDescription)",
                fehler: true
            )
        }
    }

    private func importiereConfig() {
        let panel = NSOpenPanel()
        panel.title = "Config-Datei auswählen"
        panel.message = "Wähle eine exportierte ilias-config.json"
        panel.allowedContentTypes = [.json]
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        NSApp.activate(ignoringOtherApps: true)
        panel.runModal()

        guard let url = panel.url else { return }
        do {
            let data = try Data(contentsOf: url)
            _ = try JSONDecoder().decode(Konfig.self, from: data)
            try data.write(to: engine.configUrl, options: .atomic)
            NotificationCenter.default.post(name: .configImportiert, object: nil)
            configHinweis = ConfigHinweis(
                text: "Config aus „\(url.lastPathComponent)“ wurde übernommen.\nDie Fachliste wird neu geladen und das Fenster wird aktualisiert.",
                fehler: false
            )
        } catch {
            configHinweis = ConfigHinweis(
                text: "Die Datei „\(url.lastPathComponent)“ ist keine gültige StudySync-Config und wurde abgelehnt.\n\(error.localizedDescription)",
                fehler: true
            )
        }
    }
}