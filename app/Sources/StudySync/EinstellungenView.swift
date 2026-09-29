import ServiceManagement
import SwiftUI
import UniformTypeIdentifiers
import UserNotifications

/// Rückmeldung nach Config-Import/-Export (als Alert angezeigt).
private struct ConfigHinweis: Identifiable {
    let id = UUID()
    let text: String
    let fehler: Bool
}

/// Einstellungen-Fenster (erreichbar über „StudySync → Einstellungen…“ bzw. ⌘,).
struct EinstellungenView: View {
    private let engine = EngineClient(projectDir: EngineClient.defaultProjectDir)

    // Sofortige Hilfe beim Hovern
    @State private var aktiveHilfe: String? = nil

    // Allgemein & Sync
    @State private var downloadOrdnerUrl: URL = EngineClient(projectDir: EngineClient.defaultProjectDir).leseDownloadOrdner()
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

    // Anmeldungen & Abgabe
    @State private var ausgewaehlterReiter = 1
    @State private var getesteteQuelle: String?
    /// Aus der Registry geladen, nicht hart verdrahtet – sonst tauchte eine
    /// neu per Plugin ergänzte Quelle hier nicht auf.
    @State private var quellen: [QuellenEintrag] = Quellen.offline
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
        VStack(spacing: 0) {
            TabView(selection: $ausgewaehlterReiter) {
                allgemeinTab
                    .tabItem { Label("Allgemein", systemImage: "gearshape") }
                    .tag(1)
                benachrichtigungenTab
                    .tabItem { Label("Benachrichtigungen", systemImage: "bell") }
                    .tag(2)
                anmeldungenTab
                    .tabItem { Label("Anmeldungen", systemImage: "person.badge.key") }
                    .tag(3)
                wartungTab
                    .tabItem { Label("Wartung", systemImage: "wrench.and.screwdriver") }
                    .tag(4)
            }

            bottomHilfeLeiste
        }
        .frame(width: 520, height: 600)
        .onAppear {
            aktualisiereStil()
            ladeErinnerungsListen()
            downloadOrdnerUrl = engine.leseDownloadOrdner()
            // Registry frisch vom Backend holen (nur die Metadaten, schnell).
            Task { quellen = await engine.holeQuellen() }
            // Ein evtl. vorher gesetzter Reiter-Wunsch (Button im Hauptfenster)
            // wird hier verbraucht – auch wenn das Fenster gerade erst aufgeht.
            if let wunsch = AppEinstellungen.wunschReiter {
                ausgewaehlterReiter = wunsch
                AppEinstellungen.wunschReiter = nil
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .reiterOeffnen)) { mitteilung in
            guard let reiter = (mitteilung.object as? NSNumber)?.intValue else { return }
            ausgewaehlterReiter = reiter
        }
    }

    // MARK: - Sofortige Hilfe-Leiste am Fensterboden

    private var bottomHilfeLeiste: some View {
        VStack(spacing: 0) {
            Divider()
            HStack(alignment: .center, spacing: 10) {
                Image(systemName: aktiveHilfe != nil ? "info.circle.fill" : "cursorarrow.rays")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(aktiveHilfe != nil ? Color.blue : Color.secondary)

                Text(aktiveHilfe ?? "Bewege den Mauszeiger über eine Einstellung, um hier sofort eine Erklärung zu sehen.")
                    .font(.system(size: 11, weight: aktiveHilfe != nil ? .medium : .regular, design: .rounded))
                    .foregroundStyle(aktiveHilfe != nil ? Color.primary : Color.secondary)
                    .lineLimit(2)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
            .background(Color(NSColor.windowBackgroundColor))
        }
    }

    private func zeigeHilfe(fuer text: String, wenn hovered: Bool) {
        if hovered {
            withAnimation(.easeInOut(duration: 0.12)) {
                aktiveHilfe = text
            }
        } else if aktiveHilfe == text {
            withAnimation(.easeInOut(duration: 0.12)) {
                aktiveHilfe = nil
            }
        }
    }

    private func infoLabel(_ titel: String, hilfe: String) -> some View {
        HStack(spacing: 5) {
            Text(titel)
            Image(systemName: "info.circle")
                .font(.system(size: 10))
                .foregroundStyle(Color.secondary.opacity(0.6))
        }
        .help(hilfe)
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
                        .onHover { zeigeHilfe(fuer: "Im Finder öffnen: Zeigt den Ordner mit deinen synchronisierten Vorlesungen und Übungsblättern direkt im Finder an.", wenn: $0) }

                        Button("Ändern…") {
                            waehleDownloadOrdner()
                        }
                        .help("Wählt einen neuen Zielordner auf deinem Mac für alle synchronisierten Uni-Dateien aus.")
                        .onHover { zeigeHilfe(fuer: "Download-Ordner ändern: Wähle einen anderen Speicherort auf deinem Mac, in dem StudySync alle Kursdateien ablegen soll.", wenn: $0) }
                    }
                } label: {
                    VStack(alignment: .leading, spacing: 2) {
                        infoLabel("Download-Ordner", hilfe: "Der Basispfad auf deiner Festplatte, unter dem Vorlesungsfolien, Übungsblätter und Altklausuren abgelegt werden.")
                        Text(downloadOrdnerUrl.path)
                            .font(.system(size: 10, design: .monospaced))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                }
                .help("Der Basispfad auf deiner Festplatte, unter dem Vorlesungsfolien, Übungsblätter und Altklausuren abgelegt werden.")
                .onHover { zeigeHilfe(fuer: "Download-Ordner: Der Speicherort auf deiner Festplatte, in dem alle heruntergeladenen Skripte, Aufgaben und Altklausuren sortiert abgelegt werden.", wenn: $0) }
            } header: {
                Text("Speicherort")
            } footer: {
                Text("Hier speichert StudySync deine synchronisierten Vorlesungsfolien, Übungsblätter und Altklausuren.")
            }

            Section {
                Toggle(isOn: $benachrichtigungsTon) {
                    infoLabel("Ton bei Hinweisen abspielen", hilfe: "Spielt einen kurzen Systemton ab, wenn wichtige Benachrichtigungen oder Fristvorschläge eingehen.")
                }
                .onChange(of: benachrichtigungsTon) { _, neu in AppEinstellungen.benachrichtigungsTon = neu }
                .help("Spielt einen kurzen Systemton ab, wenn wichtige Benachrichtigungen oder Fristvorschläge eingehen.")
                .onHover { zeigeHilfe(fuer: "Hinweiston: Gibt einen dezenten Benachrichtigungston aus, wenn neue Übungsblätter entdeckt wurden oder ein Abgabetermin bevorsteht.", wenn: $0) }

                Toggle(isOn: $dropAndAskAktiv) {
                    infoLabel("Drop & Ask (Menüleisten-Icon)", hilfe: "Ermöglicht es, beliebige PDF-Dateien direkt auf das StudySync-Icon in der Menüleiste zu ziehen, um sie blitzschnell einem Fach zuzuordnen.")
                }
                .onChange(of: dropAndAskAktiv) { _, neu in
                    AppEinstellungen.dropAndAskAktiv = neu
                    NotificationCenter.default.post(name: .dropAndAskEinstellungGeaendert, object: nil)
                }
                .help("Ermöglicht es, beliebige PDF-Dateien direkt auf das StudySync-Icon in der Menüleiste zu ziehen, um sie blitzschnell einem Fach zuzuordnen.")
                .onHover { zeigeHilfe(fuer: "Drop & Ask: Ziehe eine PDF (z. B. eigene Notizen oder Aufgaben) einfach auf das Status-Icon oben in der macOS-Menüleiste, um sie sofort im richtigen Fachordner abzulegen.", wenn: $0) }

                Toggle(isOn: $timelineAnzeigen) {
                    infoLabel("Semester-Zeitstrahl in Fächern anzeigen", hilfe: "Blendet in den Fachdetails eine visuelle Zeitleiste des Semesters mit dem aktuellen Vorlesungsfortschritt und Meilensteinen ein.")
                }
                .onChange(of: timelineAnzeigen) { _, neu in
                    AppEinstellungen.timelineAnzeigen = neu
                    NotificationCenter.default.post(name: .timelineAnzeigenGeaendert, object: nil)
                }
                .help("Blendet in den Fachdetails eine visuelle Zeitleiste des Semesters mit dem aktuellen Vorlesungsfortschritt und Meilensteinen ein.")
                .onHover { zeigeHilfe(fuer: "Semester-Zeitstrahl: Zeigt dir in der Detailansicht jedes Fachs eine visuelle Wochen-Timeline an, sodass du immer siehst, in welcher Vorlesungswoche du dich gerade befindest.", wenn: $0) }

                LabeledContent {
                    HStack {
                        Slider(value: $seitenleistenBreite, in: 160...400, step: 8)
                            .frame(maxWidth: 180)
                            .onChange(of: seitenleistenBreite) { _, neu in
                                AppEinstellungen.seitenleistenBreite = neu
                                NotificationCenter.default.post(name: .seitenleistenBreiteGeaendert, object: nil)
                            }
                            .help("Schieberegler zur Anpassung der Standardbreite der Fächer-Seitenleiste.")
                            .onHover { zeigeHilfe(fuer: "Seitenleisten-Breite: Bestimmt, wie breit die Fächer-Auswahlspalte auf der linken Fensterseite standardmäßig geöffnet wird (160 bis 400 Pixel).", wenn: $0) }

                        Text("\(Int(seitenleistenBreite)) pt")
                            .monospacedDigit()
                            .frame(width: 44, alignment: .trailing)
                    }
                } label: {
                    infoLabel("Seitenleisten-Breite", hilfe: "Legt fest, mit welcher Breite (160–400 pt) die linke Fächerliste beim Öffnen des Hauptfensters startet.")
                }
                .help("Legt fest, mit welcher Breite (160–400 pt) die linke Fächerliste beim Öffnen des Hauptfensters startet.")
                .onHover { zeigeHilfe(fuer: "Seitenleisten-Breite: Bestimmt, wie breit die Fächer-Auswahlspalte auf der linken Fensterseite standardmäßig geöffnet wird (160 bis 400 Pixel).", wenn: $0) }
            } header: {
                Text("Synchronisation & Ansicht")
            }

            Section {
                Toggle(isOn: $dashboardSyncKarte) {
                    infoLabel("Karte „Letzter Sync“", hilfe: "Zeigt auf der Startseite an, wann der letzte erfolgreiche Abgleich für deine Fächer durchgeführt wurde.")
                }
                .onChange(of: dashboardSyncKarte) { _, neu in posteDashboardEinstellung(AppEinstellungen.dashboardSyncKarte = neu) }
                .help("Zeigt auf der Startseite an, wann der letzte erfolgreiche Abgleich für deine Fächer durchgeführt wurde.")
                .onHover { zeigeHilfe(fuer: "Karte „Letzter Sync“: Blendet auf dem Dashboard eine Kachel ein, die den Zeitstempel des letzten erfolgreichen Downloads anzeigt.", wenn: $0) }

                Toggle(isOn: $dashboardAutoSyncKarte) {
                    infoLabel("Karte „Nächster Auto-Sync“", hilfe: "Zeigt auf der Startseite den nächsten geplanten automatischen Synchronisations-Zeitpunkt an.")
                }
                .onChange(of: dashboardAutoSyncKarte) { _, neu in posteDashboardEinstellung(AppEinstellungen.dashboardAutoSyncKarte = neu) }
                .help("Zeigt auf der Startseite den nächsten geplanten automatischen Synchronisations-Zeitpunkt an.")
                .onHover { zeigeHilfe(fuer: "Karte „Nächster Auto-Sync“: Blendet eine Kachel ein, die dich über den nächsten automatischen Hintergrund-Lauf informiert.", wenn: $0) }

                Toggle(isOn: $dashboardStatistikKarte) {
                    infoLabel("Karte „Statistik“", hilfe: "Blendet auf der Startseite eine Übersicht über die Anzahl synchronisierter Fächer, Dokumente und Speicherplatz ein.")
                }
                .onChange(of: dashboardStatistikKarte) { _, neu in posteDashboardEinstellung(AppEinstellungen.dashboardStatistikKarte = neu) }
                .help("Blendet auf der Startseite eine Übersicht über die Anzahl synchronisierter Fächer, Dokumente und Speicherplatz ein.")
                .onHover { zeigeHilfe(fuer: "Karte „Statistik“: Zeigt aggregierte Zahlen wie synchronisierte Dateien, Fächeranzahl und den gesamten lokalen Speicherverbrauch.", wenn: $0) }

                Toggle(isOn: $dashboardAbgabenKarte) {
                    infoLabel("Karte „Nächste Abgabefristen“", hilfe: "Listet auf der Startseite die demnächst fälligen Übungsblätter über alle deine Fächer hinweg übersichtlich auf.")
                }
                .onChange(of: dashboardAbgabenKarte) { _, neu in posteDashboardEinstellung(AppEinstellungen.dashboardAbgabenKarte = neu) }
                .help("Listet auf der Startseite die demnächst fälligen Übungsblätter über alle deine Fächer hinweg übersichtlich auf.")
                .onHover { zeigeHilfe(fuer: "Karte „Nächste Abgabefristen“: Fasst alle anstehenden ILIAS-Übungsblätter mit Fälligkeitsdatum und Status auf einen Blick zusammen.", wenn: $0) }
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
                Toggle(isOn: $abgabenVorschlaege) {
                    infoLabel("Abgabetermine vorschlagen", hilfe: "Durchsucht heruntergeladene Übungsblätter nach Fristen und zeigt Benachrichtigungen mit Terminvorschlägen an.")
                }
                .onChange(of: abgabenVorschlaege) { _, neu in AppEinstellungen.abgabenVorschlaege = neu }
                .help("Durchsucht heruntergeladene Übungsblätter nach Fristen und zeigt Benachrichtigungen mit Terminvorschlägen an.")
                .onHover { zeigeHilfe(fuer: "Abgabetermine vorschlagen: Findet die App in einer neuen PDF ein Abgabedatum, schlägt sie dir per Benachrichtigung vor, den Termin mit einem Klick in deine Aufgabenliste zu übernehmen.", wenn: $0) }

                if abgabenVorschlaege {
                    Picker(selection: $abgabeVorwarnzeitTage) {
                        Text("1 Tag vorher (am Vortag)").tag(1)
                        Text("2 Tage vor Fristende").tag(2)
                        Text("3 Tage vor Fristende").tag(3)
                    } label: {
                        infoLabel("Vorwarnzeit für Erinnerungen", hilfe: "Gibt an, wie viele Tage vor Ablauf der Abgabefrist der Vorschlag bzw. die Erinnerung in deiner Aufgabenliste fällig sein soll.")
                    }
                    .onChange(of: abgabeVorwarnzeitTage) { _, neu in
                        AppEinstellungen.abgabeVorwarnzeitTage = neu
                    }
                    .help("Gibt an, wie viele Tage vor Ablauf der Abgabefrist der Vorschlag bzw. die Erinnerung in deiner Aufgabenliste fällig sein soll.")
                    .onHover { zeigeHilfe(fuer: "Vorwarnzeit: Wähle, wie viele Tage vor der eigentlichen Abgabefrist die Erinnerung in deiner Aufgabenliste erscheinen soll, damit du genug Puffer hast.", wenn: $0) }
                }

                Toggle(isOn: $benachrichtigeSyncAbgeschlossen) {
                    infoLabel("Sync fehlerfrei abgeschlossen", hilfe: "Informiert dich per macOS-Mitteilung, sobald ein manueller oder automatischer Synchronisationslauf erfolgreich beendet wurde.")
                }
                .onChange(of: benachrichtigeSyncAbgeschlossen) { _, neu in AppEinstellungen.benachrichtigeSyncAbgeschlossen = neu }
                .help("Informiert dich per macOS-Mitteilung, sobald ein manueller oder automatischer Synchronisationslauf erfolgreich beendet wurde.")
                .onHover { zeigeHilfe(fuer: "Sync abgeschlossen: Gibt dir eine kurze Erfolgsmeldung im macOS Notification Center, wenn alle Fächer fertig synchronisiert wurden.", wenn: $0) }

                Toggle(isOn: $benachrichtigeBlattAktualisiert) {
                    infoLabel("Blatt wurde aktualisiert (Silent Update)", hilfe: "Warnt dich sofort, wenn Dozenten eine Datei auf ILIAS ausgetauscht oder eine korrigierte Version eines Übungsblatts hochgeladen haben.")
                }
                .onChange(of: benachrichtigeBlattAktualisiert) { _, neu in AppEinstellungen.benachrichtigeBlattAktualisiert = neu }
                .help("Warnt dich sofort, wenn Dozenten eine Datei auf ILIAS ausgetauscht oder eine korrigierte Version eines Übungsblatts hochgeladen haben.")
                .onHover { zeigeHilfe(fuer: "Silent Updates: Warnt dich, wenn Dozenten ein Blatt nachträglich korrigiert oder still ersetzt haben, damit du nicht an veralteten Aufgaben rechnest.", wenn: $0) }
            } header: {
                Text("Benachrichtigungen")
            } footer: {
                Text("Kritische Meldungen wie „Sync fehlgeschlagen“ sind aus Sicherheitsgründen immer aktiv.")
            }

            Section {
                LabeledContent {
                    Text(hinweisStil)
                } label: {
                    infoLabel("Hinweisstil", hilfe: "Zeigt an, ob Benachrichtigungen von macOS als vorübergehende Banner oder dauerhafte Hinweise dargestellt werden.")
                }
                .help("Zeigt an, ob Benachrichtigungen von macOS als vorübergehende Banner oder dauerhafte Hinweise dargestellt werden.")
                .onHover { zeigeHilfe(fuer: "Hinweisstil: Zeigt an, ob macOS-Mitteilungen nach wenigen Sekunden automatisch verschwinden (Banner) oder stehen bleiben (Hinweise).", wenn: $0) }

                Button("Systemeinstellungen öffnen (Hinweisstil)") {
                    oeffneHinweisStilEinstellungen()
                }
                .help("Öffnet die macOS-Mitteilungseinstellungen für StudySync, wo du den Hinweisstil auf „Dauerhaft“ umstellen kannst.")
                .onHover { zeigeHilfe(fuer: "Hinweisstil in Systemeinstellungen: Öffnet die macOS-Einstellungen, um StudySync auf 'Dauerhaft' zu stellen, damit Frist-Vorschläge nicht übersehen werden.", wenn: $0) }
            } header: {
                Text("System-Hinweise")
            } footer: {
                Text("„Dauerhaft“ hält die Vorschläge stehen, bis du reagierst. Das lässt sich in den macOS-Systemeinstellungen umstellen.")
            }

            Section {
                Picker(selection: $erinnerungsListeId) {
                    Text("Standard (System wählt)").tag("")
                    ForEach(erinnerungsListen, id: \.id) { liste in
                        Text(liste.titel).tag(liste.id)
                    }
                } label: {
                    infoLabel("Erinnerungs-Liste", hilfe: "Wählt die Zielliste in der macOS-Erinnerungen-App aus, in der bestätigte Abgabetermine automatisch angelegt werden.")
                }
                .onChange(of: erinnerungsListeId) { _, neu in
                    AppEinstellungen.erinnerungenListeId = neu.isEmpty ? nil : neu
                }
                .help("Wählt die Zielliste in der macOS-Erinnerungen-App aus, in der bestätigte Abgabetermine automatisch angelegt werden.")
                .onHover { zeigeHilfe(fuer: "Erinnerungs-Liste: Wählt die Liste in Apples offizieller Erinnerungen-App aus (z. B. 'Uni Aufgaben'), in die Fristvorschläge eingetragen werden.", wenn: $0) }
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

    // MARK: - Tab 3: Anmeldungen & Abgabe

    /// Der Reiter ist eine Liste der Quellen, die eine Anmeldung brauchen.
    /// Welche das sind, entscheidet der Quellen-Registry-Nachweis aus
    /// `run.py quellen list --json`, nicht eine Liste hier im Swift-Code –
    /// sonst wäre eine neu hinzugefügte Quelle hier unsichtbar.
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
                     + "Fehlt eine Anmeldung, lädt die Quelle nur öffentliche Dateien – "
                     + "geschützte Altklausuren aus ILIAS brauchen zwingend den ILIAS-Login.")
            }

            Section {
                Toggle(isOn: $abgabeSicherheitsabfrage) {
                    infoLabel("Vor Abgabe immer Bestätigung anfordern", hilfe: "Öffnet vor jedem echten Upload auf ILIAS einen Bestätigungsdialog, um versehentliche Abgaben zu verhindern.")
                }
                .onChange(of: abgabeSicherheitsabfrage) { _, neu in
                    AppEinstellungen.abgabeSicherheitsabfrage = neu
                }
                .help("Öffnet vor jedem echten Upload auf ILIAS einen Bestätigungsdialog, um versehentliche Abgaben zu verhindern.")
                .onHover { zeigeHilfe(fuer: "Abgabe-Sicherheitsabfrage: Fragt vor jedem verbindlichen Upload auf ILIAS noch einmal nach, damit du nie aus Versehen eine falsche Datei abgibst.", wenn: $0) }

                Picker(selection: $abgabeCacheStunden) {
                    Text("Alle 12 Stunden (empfohlen)").tag(12)
                    Text("Alle 24 Stunden").tag(24)
                    Text("Bei jedem App-Start prüfen").tag(0)
                } label: {
                    infoLabel("Abgabe-Cache automatisch erneuern", hilfe: "Legt fest, nach welchem Zeitraum die Übungseinheiten frisch von ILIAS geladen werden, damit neue Semesterblätter automatisch erscheinen.")
                }
                .onChange(of: abgabeCacheStunden) { _, neu in
                    AppEinstellungen.abgabeCacheStunden = neu
                }
                .help("Legt fest, nach welchem Zeitraum die Übungseinheiten frisch von ILIAS geladen werden, damit neue Semesterblätter automatisch erscheinen.")
                .onHover { zeigeHilfe(fuer: "Abgabe-Cache Gültigkeit: Bestimmt, wie lange die Liste deiner Übungseinheiten zwischengespeichert wird, bevor StudySync automatisch frisch bei ILIAS nachschaut.", wenn: $0) }
            } header: {
                Text("Übungsblatt-Abgabe (ILIAS)")
            } footer: {
                Text("Die Sicherheitsabfrage schützt vor unabsichtlichem Absenden. Das Cache-Intervall stellt sicher, dass neue Semesterblätter automatisch erkannt werden.")
            }
        }
        .formStyle(.grouped)
    }

    /// Kopfzeile einer Quelle: Symbol, Name, Anmeldungsart und Status-Punkt.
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
            Image(systemName: AppEinstellungen.hatQuellenPasswort(quelle.quelle)
                  ? "checkmark.circle.fill" : "circle.dashed")
                .foregroundStyle(AppEinstellungen.hatQuellenPasswort(quelle.quelle) ? .green : .secondary)
                .font(.system(size: 12))
        }
    }

    private func beschreibungFuer(_ quelle: QuellenEintrag) -> String {
        switch quelle.auth {
        case "browser_login": return "Browser-Anmeldung (Shibboleth / myLogin)"
        case "form_login": return "Formular-Anmeldung"
        default: return "Keine Anmeldung nötig"
        }
    }

    /// Rückmeldung zum Speichern, je Quelle getrennt (sonst würde der Status
    /// einer Quelle wie der einer anderen aussehen).
    @ViewBuilder
    private func speicherStatus(_ quelle: QuellenEintrag) -> some View {
        if AppEinstellungen.hatQuellenPasswort(quelle.quelle) {
            HStack(spacing: 6) {
                Image(systemName: "checkmark.seal.fill")
                    .foregroundStyle(.green)
                Text("Passwort im Schlüsselbund gespeichert.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        } else {
            HStack(spacing: 6) {
                Image(systemName: "exclamationmark.circle")
                    .foregroundStyle(.orange)
                Text("Ohne Passwort werden nur öffentliche Dateien geladen.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }

    /// Eingabefelder einer Quelle. Der State liegt je Quelle, damit Passwörter
    /// nicht über Quellen hinweg gemischt werden und beim Tippen nichts das
    /// Feld einer anderen Quelle überschreibt.
    private func anmeldungFelder(_ quelle: QuellenEintrag) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            // Benutzername - LabeledContent für persistentes Label
            LabeledContent {
                TextField("z. B. mmustermann", text: bindeBenutzer(quelle))
                    .textFieldStyle(.roundedBorder)
                    .onSubmit { speichereZugangsdaten(quelle) }
            } label: {
                Text("Benutzername")
                    .font(.system(size: 12, weight: .medium, design: .rounded))
            }
            .help("Deine Benutzerkennung für \(quelle.label). Wird unverschlüsselt in UserDefaults gespeichert und dient nur dazu, den Schlüsselbund-Eintrag zu finden.")
            .onHover { zeigeHilfe(fuer: "Benutzername: Deine Kennung bei \(quelle.label). Sie wird unverschlüsselt gespeichert und dient nur dazu, den Schlüsselbund-Eintrag zu finden.", wenn: $0) }

            // Passwort - LabeledContent mit Status-Pill
            LabeledContent {
                SecureField("••••••••", text: bindePasswort(quelle))
                    .textFieldStyle(.roundedBorder)
                    .onSubmit { speichereZugangsdaten(quelle) }
            } label: {
                HStack(spacing: 6) {
                    Text("Passwort")
                        .font(.system(size: 12, weight: .medium, design: .rounded))
                    LiquidGlassPill(
                        text: AppEinstellungen.hatQuellenPasswort(quelle.quelle) ? "Gespeichert" : "Nicht gesetzt",
                        tint: AppEinstellungen.hatQuellenPasswort(quelle.quelle) ? .green : .orange,
                        aktiv: false
                    )
                }
            }
            .help("Dein Passwort für \(quelle.label). Wird NUR im macOS Schlüsselbund gespeichert (nie in UserDefaults/Dateien).")
            .onHover { zeigeHilfe(fuer: "Passwort: Wird von macOS im Schlüsselbund abgesichert und bei jedem Start nur an das Backend auf diesem Rechner gereicht.", wenn: $0) }

            // Hinweiszeile: unverschlüsselt vs. Schlüsselbund
            HStack(spacing: 8) {
                Image(systemName: "info.circle")
                    .font(.system(size: 10))
                    .foregroundStyle(.secondary)
                Text("Benutzername → unverschlüsselt (UserDefaults)  •  Passwort → Apple Schlüsselbund")
                    .font(.system(size: 10, design: .rounded))
                    .foregroundStyle(.secondary)
            }
            .padding(.leading, 4)

            // Aktionsleiste mit klarer Hierarchie
            HStack(spacing: 10) {
                Button("Passwort speichern") { speichereZugangsdaten(quelle) }
                    .disabled(benutzerFuer(quelle).isEmpty || passwortFuer(quelle).isEmpty)
                    .keyboardShortcut(.defaultAction)
                    .help("Speichert das Passwort verschlüsselt im Apple Schlüsselbund unter dem Konto „quellen.\(quelle.quelle)“.")

                if AppEinstellungen.hatQuellenPasswort(quelle.quelle) {
                    Button("Entfernen", role: .destructive) { entferneZugangsdaten(quelle) }
                        .help("Löscht das Passwort dieser Quelle aus dem Schlüsselbund. Andere Quellen bleiben unberührt.")
                }

                Spacer()

                Button {
                    starteLoginTest(quelle)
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
                .disabled(testLoginLaeuft)
                .help("Prüft live gegen \(quelle.label), ob Benutzername und Passwort stimmen.")
                .onHover { zeigeHilfe(fuer: "Verbindung testen: Meldet sich einmal wirklich bei \(quelle.label) an und verwirft die Daten danach wieder.", wenn: $0) }
            }
            .buttonStyle(.bordered)

            // Status-Anzeige
            speicherStatus(quelle)

            if let res = testLoginErgebnis, getesteteQuelle == quelle.quelle {
                HStack(spacing: 6) {
                    Image(systemName: res.erfolg ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                        .foregroundStyle(res.erfolg ? .green : .red)
                    Text(res.nachricht)
                        .font(.caption)
                        .foregroundStyle(res.erfolg ? .green : .red)
                }
            }
        }
        .padding(.top, 4)
    }

    // MARK: - Tab 4: Erweitert & Wartung

    private var wartungTab: some View {
        Form {
            Section {
                Toggle(isOn: $beimAnmeldenStarten) {
                    infoLabel("Beim Anmelden im Hintergrund starten", hilfe: "Startet StudySync beim Hochfahren oder Anmelden an deinem Mac automatisch lautlos im Hintergrund.")
                }
                .onChange(of: beimAnmeldenStarten) { _, neu in
                    AppEinstellungen.beimAnmeldenStarten = neu
                }
                .help("Startet StudySync beim Hochfahren oder Anmelden an deinem Mac automatisch lautlos im Hintergrund.")
                .onHover { zeigeHilfe(fuer: "Beim Anmelden starten: Registriert StudySync als macOS-Anmeldeobjekt, sodass die automatische Synchronisation sofort nach dem Hochfahren läuft.", wenn: $0) }

                if beimAnmeldenStarten && SMAppService.mainApp.status == .requiresApproval {
                    Button("Systemeinstellungen öffnen") {
                        AppEinstellungen.oeffneAnmeldeobjekteEinstellungen()
                    }
                    .help("Öffnet die macOS-Einstellungen unter „Anmeldeobjekte“, um StudySync für den Autostart zu berechtigen.")
                    .onHover { zeigeHilfe(fuer: "Anmeldeobjekte-Einstellungen: Öffnet die Systemeinstellungen, um den Autostart von StudySync in macOS freizuschalten.", wenn: $0) }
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
                    .onHover { zeigeHilfe(fuer: "Caches leeren: Bereinigt die temporäre session.json und den Abgabe-Cache. Nützlich, wenn sich ILIAS aufgehängt hat oder alte Daten anzeigt.", wenn: $0) }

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
                Button {
                    NotificationCenter.default.post(name: .tutorialOeffnen, object: nil)
                } label: {
                    Label("Einführung & Tutorial ansehen…", systemImage: "sparkles")
                }
                .help("Öffnet den Einrichtungsassistenten, der alle Kernfunktionen von StudySync vorstellt.")
                .onHover { zeigeHilfe(fuer: "Einführung & Tutorial: Öffnet den Einrichtungs-Assistenten mit Erklärungen zu allen Features von StudySync.", wenn: $0) }
            } header: {
                Text("Einführung")
            } footer: {
                Text("Möchtest du dir die Funktionen und Möglichkeiten von StudySync noch einmal in Ruhe ansehen?")
            }

            Section {
                HStack(spacing: 8) {
                    Button {
                        exportiereConfig()
                    } label: {
                        Label("Config exportieren", systemImage: "square.and.arrow.up")
                    }
                    .help("Exportiert deine aktuelle Kursliste, Ordnerregeln und Synchronisations-Einstellungen als ilias-config.json in deinen Downloads-Ordner.")
                    .onHover { zeigeHilfe(fuer: "Config exportieren: Sichert deine Fächerkonfiguration als Datei 'ilias-config.json' in deinen Downloads-Ordner, um ein Backup zu haben.", wenn: $0) }

                    Button {
                        importiereConfig()
                    } label: {
                        Label("Config importieren…", systemImage: "square.and.arrow.down")
                    }
                    .help("Importiert eine zuvor exportierte ilias-config.json, um deine Fächer und Einstellungen auf diesem oder einem anderen Mac wiederherzustellen.")
                    .onHover { zeigeHilfe(fuer: "Config importieren: Stellt deine Fächer, Ordnerstrukturen und Einstellungen aus einer zuvor gesicherten Datei wieder her.", wenn: $0) }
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
                .onHover { zeigeHilfe(fuer: "App beenden: Beendet alle Hintergrund-Dienste und schließt die App vollständig.", wenn: $0) }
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

    private func speichereZugangsdaten(_ quelle: QuellenEintrag) {
        let sauber = benutzerFuer(quelle)
        AppEinstellungen.setzeQuellenBenutzer(sauber, quelle: quelle.quelle)
        if Schluesselbund.speicherePasswort(passwortFuer(quelle), quelle: quelle.quelle, benutzer: sauber) {
            passwortZustand[quelle.quelle] = ""
            if getesteteQuelle == quelle.quelle { testLoginErgebnis = nil }
            NotificationCenter.default.post(name: .anmeldungGeaendert, object: nil)
        }
    }

    private func entferneZugangsdaten(_ quelle: QuellenEintrag) {
        Schluesselbund.loeschePasswort(quelle: quelle.quelle, benutzer: benutzerFuer(quelle))
        AppEinstellungen.setzeQuellenBenutzer("", quelle: quelle.quelle)
        passwortZustand[quelle.quelle] = ""
        if getesteteQuelle == quelle.quelle { testLoginErgebnis = nil }
        NotificationCenter.default.post(name: .anmeldungGeaendert, object: nil)
    }

    private func starteLoginTest(_ quelle: QuellenEintrag) {
        let b = benutzerFuer(quelle)
        let pw = !passwortFuer(quelle).isEmpty
            ? passwortFuer(quelle)
            : (Schluesselbund.holePasswort(fuer: quelle.quelle, benutzer: b) ?? "")
        guard !b.isEmpty, !pw.isEmpty else { return }

        testLoginLaeuft = true
        testLoginErgebnis = nil
        getesteteQuelle = quelle.quelle

        Task {
            // testeQuellenLogin wirft nicht: falsche Zugangsdaten kommen als
            // (ok: false, meldung) zurück, nicht als Fehler.
            let res = await engine.testeQuellenLogin(quelle: quelle.quelle, benutzer: b, passwort: pw)
            self.testLoginErgebnis = (res.ok, res.meldung)
            self.testLoginLaeuft = false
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

    /// Aktuell getippte Passwörter je Quelle (leer = nichts getippt). Nur hier im
    /// UI-State, nie in UserDefaults und nie im Klartext in config.json.
    @State private var passwortZustand: [String: String] = [:]

    private func bindeBenutzer(_ quelle: QuellenEintrag) -> Binding<String> {
        Binding(
            get: { AppEinstellungen.quellenBenutzer(quelle.quelle) },
            set: { neu in
                AppEinstellungen.setzeQuellenBenutzer(neu, quelle: quelle.quelle)
                if getesteteQuelle == quelle.quelle { testLoginErgebnis = nil }
            }
        )
    }

    private func bindePasswort(_ quelle: QuellenEintrag) -> Binding<String> {
        Binding(
            get: { passwortZustand[quelle.quelle] ?? "" },
            set: { passwortZustand[quelle.quelle] = $0 }
        )
    }

    private func benutzerFuer(_ quelle: QuellenEintrag) -> String {
        AppEinstellungen.quellenBenutzer(quelle.quelle).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func passwortFuer(_ quelle: QuellenEintrag) -> String {
        passwortZustand[quelle.quelle] ?? ""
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