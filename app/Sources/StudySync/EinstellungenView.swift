import ServiceManagement
import SwiftUI
import UniformTypeIdentifiers
import UserNotifications

/// Status des im Schlüsselbund hinterlegten Auto-Login-Passworts.
enum PasswortStatus: Equatable {
    case unbekannt
    case gespeichert(benutzer: String)
    case nichtGespeichert
    case fehler
}

/// Rückmeldung nach Config-Import/-Export (als Alert angezeigt).
private struct ConfigHinweis: Identifiable {
    let id = UUID()
    let text: String
    let fehler: Bool
}

/// Einstellungen-Fenster (erreichbar über „StudySync → Einstellungen…“).
struct EinstellungenView: View {
    @State private var abgabenVorschlaege = AppEinstellungen.abgabenVorschlaege
    @State private var benachrichtigungsTon = AppEinstellungen.benachrichtigungsTon
    @State private var benachrichtigeSyncAbgeschlossen = AppEinstellungen.benachrichtigeSyncAbgeschlossen
    @State private var benachrichtigeBlattAktualisiert = AppEinstellungen.benachrichtigeBlattAktualisiert
    @State private var autoSyncAktiv = AppEinstellungen.autoSyncAktiv
    @State private var beimAnmeldenStarten = AppEinstellungen.beimAnmeldenStarten
    @State private var autoLoginAktiv = AppEinstellungen.autoLoginAktiv
    @State private var benutzer = AppEinstellungen.autoLoginBenutzer
    @State private var passwort = ""
    @State private var hinweisStil: String = "…"
    @State private var stilBanner = true
    @State private var passwortStatus: PasswortStatus = .unbekannt
    @State private var zeigeBeendenWarnung = false
    @State private var configHinweis: ConfigHinweis?
    @State private var erinnerungsListen: [(id: String, titel: String)] = []
    @State private var erinnerungsListeId = AppEinstellungen.erinnerungenListeId ?? ""
    @State private var seitenleistenBreite = AppEinstellungen.seitenleistenBreite
    @State private var dropAndAskAktiv = AppEinstellungen.dropAndAskAktiv
    @State private var timelineAnzeigen = AppEinstellungen.timelineAnzeigen
    @State private var dashboardSyncKarte = AppEinstellungen.dashboardSyncKarte
    @State private var dashboardAutoSyncKarte = AppEinstellungen.dashboardAutoSyncKarte
    @State private var dashboardStatistikKarte = AppEinstellungen.dashboardStatistikKarte
    @State private var dashboardAbgabenKarte = AppEinstellungen.dashboardAbgabenKarte
    @State private var dashboardLetzteDateienKarte = AppEinstellungen.dashboardLetzteDateienKarte

    var body: some View {
        TabView {
            allgemeinTab
                .tabItem { Label("Allgemein", systemImage: "gearshape") }
                .tag(1)
            benachrichtigungenTab
                .tabItem { Label("Benachrichtigungen", systemImage: "bell") }
                .tag(2)
            hintergrundTab
                .tabItem { Label("Hintergrund", systemImage: "play.circle") }
                .tag(3)
            konfigurationTab
                .tabItem { Label("Konfiguration", systemImage: "slider.horizontal.3") }
                .tag(4)
        }
        .frame(width: 460, height: 500)
        .onAppear {
            aktualisiereStil()
            ladeErinnerungsListen()
            if autoLoginAktiv {
                pruefePasswortStatus()
            }
        }
    }

    // MARK: - Tabs

