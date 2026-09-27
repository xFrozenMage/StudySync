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

/// Einstellungen-Fenster (erreichbar über „StudySync → Einstellungen…“ bzw. ⌘,).
struct EinstellungenView: View {
    private let engine = EngineClient(projectDir: EngineClient.defaultProjectDir)

    // Allgemein & Sync
    @State private var downloadOrdnerUrl: URL = EngineClient(projectDir: EngineClient.defaultProjectDir).leseDownloadOrdner()
    @State private var autoSyncAktiv = AppEinstellungen.autoSyncAktiv
    @State private var benachrichtigungsTon = AppEinstellungen.benachrichtigungsTon
    @State private var dropAndAskAktiv = AppEinstellungen.dropAndAskAktiv
    @State private var timelineAnzeigen = AppEinstellungen.timelineAnzeigen
    @State private var seitenleistenBreite = AppEinstellungen.seitenleistenBreite
    @State private var dashboardSyncKarte = AppEinstellungen.dashboardSyncKarte
    @State private var dashboardAutoSyncKarte = AppEinstellungen.dashboardAutoSyncKarte
    @State private var dashboardStatistikKarte = AppEinstellungen.dashboardStatistikKarte
    @State private var dashboardAbgabenKarte = AppEinstellungen.dashboardAbgabenKarte

    // Benachrichtigungen
    @State private var abgabenVorschlaege = AppEinstellungen.abgabenVorschlaege
    @State private var abgabeVorwarnzeitTage = AppEinstellungen.abgabeVorwarnzeitTage
    @State private var benachrichtigeSyncAbgeschlossen = AppEinstellungen.benachrichtigeSyncAbgeschlossen
    @State private var benachrichtigeBlattAktualisiert = AppEinstellungen.benachrichtigeBlattAktualisiert
    @State private var hinweisStil: String = "…"
    @State private var erinnerungsListen: [(id: String, titel: String)] = []
    @State private var erinnerungsListeId = AppEinstellungen.erinnerungenListeId ?? ""

    // Uni-Account & Abgabe
    @State private var autoLoginAktiv = AppEinstellungen.autoLoginAktiv
    @State private var benutzer = AppEinstellungen.autoLoginBenutzer
    @State private var passwort = ""
    @State private var passwortStatus: PasswortStatus = .unbekannt
    @State private var testLoginLaeuft = false
    @State private var testLoginErgebnis: (erfolg: Bool, nachricht: String)?
    @State private var abgabeSicherheitsabfrage = AppEinstellungen.abgabeSicherheitsabfrage
    @State private var abgabeCacheStunden = AppEinstellungen.abgabeCacheStunden

    // Erweitert & Wartung
    @State private var beimAnmeldenStarten = AppEinstellungen.beimAnmeldenStarten
    @State private var cacheGeloeschtHinweis: String?
    @State private var configHinweis: ConfigHinweis?
    @State private var zeigeBeendenWarnung = false

    var body: some View {
        TabView {
            allgemeinTab
                .tabItem { Label("Allgemein", systemImage: "gearshape") }
                .tag(1)
            benachrichtigungenTab
                .tabItem { Label("Benachrichtigungen", systemImage: "bell") }
                .tag(2)
            accountTab
                .tabItem { Label("Uni-Account", systemImage: "person.badge.key") }
                .tag(3)
            wartungTab
                .tabItem { Label("Wartung", systemImage: "wrench.and.screwdriver") }
                .tag(4)
        }
        .frame(width: 500, height: 560)
        .onAppear {
            aktualisiereStil()
            ladeErinnerungsListen()
            downloadOrdnerUrl = engine.leseDownloadOrdner()
            if autoLoginAktiv {
                pruefePasswortStatus()
            }
        }
    }

    // MARK: - Tab 1: Allgemein & Sync