    /// Tab „Allgemein“: Benachrichtigungs-Grundeinstellungen + Auto-Sync-Schalter.
    private var allgemeinTab: some View {
        Form {
            Section {
                Toggle("Ton abspielen", isOn: $benachrichtigungsTon)
                    .onChange(of: benachrichtigungsTon) { AppEinstellungen.benachrichtigungsTon = $0 }
                Toggle("Automatischer Sync (Vortags-Plan)", isOn: $autoSyncAktiv)
                    .onChange(of: autoSyncAktiv) { AppEinstellungen.autoSyncAktiv = $0 }
                Toggle("Drop & Ask (Drag & Drop auf Menüleisten-Icon)", isOn: $dropAndAskAktiv)
                    .onChange(of: dropAndAskAktiv) { AppEinstellungen.dropAndAskAktiv = $0; NotificationCenter.default.post(name: .dropAndAskEinstellungGeaendert, object: nil) }
                Toggle("Semester-Zeitstrahl in Fächern anzeigen", isOn: $timelineAnzeigen)
                    .onChange(of: timelineAnzeigen) { AppEinstellungen.timelineAnzeigen = $0; NotificationCenter.default.post(name: .timelineAnzeigenGeaendert, object: nil) }
                LabeledContent("Fenster-Seitenleiste") {
                    HStack {
                        Slider(value: $seitenleistenBreite, in: 160...400, step: 8)
                            .frame(maxWidth: 200)
                            .onChange(of: seitenleistenBreite) {
                                AppEinstellungen.seitenleistenBreite = $0
                                NotificationCenter.default.post(name: .seitenleistenBreiteGeaendert, object: nil)
                            }
                        Text("\(Int(seitenleistenBreite)) pt")
                            .monospacedDigit()
                            .frame(width: 44, alignment: .trailing)
                    }
                }
            } header: {
                Text("Allgemein")
            } footer: {
                Text("Die Fenster-Seitenleiste öffnet standardmäßig in dieser Breite (160–400 pt); du kannst sie im Fenster trotzdem weiterhin frei ziehen.")
            }

            Section {
                Toggle("Karte „Letzter Sync“", isOn: $dashboardSyncKarte)
                    .onChange(of: dashboardSyncKarte) { posteDashboardEinstellung(AppEinstellungen.dashboardSyncKarte = $0) }
                Toggle("Karte „Nächster Auto-Sync“", isOn: $dashboardAutoSyncKarte)
                    .onChange(of: dashboardAutoSyncKarte) { posteDashboardEinstellung(AppEinstellungen.dashboardAutoSyncKarte = $0) }
                Toggle("Karte „Statistik“", isOn: $dashboardStatistikKarte)
                    .onChange(of: dashboardStatistikKarte) { posteDashboardEinstellung(AppEinstellungen.dashboardStatistikKarte = $0) }
                Toggle("Karte „Nächste Abgabefristen“", isOn: $dashboardAbgabenKarte)
                    .onChange(of: dashboardAbgabenKarte) { posteDashboardEinstellung(AppEinstellungen.dashboardAbgabenKarte = $0) }
                Toggle("Liste „Zuletzt heruntergeladen“", isOn: $dashboardLetzteDateienKarte)
                    .onChange(of: dashboardLetzteDateienKarte) { posteDashboardEinstellung(AppEinstellungen.dashboardLetzteDateienKarte = $0) }
            } header: {
                Text("Dashboard")
            } footer: {
                Text("Bestimmt, welche Karten auf der Startseite („Übersicht“) angezeigt werden. Die Abgabefristen-Karte listet die nächsten fälligen Übungsblätter über alle Fächer.")
            }
        }
        .formStyle(.grouped)
    }

    /// Schreibt die Einstellung und benachrichtigt das offene Dashboard.
    private func posteDashboardEinstellung(_ schreibe: @autoclosure () -> Void) {
        schreibe()
        NotificationCenter.default.post(name: .dashboardEinstellungGeaendert, object: nil)
    }

    /// Tab „Benachrichtigungen“: Art der Benachrichtigungen + Hinweisstil +
    /// Ziel-Liste für Erinnerungen.
    private var benachrichtigungenTab: some View {
        Form {
            Section {
                Toggle("Abgabetermine vorschlagen", isOn: $abgabenVorschlaege)
                    .onChange(of: abgabenVorschlaege) { AppEinstellungen.abgabenVorschlaege = $0 }
                Toggle("Sync abgeschlossen", isOn: $benachrichtigeSyncAbgeschlossen)
                    .onChange(of: benachrichtigeSyncAbgeschlossen) { AppEinstellungen.benachrichtigeSyncAbgeschlossen = $0 }
                Toggle("Blatt wurde aktualisiert", isOn: $benachrichtigeBlattAktualisiert)
                    .onChange(of: benachrichtigeBlattAktualisiert) { AppEinstellungen.benachrichtigeBlattAktualisiert = $0 }
            } header: {
                Text("Benachrichtigt werden")
            } footer: {
                Text("„Blatt wurde aktualisiert“ meldet ersetzte Übungsblätter (Silent Updates). „Sync fehlgeschlagen“ und „App-Update-Meldungen“ sind bewusst immer an, damit du Fehler und Update-Status nie verpasst.")
            }

            Section {
                LabeledContent("Hinweisstil", value: hinweisStil)
                Button("Systemeinstellungen öffnen (Hinweisstil)") {
                    oeffneHinweisStilEinstellungen()
                }
            } header: {
                Text("Benachrichtigungen")
            } footer: {
                Text("„Dauerhaft“ hält den Vorschlag stehen, bis du reagierst – wie beim Wecker. Das lässt sich nur in den macOS-Systemeinstellungen umstellen; unsere App nimmt den Rest automatisch vor.")
            }

            Section {
                Picker("Erinnerungs-Liste", selection: $erinnerungsListeId) {
                    Text("Standard (System wählt)").tag("")
                    ForEach(erinnerungsListen, id: \.id) { liste in
                        Text(liste.titel).tag(liste.id)
                    }
                }
                .onChange(of: erinnerungsListeId) { neue in
                    AppEinstellungen.erinnerungenListeId = neue.isEmpty ? nil : neue
                }
                .onAppear { ladeErinnerungsListen() }
            } header: {
                Text("Erinnerungs-Liste")
            } footer: {
                Text(erinnerungsListen.isEmpty
                     ? "Keine Listen gefunden – bitte den „Erinnerungen“-Zugriff unter Systemeinstellungen → Datenschutz & Sicherheit → Erinnerungen erlauben."
                     : "Bestätigte Abgabe-Termine werden in dieser Liste der Erinnerungen-App angelegt. „Standard“ nutzt weiterhin „Uni Aufgaben“, falls vorhanden – sonst die Standardliste des Systems.")
            }
        }
        .formStyle(.grouped)
    }

    /// Tab „Hintergrund“: Login-Item + Auto-Login für abgelaufene Sessions.
    private var hintergrundTab: some View {
        Form {
            Section {
                Toggle("Beim Anmelden im Hintergrund starten", isOn: $beimAnmeldenStarten)
                    .onChange(of: beimAnmeldenStarten) { AppEinstellungen.beimAnmeldenStarten = $0 }
                if beimAnmeldenStarten && SMAppService.mainApp.status == .requiresApproval {
                    Button("Systemeinstellungen öffnen") {
                        AppEinstellungen.oeffneAnmeldeobjekteEinstellungen()
                    }
                }
            } header: {
                Text("Hintergrund")
            } footer: {
                Text(loginItemFooterText)
            }

            Section {
                Toggle("Auto-Login bei abgelaufener Session", isOn: $autoLoginAktiv)
                    .onChange(of: autoLoginAktiv) {
                        AppEinstellungen.autoLoginAktiv = $0
                        if !$0 {
                            Schluesselbund.loesche(benutzer: benutzer)
                            passwort = ""
                            passwortStatus = .nichtGespeichert
                        } else {
                            pruefePasswortStatus()
                        }
                    }
                if autoLoginAktiv {
                    TextField("Benutzername", text: $benutzer)
                        .onChange(of: benutzer) {
                            AppEinstellungen.autoLoginBenutzer = $0
                            passwortStatus = .unbekannt
                        }
                        .onSubmit { pruefePasswortStatus() }
                    SecureField("Passwort (Apple Schlüsselbund)", text: $passwort)
                    HStack(spacing: 8) {
                        Button("Passwort speichern") {
                            AppEinstellungen.autoLoginBenutzer = benutzer.trimmingCharacters(in: .whitespacesAndNewlines)
                            if Schluesselbund.speichere(password: passwort, fuer: benutzer.trimmingCharacters(in: .whitespacesAndNewlines)) {
                                passwort = ""
                                passwortStatus = .gespeichert(benutzer: benutzer.trimmingCharacters(in: .whitespacesAndNewlines))
                            } else {
                                passwortStatus = .fehler
                            }
                        }
                        .disabled(passwort.isEmpty || benutzer.isEmpty)
                        if let belegt = belegterBenutzer, belegt.isEmpty == false {
                            Button("Entfernen") {
                                Schluesselbund.loesche(benutzer: belegt)
                                passwort = ""
                                passwortStatus = .nichtGespeichert
                            }
                        }
                    }
                    statusAnzeige
                }
            } header: {
                Text("Auto-Login (ILIAS)")
            } footer: {
                Text("Wenn die Session im ILIAS abläuft, meldet sich die App automatisch mit deinen gespeicherten Zugangsdaten an – ohne Browser zu öffnen. Das Passwort liegt nur im Apple Schlüsselbund und wird beim Reparieren nie im Klartext geloggt.")
            }
        }
        .formStyle(.grouped)
    }