    private var allgemeinTab: some View {
        Form {
            Section {
                LabeledContent {
                    HStack(spacing: 8) {
                        Button {
                            NSWorkspace.shared.selectFile(nil, inFileViewerRootedAtPath: downloadOrdnerUrl.path)
                        } label: {
                            HStack(spacing: 4) {
                                Image(systemName: "folder")
                                Text("Im Finder öffnen")
                            }
                        }
                        .help("Öffnet deinen aktuellen Uni-Downloadordner direkt im macOS Finder.")

                        Button("Ändern…") {
                            waehleDownloadOrdner()
                        }
                        .help("Wählt einen neuen Zielordner auf deinem Mac für alle synchronisierten Uni-Dateien aus.")
                    }
                } label: {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Download-Ordner")
                        Text(downloadOrdnerUrl.path)
                            .font(.system(size: 10, design: .monospaced))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                }
                .help("Der Basispfad auf deiner Festplatte, unter dem Vorlesungsfolien, Übungsblätter und Altklausuren abgelegt werden.")
            } header: {
                Text("Speicherort")
            } footer: {
                Text("Hier speichert StudySync deine synchronisierten Vorlesungsfolien, Übungsblätter und Altklausuren.")
            }

            Section {
                Toggle("Automatischer Sync (Vortags-Plan)", isOn: $autoSyncAktiv)
                    .onChange(of: autoSyncAktiv) { _, neu in AppEinstellungen.autoSyncAktiv = neu }
                    .help("Lädt Vorlesungsfolien und Übungsblätter automatisch am Vortag deiner Termine im Hintergrund herunter, ohne dass du die App öffnen musst.")

                Toggle("Ton bei Hinweisen abspielen", isOn: $benachrichtigungsTon)
                    .onChange(of: benachrichtigungsTon) { _, neu in AppEinstellungen.benachrichtigungsTon = neu }
                    .help("Spielt einen kurzen Systemton ab, wenn wichtige Benachrichtigungen oder Fristvorschläge eingehen.")

                Toggle("Drop & Ask (Drag & Drop auf Menüleisten-Icon)", isOn: $dropAndAskAktiv)
                    .onChange(of: dropAndAskAktiv) { _, neu in
                        AppEinstellungen.dropAndAskAktiv = neu
                        NotificationCenter.default.post(name: .dropAndAskEinstellungGeaendert, object: nil)
                    }
                    .help("Ermöglicht es, beliebige PDF-Dateien direkt auf das StudySync-Icon in der Menüleiste zu ziehen, um sie blitzschnell einem Fach zuzuordnen.")

                Toggle("Semester-Zeitstrahl in Fächern anzeigen", isOn: $timelineAnzeigen)
                    .onChange(of: timelineAnzeigen) { _, neu in
                        AppEinstellungen.timelineAnzeigen = neu
                        NotificationCenter.default.post(name: .timelineAnzeigenGeaendert, object: nil)
                    }
                    .help("Blendet in den Fachdetails eine visuelle Zeitleiste des Semesters mit dem aktuellen Vorlesungsfortschritt und Meilensteinen ein.")

                LabeledContent("Seitenleisten-Breite") {
                    HStack {
                        Slider(value: $seitenleistenBreite, in: 160...400, step: 8)
                            .frame(maxWidth: 180)
                            .onChange(of: seitenleistenBreite) { _, neu in
                                AppEinstellungen.seitenleistenBreite = neu
                                NotificationCenter.default.post(name: .seitenleistenBreiteGeaendert, object: nil)
                            }
                            .help("Schieberegler zur Anpassung der Standardbreite der Fächer-Seitenleiste.")
                        Text("\(Int(seitenleistenBreite)) pt")
                            .monospacedDigit()
                            .frame(width: 44, alignment: .trailing)
                    }
                }
                .help("Legt fest, mit welcher Breite (160–400 pt) die linke Fächerliste beim Öffnen des Hauptfensters startet.")
            } header: {
                Text("Synchronisation & Ansicht")
            }

            Section {
                Toggle("Karte „Letzter Sync“", isOn: $dashboardSyncKarte)
                    .onChange(of: dashboardSyncKarte) { _, neu in posteDashboardEinstellung(AppEinstellungen.dashboardSyncKarte = neu) }
                    .help("Zeigt auf der Startseite an, wann der letzte erfolgreiche Abgleich für deine Fächer durchgeführt wurde.")

                Toggle("Karte „Nächster Auto-Sync“", isOn: $dashboardAutoSyncKarte)
                    .onChange(of: dashboardAutoSyncKarte) { _, neu in posteDashboardEinstellung(AppEinstellungen.dashboardAutoSyncKarte = neu) }
                    .help("Zeigt auf der Startseite den nächsten geplanten automatischen Synchronisations-Zeitpunkt an.")

                Toggle("Karte „Statistik“", isOn: $dashboardStatistikKarte)
                    .onChange(of: dashboardStatistikKarte) { _, neu in posteDashboardEinstellung(AppEinstellungen.dashboardStatistikKarte = neu) }
                    .help("Blendet auf der Startseite eine Übersicht über die Anzahl synchronisierter Fächer, Dokumente und Speicherplatz ein.")

                Toggle("Karte „Nächste Abgabefristen“", isOn: $dashboardAbgabenKarte)
                    .onChange(of: dashboardAbgabenKarte) { _, neu in posteDashboardEinstellung(AppEinstellungen.dashboardAbgabenKarte = neu) }
                    .help("Listet auf der Startseite die demnächst fälligen Übungsblätter über alle deine Fächer hinweg übersichtlich auf.")
            } header: {
                Text("Dashboard-Karten")
            } footer: {
                Text("Bestimmt, welche Info-Karten auf der Startseite („Übersicht“) eingeblendet werden.")
            }
        }
        .formStyle(.grouped)
    }