    /// Tab „Konfiguration“: Config-Transfer, Statistik und Beenden.
    private var konfigurationTab: some View {
        Form {
            Section {
                HStack(spacing: 8) {
                    Button {
                        exportiereConfig()
                    } label: {
                        Label("Config exportieren", systemImage: "square.and.arrow.up")
                    }
                    Button {
                        importiereConfig()
                    } label: {
                        Label("Config importieren…", systemImage: "square.and.arrow.down")
                    }
                }
                .alert(item: $configHinweis) { hinweis in
                    Alert(
                        title: Text(hinweis.fehler ? "Config abgelehnt" : "Config übernommen"),
                        message: Text(hinweis.text),
                        dismissButton: .default(Text("OK"))
                    )
                }
            } header: {
                Text("Konfiguration")
            } footer: {
                Text("Export speichert deine config.json (Fächer, Stichworte, Sync-Zeitplan) als „ilias-config.json“ in den Downloads-Ordner. Import übernimmt eine solche Datei wieder – ungültige Dateien werden abgelehnt.")
            }

            Section {
                Button {
                    NotificationCenter.default.post(name: .statistikFensterOeffnen, object: nil)
                } label: {
                    Label("Statistik…", systemImage: "chart.bar")
                }
            } header: {
                Text("Statistik")
            } footer: {
                Text("Zeigt die bisherigen Download- und Sync-Zahlen in einem eigenen Fenster.")
            }

            Section {
                Button(role: .destructive) {
                    zeigeBeendenWarnung = true
                } label: {
                    Label("App beenden", systemImage: "power")
                }
                .buttonStyle(.borderedProminent)
                .alert("App wirklich beenden?", isPresented: $zeigeBeendenWarnung) {
                    Button("Beenden", role: .destructive) {
                        AppQuit.erlaubt = true
                        NSApp.terminate(nil)
                    }
                    Button("Abbrechen", role: .cancel) {}
                } message: {
                    Text("Die App wird vollständig beendet – danach funktioniert sie nicht mehr: kein Auto-Sync, keine automatischen Aktualisierungen, keine Abgabe-Erinnerungen. Um sie wieder zu nutzen, musst du sie manuell öffnen.")
                }
            } header: {
                Text("Beenden")
            } footer: {
                Text("Die App ist als Hintergrund-Dienst gedacht (auch ⌘Q wird abgefangen). Mit diesem Knopf kannst du sie bewusst beenden – etwa vor einer Neuinstallation. Anschließend erscheint kein Menüleisten-Symbol mehr.")
            }
        }
        .formStyle(.grouped)
    }

    /// Erklärtext zum Login-Item – orientiert sich am SCHALTER-Zustand, damit
    /// der Text nie dem Toggle widerspricht (z. B. nach fehlgeschlagenem
    /// Unregister meldet das System sonst noch "Aktiv", während der Schalter aus ist).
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

    /// Benutzer, für den aktuell ein Passwort im Schlüsselbund liegt (falls einer).
    private var belegterBenutzer: String? {
        guard autoLoginAktiv, !benutzer.isEmpty,
              Schluesselbund.holePassword(fuer: benutzer) != nil else { return nil }
        return benutzer
    }

    /// Anzeige des Auto-Login-Status (gespeichert / nicht gespeichert / Fehler).
    @ViewBuilder
    private var statusAnzeige: some View {
        switch passwortStatus {
        case .unbekannt:
            EmptyView()
        case .gespeichert(let b):
            HStack(spacing: 6) {
                Image(systemName: "checkmark.circle.fill")
                    .foregroundStyle(.green)
                Text("Zugangsdaten für „\(b)“ sind im Schlüsselbund gespeichert.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        case .nichtGespeichert:
            HStack(spacing: 6) {
                Image(systemName: "exclamationmark.circle")
                    .foregroundStyle(.orange)
                Text("Noch keine Zugangsdaten gespeichert.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        case .fehler:
            HStack(spacing: 6) {
                Image(systemName: "xmark.circle")
                    .foregroundStyle(.red)
                Text("Speichern fehlgeschlagen. Bitte erneut versuchen.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }

    /// Prüft beim Öffnen / Benutzerwechsel, ob ein Passwort hinterlegt ist.
    private func pruefePasswortStatus() {
        let b = benutzer.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !b.isEmpty else {
            passwortStatus = .nichtGespeichert
            return
        }
        if Schluesselbund.holePassword(fuer: b) != nil {
            passwortStatus = .gespeichert(benutzer: b)
        } else {
            passwortStatus = .nichtGespeichert
        }
    }

    private func aktualisiereStil() {
        UNUserNotificationCenter.current().getNotificationSettings { settings in
            let banner = settings.alertStyle == .banner
            stilBanner = banner
            hinweisStil = banner ? "Vorübergehend (Banner) – verschwindet" : "Dauerhaft – bleibt stehen"
        }
    }

    private func oeffneHinweisStilEinstellungen() {
        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.Notifications-Settings.extension")!)
    }

    /// Lädt die verfügbaren Erinnerungs-Listen; eine gewählte Liste, die in der
    /// Zwischenzeit gelöscht wurde, wird dabei still auf „Standard“ zurückgesetzt.
    private func ladeErinnerungsListen() {
        erinnerungsListen = ErinnerungenStore.shared.verfuegbareListen()
        if !erinnerungsListeId.isEmpty,
           !erinnerungsListen.contains(where: { $0.id == erinnerungsListeId }) {
            erinnerungsListeId = ""
            AppEinstellungen.erinnerungenListeId = nil
        }
    }

    /// Kopiert config.json als „ilias-config.json“ in den Downloads-Ordner.
    private func exportiereConfig() {
        let engine = EngineClient(projectDir: EngineClient.defaultProjectDir)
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

    /// Lässt eine Config-Datei auswählen, prüft sie und übernimmt sie als config.json.
    private func importiereConfig() {
        let panel = NSOpenPanel()
        panel.title = "Config-Datei auswählen"
        panel.message = "Wähle eine exportierte ilias-config.json"
        panel.allowedContentTypes = [.json]
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        NSApp.activate(ignoringOtherApps: true)
        panel.runModal()

        guard panel.url != nil else { return } // Abgebrochen
        guard let url = panel.url else { return }
        let engine = EngineClient(projectDir: EngineClient.defaultProjectDir)
        do {
            let data = try Data(contentsOf: url)
            // Validierung: Muss gültiges JSON UND eine vollständige Konfiguration
            // sein (alle Pflichtfelder des Konfig-Schemas) – sonst ablehnen.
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