    // MARK: - Tab 2: Benachrichtigungen

    private var benachrichtigungenTab: some View {
        Form {
            Section {
                Toggle("Abgabetermine vorschlagen", isOn: $abgabenVorschlaege)
                    .onChange(of: abgabenVorschlaege) { _, neu in AppEinstellungen.abgabenVorschlaege = neu }
                    .help("Durchsucht heruntergeladene Übungsblätter nach Fristen und zeigt Benachrichtigungen mit Terminvorschlägen an.")

                if abgabenVorschlaege {
                    Picker("Vorwarnzeit für Erinnerungen", selection: $abgabeVorwarnzeitTage) {
                        Text("1 Tag vorher (am Vortag)").tag(1)
                        Text("2 Tage vor Fristende").tag(2)
                        Text("3 Tage vor Fristende").tag(3)
                    }
                    .onChange(of: abgabeVorwarnzeitTage) { _, neu in
                        AppEinstellungen.abgabeVorwarnzeitTage = neu
                    }
                    .help("Gibt an, wie viele Tage vor Ablauf der Abgabefrist der Vorschlag bzw. die Erinnerung in deiner Aufgabenliste fällig sein soll.")
                }

                Toggle("Sync fehlerfrei abgeschlossen", isOn: $benachrichtigeSyncAbgeschlossen)
                    .onChange(of: benachrichtigeSyncAbgeschlossen) { _, neu in AppEinstellungen.benachrichtigeSyncAbgeschlossen = neu }
                    .help("Informiert dich per macOS-Mitteilung, sobald ein manueller oder automatischer Synchronisationslauf erfolgreich beendet wurde.")

                Toggle("Blatt wurde aktualisiert (Silent Update)", isOn: $benachrichtigeBlattAktualisiert)
                    .onChange(of: benachrichtigeBlattAktualisiert) { _, neu in AppEinstellungen.benachrichtigeBlattAktualisiert = neu }
                    .help("Warnt dich sofort, wenn Dozenten eine Datei auf ILIAS ausgetauscht oder eine korrigierte Version eines Übungsblatts hochgeladen haben.")
            } header: {
                Text("Benachrichtigungen")
            } footer: {
                Text("Kritische Meldungen wie „Sync fehlgeschlagen“ sind aus Sicherheitsgründen immer aktiv.")
            }

            Section {
                LabeledContent("Hinweisstil", value: hinweisStil)
                    .help("Zeigt an, ob Benachrichtigungen von macOS als vorübergehende Banner oder dauerhafte Hinweise dargestellt werden.")
                Button("Systemeinstellungen öffnen (Hinweisstil)") {
                    oeffneHinweisStilEinstellungen()
                }
                .help("Öffnet die macOS-Mitteilungseinstellungen für StudySync, wo du den Hinweisstil auf „Dauerhaft“ umstellen kannst.")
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
                .help("Wählt die Zielliste in der macOS-Erinnerungen-App aus, in der bestätigte Abgabetermine automatisch angelegt werden.")
            } header: {
                Text("Apple Erinnerungen")
            } footer: {
                Text(erinnerungsListen.isEmpty
                     ? "Keine Listen gefunden – bitte den Zugriff unter Systemeinstellungen → Datenschutz & Sicherheit → Erinnerungen erlauben."
                     : "Bestätigte Termine werden in dieser Liste der macOS-Erinnerungen-App eingetragen.")
            }
        }
        .formStyle(.grouped)
    }

    // MARK: - Tab 3: Uni-Account & Abgabe

    private var accountTab: some View {
        Form {
            Section {
                Toggle("Auto-Login mit RZ-Account", isOn: $autoLoginAktiv)
                    .onChange(of: autoLoginAktiv) { _, neu in
                        AppEinstellungen.autoLoginAktiv = neu
                        if !neu {
                            Schluesselbund.loesche(benutzer: benutzer)
                            passwort = ""
                            passwortStatus = .nichtGespeichert
                            testLoginErgebnis = nil
                        } else {
                            pruefePasswortStatus()
                        }
                    }
                    .help("Aktiviert die automatische Anmeldung bei abgelaufener ILIAS-Sitzung und für zugriffsgeschützte Altklausuren via Janus SSO.")

                if autoLoginAktiv {
                    TextField("Benutzername (z. B. df209)", text: $benutzer)
                        .onChange(of: benutzer) { _, neu in
                            AppEinstellungen.autoLoginBenutzer = neu
                            passwortStatus = .unbekannt
                            testLoginErgebnis = nil
                        }
                        .onSubmit { pruefePasswortStatus() }
                        .help("Deine zentrale Uni-Rechenzentrum-Benutzerkennung (z. B. df209).")

                    SecureField("Passwort (Apple Schlüsselbund)", text: $passwort)
                        .help("Dein Passwort für das Uni-Konto. Es wird niemals im Klartext gespeichert, sondern sicher im macOS Schlüsselbund verwahrt.")

                    HStack(spacing: 10) {
                        Button("Passwort speichern") {
                            speichereZugangsdaten()
                        }
                        .disabled(passwort.isEmpty || benutzer.isEmpty)
                        .help("Speichert dein eingegebenes Passwort verschlüsselt im Apple Schlüsselbund.")

                        if let belegt = belegterBenutzer, !belegt.isEmpty {
                            Button("Entfernen") {
                                Schluesselbund.loesche(benutzer: belegt)
                                passwort = ""
                                passwortStatus = .nichtGespeichert
                                testLoginErgebnis = nil
                            }
                            .help("Löscht das hinterlegte Passwort vollständig aus dem Apple Schlüsselbund.")
                        }

                        Spacer()

                        Button {
                            starteLoginTest()
                        } label: {
                            if testLoginLaeuft {
                                ProgressView().controlSize(.mini)
                            } else {
                                HStack(spacing: 4) {
                                    Image(systemName: "bolt.badge.checkmark.fill")
                                    Text("Verbindung testen")
                                }
                            }
                        }
                        .disabled(testLoginLaeuft || !AppEinstellungen.autoLoginVerfuegbar && passwort.isEmpty)
                        .help("Startet im Hintergrund eine echte Anmeldung an Shibboleth/myLogin, um zu verifizieren, dass Benutzername und Passwort stimmen.")
                    }

                    statusAnzeige

                    if let res = testLoginErgebnis {
                        HStack(spacing: 6) {
                            Image(systemName: res.erfolg ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                                .foregroundStyle(res.erfolg ? .green : .red)
                            Text(res.nachricht)
                                .font(.caption)
                                .foregroundStyle(res.erfolg ? .green : .red)
                        }
                    }
                }
            } header: {
                Text("Uni-Account (myLogin / Shibboleth & Janus SSO)")
            } footer: {
                Text("Dient für automatischen Re-Login in ILIAS sowie für geschützte Altklausuren (Janus SSO). Dein Passwort wird ausschließlich im sicheren Apple Schlüsselbund gespeichert.")
            }

            Section {
                Toggle("Vor Abgabe immer Bestätigung anfordern", isOn: $abgabeSicherheitsabfrage)
                    .onChange(of: abgabeSicherheitsabfrage) { _, neu in
                        AppEinstellungen.abgabeSicherheitsabfrage = neu
                    }
                    .help("Öffnet vor jedem echten Upload auf ILIAS einen Bestätigungsdialog, um versehentliche Abgaben zu verhindern.")

                Picker("Abgabe-Cache automatisch erneuern", selection: $abgabeCacheStunden) {
                    Text("Alle 12 Stunden (empfohlen)").tag(12)
                    Text("Alle 24 Stunden").tag(24)
                    Text("Bei jedem App-Start prüfen").tag(0)
                }
                .onChange(of: abgabeCacheStunden) { _, neu in
                    AppEinstellungen.abgabeCacheStunden = neu
                }
                .help("Legt fest, nach welchem Zeitraum die Übungseinheiten frisch von ILIAS geladen werden, damit neue Semesterblätter automatisch erscheinen.")
            } header: {
                Text("Übungsblatt-Abgabe (ILIAS)")
            } footer: {
                Text("Die Sicherheitsabfrage schützt vor unabsichtlichem Absenden. Das Cache-Intervall stellt sicher, dass neue Semesterblätter automatisch erkannt werden.")
            }
        }
        .formStyle(.grouped)
    }

    // MARK: - Tab 4: Erweitert & Wartung

    private var wartungTab: some View {
        Form {
            Section {
                Toggle("Beim Anmelden im Hintergrund starten", isOn: $beimAnmeldenStarten)
                    .onChange(of: beimAnmeldenStarten) { _, neu in
                        AppEinstellungen.beimAnmeldenStarten = neu
                    }
                    .help("Startet StudySync beim Hochfahren oder Anmelden an deinem Mac automatisch lautlos im Hintergrund.")

                if beimAnmeldenStarten && SMAppService.mainApp.status == .requiresApproval {
                    Button("Systemeinstellungen öffnen") {
                        AppEinstellungen.oeffneAnmeldeobjekteEinstellungen()
                    }
                    .help("Öffnet die macOS-Einstellungen unter „Anmeldeobjekte“, um StudySync für den Autostart zu berechtigen.")
                }
            } header: {
                Text("Hintergrund & Autostart")
            } footer: {
                Text(loginItemFooterText)
            }

            Section {
                HStack {
                    Button {
                        let geloescht = engine.loescheCaches()
                        if geloescht.isEmpty {
                            cacheGeloeschtHinweis = "Caches waren bereits leer."
                        } else {
                            cacheGeloeschtHinweis = "\(geloescht.count) Cache-Dateien bereinigt (\(geloescht.joined(separator: ", ")))."
                        }
                    } label: {
                        Label("Abgabe- & Sitzungs-Cache leeren", systemImage: "trash")
                    }
                    .help("Löscht gespeicherte Browser-Sitzungen (session.json) und gecachte Übungsblatt-Listen. Ideal zur Fehlerbehebung, wenn ILIAS eine veraltete Ansicht zeigt.")

                    Spacer()

                    if let hinweis = cacheGeloeschtHinweis {
                        Text(hinweis)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            } header: {
                Text("Wartung & Cache")
            } footer: {
                Text("Bereinigt temporäre Sitzungs-Cookies und den Abgabe-Cache. Hilft sofort, wenn ILIAS eine falsche oder veraltete Ansicht anzeigt.")
            }

            Section {
                HStack(spacing: 8) {
                    Button {
                        exportiereConfig()
                    } label: {
                        Label("Config exportieren", systemImage: "square.and.arrow.up")
                    }
                    .help("Exportiert deine aktuelle Kursliste, Ordnerregeln und Synchronisations-Einstellungen als ilias-config.json in deinen Downloads-Ordner.")

                    Button {
                        importiereConfig()
                    } label: {
                        Label("Config importieren…", systemImage: "square.and.arrow.down")
                    }
                    .help("Importiert eine zuvor exportierte ilias-config.json, um deine Fächer und Einstellungen auf diesem oder einem anderen Mac wiederherzustellen.")
                }
                .alert(item: $configHinweis) { hinweis in
                    Alert(
                        title: Text(hinweis.fehler ? "Config abgelehnt" : "Config übernommen"),
                        message: Text(hinweis.text),
                        dismissButton: .default(Text("OK"))
                    )
                }
            } header: {
                Text("Konfiguration (Backup)")
            } footer: {
                Text("Exportiert deine config.json in den Downloads-Ordner oder importiert eine vorhandene Datei.")
            }

            Section {
                Button(role: .destructive) {
                    zeigeBeendenWarnung = true
                } label: {
                    Label("App beenden", systemImage: "power")
                }
                .buttonStyle(.borderedProminent)
                .help("Beendet StudySync vollständig. Im normalen Betrieb läuft die App dauerhaft im Hintergrund weiter (⌘Q wird abgefangen).")
                .alert("App wirklich beenden?", isPresented: $zeigeBeendenWarnung) {
                    Button("Beenden", role: .destructive) {
                        AppQuit.erlaubt = true
                        NSApp.terminate(nil)
                    }
                    Button("Abbrechen", role: .cancel) {}
                } message: {
                    Text("Die App wird vollständig beendet – danach laufen kein Auto-Sync und keine Abgabe-Erinnerungen mehr.")
                }
            } header: {
                Text("App beenden")
            } footer: {
                Text("Da StudySync für den Dauerbetrieb konzipiert ist (⌘Q wird abgefangen), kannst du sie hier explizit schließen.")
            }
        }
        .formStyle(.grouped)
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

    private func speichereZugangsdaten() {
        let sauberBenutzer = benutzer.trimmingCharacters(in: .whitespacesAndNewlines)
        AppEinstellungen.autoLoginBenutzer = sauberBenutzer
        if Schluesselbund.speichere(password: passwort, fuer: sauberBenutzer) {
            passwort = ""
            passwortStatus = .gespeichert(benutzer: sauberBenutzer)
            testLoginErgebnis = nil
        } else {
            passwortStatus = .fehler
        }
    }

    private func starteLoginTest() {
        let sauberBenutzer = benutzer.trimmingCharacters(in: .whitespacesAndNewlines)
        let pw = !passwort.isEmpty ? passwort : (Schluesselbund.holePassword(fuer: sauberBenutzer) ?? "")
        guard !sauberBenutzer.isEmpty, !pw.isEmpty else { return }

        testLoginLaeuft = true
        testLoginErgebnis = nil

        Task {
            do {
                let res = try await engine.testeLogin(benutzer: sauberBenutzer, passwort: pw)
                await MainActor.run {
                    self.testLoginErgebnis = res
                    self.testLoginLaeuft = false
                }
            } catch {
                await MainActor.run {
                    self.testLoginErgebnis = (false, error.localizedDescription)
                    self.testLoginLaeuft = false
                }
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

    private var belegterBenutzer: String? {
        guard autoLoginAktiv, !benutzer.isEmpty,
              Schluesselbund.holePassword(fuer: benutzer) != nil else { return nil }
        return benutzer
    }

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
        if !erinnerungsListeId.isEmpty,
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