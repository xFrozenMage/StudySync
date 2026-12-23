import Foundation
import SwiftUI
import UserNotifications
import Network
import Darwin
import CryptoKit

@MainActor
final class AppModel: ObservableObject {
    @Published var faecher: [Fach] = []
    @Published var kurse: [Kurs] = []
    @Published var errorMessage: String?
    /// Fehler, der eine Handlung anbietet – anders als `errorMessage`, das nur
    /// einen Knopf hat. Entsteht, wenn ein Befehl an einer fehlenden Anmeldung
    /// scheitert: der Rohfehler des Backends ist eine halbe Seite Text, die dem
    /// Nutzer nichts sagt, was er tun soll. Diese Meldung erklärt es in einem
    /// Satz und führt ihn mit einem Knopf zu den Anmeldungen.
    @Published var einstellungsDialog: EinstellungsDialog?
    @Published var syncRunning = false
    /// Fach, das gerade synchronisiert wird. `nil` bedeutet „alle Fächer“ oder
    /// „kein Sync“. Die Oberfläche hängt den Spinner daran, damit beim Wechsel
    /// auf ein anderes Fach nicht fälschlich „Synchronisiert …“ erscheint.
    @Published private(set) var syncingFachId: Int?
    /// Geschätzter Fortschritt des laufenden Syncs. `nil` beim ersten Sync
    /// eines Fachs (noch kein Vergleichslauf) und außerhalb eines Syncs.
    /// Die Insel macht daraus den sich füllenden Ring.
    @Published private(set) var syncFortschritt: SyncFortschritt?
    /// Zustand des laufenden bzw. zuletzt beendeten Syncs für die Insel.
    @Published private(set) var syncZustand: SyncZustand = .bereit
    /// Kurzlebige Zusammenfassung neuer/aktualisierter Dateien nach einem Sync.
    @Published private(set) var syncDateiMeldung: SyncDateiMeldung?
    @Published var kurseLaeuft = false
    /// Warum der letzte „Kurse aktualisieren"-Lauf gescheitert ist.
    ///
    /// Steht bewusst hier und nicht nur in `errorMessage`: Der Fehler entsteht
    /// in einem Sheet (Fach hinzufügen / Quelle anhängen), und ein Alert am
    /// Hauptfenster erscheint auf macOS erst, wenn das Sheet geschlossen ist.
    /// Für den Nutzer sah das bisher so aus, als wäre der Klick ins Leere
    /// gelaufen. Die Sheets zeigen diesen Text direkt unter der Kursliste.
    @Published var kursFehler: String?
    @Published var autoSyncInfo: String = "Automatischer Sync nicht geplant"
    /// Laufende Wartungsfenster der Quellen (aus `.wartung.json`), für das
    /// Hinweis-Banner auf der Übersicht.
    @Published private(set) var aktiveWartungen: [Wartungsfenster] = []
    @Published private(set) var letzterSyncFehlgeschlagen = AppStatistiken.letzterSyncFehlgeschlagen
    @Published var letzterSyncInfo: String = "Noch kein Sync beendet"
    /// Fächer, deren Zielordner auf der Platte (aktuell) leer ist.
    @Published var leereFaecher: Set<Int> = []
    /// Alle extrahierten Abgabefristen aller Fächer für die Dashboard-Karte.
    @Published var dashboardTermine: [DashboardTermin] = []
    /// True, wenn eine Fach-Vorlage (Regeln/Plan) in config.json gespeichert ist.
    @Published var vorlageVorhanden = false
    /// Verfügbare Quellen, aus dem Python-Backend gelesen (Fallback: eingebaut).
    @Published var quellen: [QuellenEintrag] = Quellen.offline
    /// Die Endungen nach Typ. `nil` = keine Liste; die Auswahl blendet sich dann
    /// aus, statt eine eigene zu führen (siehe `DateitypAntwort`).
    @Published var dateitypen: DateitypAntwort?

    let engine = EngineClient(projectDir: EngineClient.defaultProjectDir)

    private var autoTimer: Timer?
    private var autoLaeuft = false
    private var autoSyncBereitAb = Date.distantPast
    private var aufwachTask: Task<Void, Never>?
    private let syncWiederaufnahme = SyncWiederaufnahme()
    private var autoState: [String: String] = [:]
    /// Meldet, sobald macOS wieder eine Netzwerkverbindung hat. Ohne ihn würde
    /// nach einem WLAN-Abbruch erst der 30-s-Timer greifen – der Nutzer wartet
    /// also bis zu eine halbe Minute, obwohl der Sync längst möglich wäre.
    private let netzMonitor = NWPathMonitor()
    private let netzQueue = DispatchQueue(label: "de.studysync.netz")
    /// Letzter vom Monitor gemeldeter Zustand (true = Verbindung vorhanden).
    /// Startwert `true`: Beim Programmstart wird einmal normal geprüft.
    private var netzPfadErreichbar = true
    /// Wird beim Beenden gesetzt: Ein dann abgebrochener Sync ist kein
    /// Fehlschlag und darf keinen Backoff hinterlassen.
    private var beendeGerade = false
    /// Damit „kein Internet" den Log nicht alle 30 s flutet.
    private var netzWarnungZuletzt: Date?
    /// Dasselbe Rate-Limit für während einer Wartung übersprungene Fächer.
    private var wartungWarnungZuletzt: Date?
    /// Serialisiert alle runFach-Python-Prozesse: Jeder Aufruf lädt und
    /// schreibt die komplette config.json – parallele Prozesse würden sich
    /// sonst gegenseitig überschreiben (Lost Update, z.B. Plan vs. Regeln).
    private var runFachKette: Task<Void, Never>?

    private var ordnerWatchQueue = DispatchQueue(label: "de.studysync.ordnerwatch")
    private var watchDict: [URL: DispatchSourceFileSystemObject] = [:]
    /// Debounce für Ordner-Watch-Events: Ist eine Leer-Prüfung bereits geplant
    /// (gewartet auf den 0,4s-Delay), werden weitere Events im selben Fenster
    /// ignoriert – statt pro Event einen teuren rekursiven Scan auszulösen.
    private var leerPruefungGeplant = false
    /// Zeitpunkt der letzten Fehlerbenachrichtigung – fürs Rate-Limit im Auto-
    /// Sync (30s-Timer) inkl. manuellem Sync, um Banner-Spam zu vermeiden.
    private var letzteFehlerBenachrichtigung: Date?
    /// Letzte lesbare "[fehler]"-Zeile des laufenden Syncs (für die Menüleiste).
    /// Wird bei jedem Sync zurückgesetzt und bei Erfolg gelöscht.
    private var letzteFehlerZeile: String?
    /// Beim Sync neu geladene PDFs ("3 neue Dateien…") und still ersetzte
    /// Blätter – Grundlage für die kurze Zusammenfassung an der Notch.
    private var syncNeueDateien: [String] = []
    private var syncAktualisierteDateien: [String] = []
    private var dateiMeldungTask: Task<Void, Never>?
    /// Blendet einen Fehler nach kurzer Zeit wieder aus – anders als das rote
    /// X der Menüleiste bleibt er an der Notch nicht stehen.
    private var fehlerMeldungTask: Task<Void, Never>?
    /// Zähler und Schätzung des laufenden Syncs. `nil` außerhalb eines Syncs.
    /// Der Zähler läuft auch ohne Schätzung mit, damit der erste Sync eines
    /// Fachs seinen Vergleichslauf für den nächsten hinterlegt.
    private var syncLauf: SyncLaufSteuerung?

    /// Katalog- und Detailantworten eines Kurses, pro Sitzung.
    ///
    /// Schlüssel: `id-<KursID>|dateien=<ja|nein>` oder `name-<FachID>|dateien=…`.
    /// Das Abrufen der Dateilisten dauert je Kurs einige Sekunden (die KlaDaBa
    /// lässt zwischen zwei Detailseiten nur 0,4 s Abstand) – deshalb wird es
    /// nicht bei jedem Öffnen des Tabs wiederholt. Das `dateien` steckt im
    /// Schlüssel, weil Katalog und Detailliste verschiedene Antworten sind
    /// und einander nicht verdecken dürfen.
    private var altklausurenCache: [String: KlaDaBaAntwort] = [:]

    /// Zustand des Altklausuren-Tabs, pro Fach-ID.
    ///
    /// Liegt hier statt in der Ansicht, weil ein Tab-Wechsel die View neu
    /// aufbaut: mit `@State` wäre der geladene Katalog nach dem Zurückkommen
    /// weg und die Ansicht müsste erneut zur Fachschafts-Datenbank connecten.
    private var altklausurenZustaende: [Int: AltklausurenZustand] = [:]

    /// Rate-Limit für Auto-Login-Schlüsselbund-Zugriffe: Bei wiederholtem
    /// Scheitern (kaputter Eintrag) nicht bei jedem 30s-Timer erneut `security`
    /// aufrufen, sondern kurz pausieren und den Nutzer benachrichtigen.
    private var autoLoginFehlschlaege = 0
    private var autoLoginGesperrtBis: Date?
    private let autoLoginFehlerSchwelle = 3
    private let autoLoginSperre: TimeInterval = 15 * 60

    /// Exponentieller Backoff nach fehlgeschlagenem Auto-Sync pro Fach
    /// (1 min, 5 min, 15 min, 30 min, 1 h – Deckel). Der Plan-Slot selbst bleibt
    /// offen; der Backoff ist nur eine zusätzliche Bremse bei anhaltendem Ausfall.
    private let backoffStufen: [TimeInterval] = [60, 300, 900, 1800, 3600]
    private let backoffAlterMax: TimeInterval = 24 * 3600

    private let tage = [
        "sonntag", "montag", "dienstag", "mittwoch",
        "donnerstag", "freitag", "samstag",
    ]
    private let tageKurz = [
        "So", "Mo", "Di", "Mi", "Do", "Fr", "Sa",
    ]

    init() {
        AppStatistiken.starteZaehlung()
        Benachrichtigung.logPfad = engine.projectDir.appendingPathComponent(".abgaben_log.txt")
        reloadAll()
        ladeQuellen()
        ladeDateitypen()
        AppEinstellungen.stellSicherLoginItem()
        leseAutoState()
        ladeWartungen()
        startAutoTimer()
        starteNetzMonitor()
        aktualisiereAutoInfo()
        Benachrichtigung.actionHandler = { [weak self] response in
            Task { @MainActor in
                self?.verarbeiteAbgabenAktion(response)
            }
        }
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 4_000_000_000)
            self.vorschlageTermineFuerAlleFaecher()
        }
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 1_500_000_000)
            ErinnerungenStore.shared.voranmelden()
        }
        // Wer gerade neue Zugangsdaten eingegeben hat, erwartet, dass sie
        // verwendet werden. Ohne das bleibt die Auto-Login-Sperre nach drei
        // Fehlversuchen noch 15 Minuten stehen, und das im Dialog angelegte Fach
        // käme ohne Ermittlung daher – der Nutzer hielte sein Passwort für
        // falsch, obwohl es stimmt.
        NotificationCenter.default.addObserver(
            forName: .anmeldungGeaendert, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.autoLoginFehlschlaege = 0
                self?.autoLoginGesperrtBis = nil
            }
        }
    }

    /// Scannt beim Start alle Fächer und schlägt neue Abgabetermine per Benachrichtigung vor.
    private func vorschlageTermineFuerAlleFaecher() {
        let engine = self.engine
        let speicher = AbgabenSpeicher(projektDir: engine.projectDir)
        // Archivierte Fächer sollen keine neuen Fristen vorschlagen.
        let faecher = self.faecher.filter { !$0.archiviert }
        Benachrichtigung.logg("Start-Scan beginnt (Fächer: \(faecher.count))")
        Task.detached(priority: .utility) {
            var dashboard: [DashboardTermin] = []
            for (i, fach) in faecher.enumerated() {
                Benachrichtigung.logg("  Scan \(i): \(fach.name)")
                let fachOrdner = fachOrdnerFuer(fach, engine: engine)
                let termine = await TerminExtraktor.extrahiereUebungen(in: fachOrdner.appendingPathComponent(fach.ziel["uebung"] ?? "Uebungen"), fach: fach)
                Benachrichtigung.logg("  Scan \(i): \(termine.count) Termine")
                Self.stelleNeueVorschlaegeZu(fach: fach, termine: termine, speicher: speicher)
                dashboard += Self.dashboardTermine(fachName: fach.name, termine: termine)
                Benachrichtigung.logg("  Scan \(i): fertig")
            }
            Benachrichtigung.logg("Start-Scan Ende")
            let fertige = dashboard
            await MainActor.run { self.dashboardTermine = fertige }
        }
    }

    /// Reduziert die extrahierten Termine auf die fürs Dashboard relevanten Daten.
    nonisolated static func dashboardTermine(fachName: String, termine: [Abgabetermin]) -> [DashboardTermin] {
        termine.compactMap { termin in
            guard let datum = termin.datum else { return nil }
            return DashboardTermin(
                fachName: fachName,
                datum: datum,
                ganztags: termin.datumKomponenten?.hour == nil,
                titel: termin.titel,
                hinweis: termin.hinweis,
                quelle: termin.quelle
            )
        }
    }

    /// Anzeigetext der Abgabefrist für Erinnerungs-Titel – einheitlich für den
    /// automatischen und den bestätigten Weg: „02.11.2026, 14:00 Uhr“ bzw.
    /// „02.11.2026, ganztags“ (wenn das Blatt keine Uhrzeit nennt).
    nonisolated static func abgabeZeitText(_ termin: Abgabetermin) -> String {
        "\(termin.datumKurz), \(termin.zeitKurz.isEmpty ? "ganztags" : termin.zeitKurz + " Uhr")"
    }

    /// Benachrichtigt für jede noch nicht erledigte Abgabe genau einmal.
    /// (wird vom Start-Scan und nach jedem Sync aufgerufen)
    ///
    /// Mit „Erinnerungen automatisch anlegen“ (Standard) wird der Termin direkt
    /// in Apples Erinnerungen-App eingetragen – ohne Bestätigung über die
    /// Benachrichtigung. Die Benachrichtigung meldet dann nur noch das Ergebnis.
    nonisolated static func stelleNeueVorschlaegeZu(fach: Fach, termine: [Abgabetermin], speicher: AbgabenSpeicher) {
        let automatisch = AppEinstellungen.abgabenVorschlaege && AppEinstellungen.abgabeAutomatischErinnerung
        for termin in speicher.ausstehende(fachId: fach.id, termine: termine) {
            // Ohne Datum gibt es nichts einzutragen – dann bleibt es beim Vorschlag.
            if automatisch, termin.datum != nil {
                speicher.markiereBestaetigt(fachId: fach.id, quelle: termin.quelle)
                let fachName = fach.name
                let hinweis = abgabeZeitText(termin)
                let titel = termin.titel
                Task { @MainActor in
                    ErinnerungenStore.shared.bestaetige(
                        termin: termin,
                        fachName: fachName,
                        hinweisDatum: hinweis,
                        aktiviereApp: false
                    ) { gespeichert in
                        Benachrichtigung.senden(
                            titel: gespeichert
                                ? "Erinnerung angelegt: \(fachName)"
                                : "Erinnerung nicht angelegt: \(fachName)",
                            body: gespeichert
                                ? titel
                                : "\(titel)\nKein Zugriff auf Apple Erinnerungen – bitte in den Systemeinstellungen unter Datenschutz & Sicherheit → Erinnerungen erlauben."
                        )
                    }
                }
                continue
            }
            guard speicher.markiereVorgeschlagen(fachId: fach.id, quelle: termin.quelle) else { continue }
            Benachrichtigung.sendeAbgabenVorschlag(fach: fach, termin: termin)
        }
    }

    // MARK: - Abgabetermin-Aktionen (aus Notification)

    private func verarbeiteAbgabenAktion(_ response: UNNotificationResponse) {
        guard response.notification.request.content.categoryIdentifier == "ABGABEN" else { return }
        let info = response.notification.request.content.userInfo
        guard let fachId = info["fachId"] as? Int,
              let quelle = info["quelle"] as? String else { return }
        let speicher = AbgabenSpeicher(projektDir: engine.projectDir)
        switch response.actionIdentifier {
        case "HINZUFUEGEN":
            hinzufuegenReminder(fachId: fachId, quelle: quelle, speicher: speicher)
        case "BEARBEITEN":
            bearbeiteReminder(fachId: fachId, quelle: quelle)
        case "LOESCHEN":
            speicher.markiereVerworfen(fachId: fachId, quelle: quelle)
        case "VORSCHAU":
            guard let fach = faecher.first(where: { $0.id == fachId }) else { return }
            let datei = fachOrdner(fachId: fachId)
                .appendingPathComponent(fach.ziel["uebung"] ?? "Uebungen")
                .appendingPathComponent(quelle)
            VorschauFenster.shared.zeige(datei: datei)
        default:
            break
        }
    }

    /// Öffnet das "Neue Erinnerung"-Menü mit vorausgefülltem Titel und Fälligkeit,
    /// damit der Nutzer es vor dem Übernehmen prüfen/anpassen kann.
    private func bearbeiteReminder(fachId: Int, quelle: String) {
        guard let fach = faecher.first(where: { $0.id == fachId }) else { return }
        let uebungen = fachOrdner(fachId: fachId).appendingPathComponent(fach.ziel["uebung"] ?? "Uebungen")
        Task {
            // Nur das eine Blatt auswerten (nicht den ganzen Ordner erneut scannen).
            guard let termin = await TerminExtraktor.extrahiereUebungen(in: uebungen, fach: fach, nurDatei: quelle)
                .first else { return }
            let zugabe = "\(termin.datumKurz)\(termin.zeitKurz.isEmpty ? "" : " \(termin.zeitKurz)")"
            ErinnerungenStore.shared.oeffneNeueErinnerung(
                titel: "\(fach.name): \(termin.datumKurz), \(termin.zeitKurz.isEmpty ? "ganztags" : termin.zeitKurz + " Uhr")",
                datum: zugabe
            )
        }
    }

    /// Legt die Erinnerung an und öffnet die Erinnerungen-App (typisches Fenster).
    private func hinzufuegenReminder(fachId: Int, quelle: String, speicher: AbgabenSpeicher) {
        guard let fach = faecher.first(where: { $0.id == fachId }) else { return }
        let name = fach.name
        let uebungen = fachOrdner(fachId: fachId).appendingPathComponent(fach.ziel["uebung"] ?? "Uebungen")
        Task {
            // Nur das eine Blatt auswerten (nicht den ganzen Ordner erneut scannen).
            let termin = await TerminExtraktor.extrahiereUebungen(in: uebungen, fach: fach, nurDatei: quelle)
                .first
            if let termin {
                ErinnerungenStore.shared.bestaetige(
                    termin: termin,
                    fachName: name,
                    hinweisDatum: "\(termin.datumKurz), \(termin.zeitKurz.isEmpty ? "ganztags" : termin.zeitKurz + " Uhr")"
                )
            }
            speicher.markiereBestaetigt(fachId: fachId, quelle: quelle)
        }
    }

    private func fachOrdner(fachId: Int) -> URL {
        guard let fach = faecher.first(where: { $0.id == fachId }) else {
            if let cfg = try? engine.loadConfig() {
                return URL(fileURLWithPath: cfg.download_dir)
            }
            return engine.projectDir.appendingPathComponent("downloads")
        }
        return zielOrdner(for: fach)
    }

    // MARK: - Deployment / Rebuild

    func reloadAll() {
        do {
            let cfg = try engine.loadConfig()
            // Zustände zu Fächern, die es nicht mehr gibt, gehören entfernt:
            // sonst hält das Modell Kataloge und Verläufe entfernter Fächer
            // bis zum Programmende fest.
            let vorhandeneIDs = Set(cfg.fach.map(\.id))
            altklausurenZustaende = altklausurenZustaende.filter { vorhandeneIDs.contains($0.key) }
            faecher = cfg.fach
            kurse = cfg.kurse
            aktualisiereAutoInfo()
        } catch {
            // Beschädigte oder gerade (nicht-atomar) weggeschriebene config.json:
            // Keinesfalls die bestehende Fachliste leeren – das würde die 30s-
            // Timer-Logik (pruefeAutomatik) aushebeln und Fächer aus dem Watching
            // werfen. Die nächste erfolgreiche Ladung spielt die Konfiguration
            // von selbst wieder ein.
            //
            // Die Meldung nennt den Grund UND den nächsten Schritt. „Konnte nicht
            // gelesen werden“ allein lässt den Nutzer raten – und er kann es
            // nicht reparieren, ohne zu wissen, welche Datei gemeint ist.
            let pfad = engine.configUrl.path
            let grund: String
            if case EngineError.configBeschädigt(let was, let ursache) = error {
                // Der technische Grund gehört in die Meldung: „kein gültiges
                // JSON" allein kann ein Read-Fehler im falschen Augenblick sein
                // und nicht eine kaputte Datei. Ohne ihn läge der Unterschied
                // zwischen „warten“ und „Datei retten“ beim Raten.
                grund = was + (ursache.map { "\n\($0)" } ?? "")
            } else {
                grund = error.localizedDescription
            }
            // Die Sicherung, die der Schreibvorgang anlegt – sie ist das, was
            // die alte Meldung versprach, ohne dass es sie gab.
            let sicherung = engine.configUrl
                .deletingPathExtension().appendingPathExtension("json.bak").path
            errorMessage = """
            \(grund)

            Betroffen: \(pfad)

            StudySync startet trotzdem weiter – deine heruntergeladenen Dateien \
            sind nicht betroffen, nur die Liste der Fächer ist gerade nicht lesbar.

            • Meistens ist das nicht die Datei, sondern ein Schreibvorgang, der \
            genau jetzt lief: kurz warten und neu starten, dann ist sie wieder da.
            • Wirklich unlesbar: neben der Datei liegt \(sicherung) – die \
            Fassung von eben. Einziges manuelles Eingreifen: die Sicherung über \
            die Datei zurückkopieren.
            • Fehlt die Datei ganz: Fächer über „Fach hinzufügen“ neu anlegen.
            """
        }
        aktualisiereVorlageFlag()
        erneuereOrdnerWatching()
        aktualisiereLeereFaecher()
    }

    /// Holt die Quellen-Liste aus dem Backend (ein run.py-Aufruf, ~50 ms).
    ///
    /// Kommt sie nicht an (Python fehlt, Projektordner falsch), bleibt der
    /// eingebaute Stand – der Add-Dialog ist also nie leer.
    func ladeQuellen() {
        Task { @MainActor in
            quellen = await engine.holeQuellen()
        }
    }

    /// Holt beim Start die Dateitypen und die ermittelten Endungen.
    func ladeDateitypen() {
        Task { @MainActor in
            dateitypen = await engine.holeDateitypen()
            await ladeEndungen()
        }
    }

    // MARK: - Ermittelte Endungen

    /// Der Stand je Quellen-Bindung, aus dem Cache des Backends.
    ///
    /// Geladen wird beim Start und nach jedem Sync. Der Aufruf liest nur den
    /// Cache (`run.py endungen --json` ohne Fach-Angabe ermittelt nichts neu),
    /// kostet also kaum mehr als ein Dateilesen. Neu ermittelt wird nur auf
    /// ausdrücklichen Wunsch – `ermittleEndungenNeu`.
    @Published private(set) var endungen: [String: EndungsEintrag] = [:]

    /// Läuft gerade eine Ermittlung? Für den Knopf im Datei-Regeln-Fenster.
    @Published private(set) var ermitteltGerade: Set<String> = []

    /// Fächer, für die gerade ohne Klick ermittelt wird: das Anlegen und der
    /// erste Sync. Beide füllen den Endungen-Cache, beide sieht der Nutzer
    /// nicht am Knopf – ohne diesen zweiten Satz zeigte „Neu ermitteln" einen
    /// aktiven Knopf, während ILIAS gerade befragt wird. Ein Klick darauf wäre
    /// eine zweite Sitzung für genau dieselbe Frage.
    @Published private(set) var ermittlungLaeuft: Set<String> = []

    /// Muss die Oberfläche für dieses Fach gerade ein Zahnrad zeigen?
    func ermittelt(fach: Fach, bindung: QuellenBindung) -> Bool {
        ermitteltGerade.contains("\(fach.id)#\(bindung.kennung)")
            || ermittlungLaeuft.contains("\(fach.id)")
    }

    /// Sperrt den Knopf für ein Fach und gibt die Sperre wieder frei – auch
    /// dann, wenn die Arbeit mit einem Fehler endet.
    func mitErmittlungssperre<T>(_ fachId: String,
                                 _ arbeit: () async throws -> T) async rethrows -> T {
        ermittlungLaeuft.insert(fachId)
        defer { ermittlungLaeuft.remove(fachId) }
        return try await arbeit()
    }

    /// Der Cache-Stand für eine Bindung, oder nil, wenn nichts ermittelt wurde.
    func endungsEintrag(fach: Fach, bindung: QuellenBindung) -> EndungsEintrag? {
        endungen["\(fach.id)#\(bindung.kennung)"]
    }

    func ladeEndungen() async {
        let geladen = await engine.holeEndungen()
        endungen = Dictionary(uniqueKeysWithValues: geladen.map { ($0.id, $0) })
    }

    /// Ermittelt die Endungen einer Bindung frisch und übernimmt das Ergebnis.
    ///
    /// Der alte Stand bleibt sichtbar, solange nichts Neues da ist – ein
    /// fehlgeschlagener Klick auf „Neu ermitteln" soll die Liste nicht
    /// verschwinden lassen. Der Fehler steht im Eintrag und wird im Fenster
    /// als Hinweis angezeigt.
    func ermittleEndungenNeu(fach: Fach, bindung: QuellenBindung) async {
        let schluessel = "\(fach.id)#\(bindung.kennung)"
        guard !ermitteltGerade.contains(schluessel) else { return }
        ermitteltGerade.insert(schluessel)
        defer { ermitteltGerade.remove(schluessel) }

        let neu = await engine.ermittleEndungenNeu(
            fachId: fach.id, bindung: bindung.kennung,
            zugangsdaten: stdinZugangsdaten())
        guard !neu.isEmpty else {
            // Nichts bekommen – vorhandene Werte stehen lassen und die
            // Ursache aus dem Cache holen, sie enthält den Fehlertext.
            Benachrichtigung.logg("ermittleEndungenNeu fach=\(fach.id) bindung=\(bindung.kennung)"
                                  + " quelle=\(bindung.quelle): leere Antwort")
            let alt = endungen[schluessel]
            endungen[schluessel] = EndungsEintrag(
                id: schluessel, fach: fach.name, fachId: fach.id,
                quelle: bindung.quelle, bindung: bindung.kennung,
                endungen: alt?.endungen, typen: alt?.typen ?? [],
                geprueft: alt?.geprueft ?? 0,
                fehler: "Der Aufruf ist fehlgeschlagen oder es kam nichts zurück.",
                veraltet: true, unterstuetzt: true)
            return
        }
        for eintrag in neu {
            endungen[eintrag.id] = eintrag
        }
    }

    /// Kann der Klick überhaupt etwas ermitteln? Steht in `QuellenEintrag`, weil
    /// ein Plugin den Haken auch gar nicht haben kann.
    func kannEndungenErmitteln(fach: Fach, bindung: QuellenBindung) -> Bool {
        quelle(fur: bindung.quelle)?.endungenErmitteln ?? false
    }

    // MARK: - Quellen-Bindungen eines Faches

    /// Setzt Endungs-Auswahl und Stichwort-Ausschluss einer Bindung.
    ///
    /// `endungen: nil` heißt „keine Auswahl" und wird als `--standard`
    /// gesendet, nicht als leere Liste: eine leere Liste bedeutet im Backend
    /// „keine Dateien", das wäre ein stiller Datenverlust.
    func setzeDateiregeln(fach: Fach, bindung: QuellenBindung,
                          endungen: [String]?, stichworte: [String],
                          includeStichworte: Bool? = nil) {
        var args = ["fach", "set-dateiregeln", "--id", "\(fach.id)",
                    "--bindung", bindung.kennung]
        if let endungen {
            args += ["--endungen", endungen.joined(separator: ",")]
        } else {
            args += ["--standard"]
        }
        args += ["--ausschluss-stichworte", stichworte.joined(separator: ",")]
        if let includeStichworte {
            args.append(includeStichworte ? "--include-stichworte" : "--no-include-stichworte")
        }
        runFach(args)
    }

    /// Hängt eine weitere Quelle an ein Fach an.
    ///
    /// Kurs-ID und Link gehen beide mit, wenn sie vorliegen: `_quelle_und_kurs`
    /// prüft im Backend, ob die Quelle den Link überhaupt annimmt – die App
    /// muss diese Prüfung nicht nachbauen.
    func haengeQuelleAn(fach: Fach, quelle: QuellenEintrag, kursId: Int?, link: String?) {
        var args = ["fach", "quelle-hinzu", "--id", "\(fach.id)", "--quelle", quelle.quelle]
        if let kursId { args += ["--kurs-id", "\(kursId)"] }
        if let link { args += ["--link", link] }
        runFach(args)
    }

    /// Nimmt eine Bindung vom Fach. Die letzte Quelle bleibt stehen – ein Fach
    /// ohne Quelle kann nicht syncen.
    func entferneBindung(fach: Fach, bindung: QuellenBindung) {
        runFach(["fach", "quelle-weg", "--id", "\(fach.id)",
                 "--bindung", bindung.kennung])
    }

    /// Schreibt die Reihenfolge der Bindungen zurück.
    /// Schreibt die Reihenfolge der Bindungen zurück.
    ///
    /// Die Kennungen gehen als ganze Liste raus, nicht als „tausche 0 und 1":
    /// das Backend prüft damit, dass keine Quelle verschwindet – ein
    /// verschwundener Download fällt erst Wochen später auf.
    func ordneQuellen(fach: Fach, in reihenfolge: [QuellenBindung]) {
        guard !reihenfolge.isEmpty else { return }
        runFach(["fach", "quellen-ordnen", "--id", "\(fach.id)",
                 "--reihenfolge", reihenfolge.map(\.kennung).joined(separator: ",")])
    }

    /// Quelle eines Fachs aus der Registry – nil, wenn das Plugin entfernt wurde.
    func quelle(fuer fach: Fach) -> QuellenEintrag? {
        guard let kennung = fach.quelle else { return nil }
        return Quellen.eintrag(kennung, in: quellen)
    }

    /// Dasselbe für eine Quellen-Kennung – der Weg, den die Bindungen brauchen:
    /// `fach.quelle` ist bei mehreren Quellen nur noch der erste Eintrag.
    func quelle(fur kennung: String) -> QuellenEintrag? {
        Quellen.eintrag(kennung, in: quellen)
    }

    /// Quellen, die eine Anmeldung brauchen, von denen der Nutzer mindestens ein
    /// Fach hat und für die noch kein Passwort im Schlüsselbund liegt.
    ///
    /// Bewusst gefiltert: wer nur Nextcloud- oder Website-Fächer hat, sieht diese
    /// Liste leer und wird nicht unnötig zu einer Anmeldung gedrängt. Quellen
    /// mit Plugin-Fehler tauchen nicht auf – zu denen gibt es nichts einzurichten.
    ///
    /// Die Karte im Dashboard hängt an der Notification `.anmeldungGeaendert`,
    /// nicht an einem Zähler hier: Die Anmeldung kann in drei Fenstern geändert
    /// werden – im Add-Dialog, im Quellen-Sheet und in den Einstellungen – und
    /// keines davon ist dieses Objekt.
    var quellenOhneAnmeldung: [QuellenEintrag] {
        // ALLE Bindungen zählen, nicht nur `fach.quelle`: Ein Fach kann mehrere
        // Quellen haben, und `fach.quelle` ist dann nur der erste Eintrag. Sonst
        // bliebe z. B. ein ILIAS-Zugang unentdeckt, wenn er als zweite Quelle
        // gebunden ist.
        var genutzt = Set<String>()
        for fach in faecher where !fach.archiviert {
            for bindung in fach.bindungen {
                genutzt.insert(bindung.quelle)
            }
        }
        return quellen.filter {
            $0.brauchtAnmeldung
                && $0.fehler == nil
                && genutzt.contains($0.quelle)
                && !AnmeldeSpeicher.shared.hatAnmeldung($0.quelle)
        }
    }

    /// Der erste fehlende Anmelde-Eintrag, den dieses Fach braucht – oder nil.
    func fehlendeAnmeldung(fuer fach: Fach) -> QuellenEintrag? {
        let kennungen = Set(fach.bindungen.map(\.quelle))
        return quellenOhneAnmeldung.first { kennungen.contains($0.quelle) }
    }

    /// True, wenn dieses Fach ohne hinterlegte Anmeldung gar nichts laden kann:
    /// **alle** seine Bindungen brauchen eine Anmeldung, und für keine liegt
    /// ein Passwort vor. Nur dann lohnt sich der Auto-Sync-Versuch nicht.
    ///
    /// Ein Fach, das zusätzlich eine öffentliche Quelle (z. B. Website) bindet,
    /// bleibt ausdrücklich syncbar – dort kommt ja weiterhin etwas an.
    private func fachBrauchtFehlendeAnmeldung(_ fach: Fach) -> Bool {
        let bindungen = fach.bindungen
        guard !bindungen.isEmpty else { return false }
        return bindungen.allSatisfy { bindung in
            guard let q = quelle(fur: bindung.quelle) else { return false }
            if !q.brauchtAnmeldung { return false }
            return !AnmeldeSpeicher.shared.hatAnmeldung(q.quelle)
        }
    }

    /// Öffnet die Einstellungen direkt auf dem Reiter „Anmeldungen“.
    func zeigeAnmeldungen() {
        if !EinstellungenOeffnen.oeffnen(reiter: .anmeldungen) {
            // Nicht schweigend schlucken: sonst denkt der Nutzer, der Knopf
            // wäre kaputt, und probiert ihn nie wieder.
            errorMessage = "Das Einstellungsfenster ließ sich nicht öffnen. "
                + "Du erreichst die Anmeldungen auch über StudySync → "
                + "Einstellungen… (⌘,) und dort im Reiter „Anmeldungen“."
        }
    }

    /// Liest direkt aus config.json, ob eine Vorlage existiert (das typisierte
    /// Konfig-Modell kennt das Feld nicht).
    private func aktualisiereVorlageFlag() {
        guard let data = try? Data(contentsOf: engine.configUrl),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            vorlageVorhanden = false
            return
        }
        vorlageVorhanden = obj["vorlage"] is [String: Any]
    }

    // MARK: - Ordner-Watching (Zielordner der Fächer)

    /// Zielordner eines Fachs (eigener `pfad` ODER downloads/<Fachname>).
    private func zielOrdner(for fach: Fach) -> URL {
        zielOrdnerDatei(fach, engine: engine)
    }

    /// Watcher annullieren und neu auf die Zielordner ALLER aktuellen Fächer setzen.
    private func erneuereOrdnerWatching() {
        for (_, source) in watchDict {
            source.cancel()
        }
        watchDict.removeAll()

        var ziele = Set<URL>()
        let fm = FileManager.default
        // Konfiguration EINMAL laden (statt in jeder Schleifeniteration).
        let downloadDir = (try? engine.loadConfig())?.download_dir
        let stdDownloadUrl = downloadDir.map { URL(fileURLWithPath: $0) }
        for fach in faecher {
            let url = zielOrdner(for: fach)
            ziele.insert(url)
            // Auch den Standard-Download-Ordner beobachten, damit neue/leere
            // Unterordner erkannt werden.
            if let stdDownloadUrl {
                ziele.insert(stdDownloadUrl)
            }
            // Unterordner zusätzlich watchen, sonst lösen Änderungen darin
            // (z.B. Folien/) keinen Event auf dem übergeordneten Ordner aus.
            if let under = try? fm.contentsOfDirectory(at: url, includingPropertiesForKeys: nil,
                                                        options: [.skipsHiddenFiles]) {
                for u in under where u.hasDirectoryPath {
                    ziele.insert(u)
                }
            }
        }
        // Eigene (pfad)-Zielordner, die es noch nicht gibt, werden beim nächsten
        // Sync angelegt – dort watchen wir nur, falls schon existent (open() ok).

        for url in ziele {
            let fd = open(url.path, O_EVTONLY)
            if fd < 0 { continue }
            let source = DispatchSource.makeFileSystemObjectSource(
                fileDescriptor: fd, eventMask: [.write, .delete, .rename, .extend],
                queue: ordnerWatchQueue
            )
            source.setEventHandler { [weak self] in
                // Debounce: Nicht pro Event sofort scannen, sondern erst nach
                // kurzer Beruhigung (siehe planeLeereFaecherPruefung).
                DispatchQueue.main.async { self?.planeLeereFaecherPruefung() }
            }
            source.setCancelHandler {
                close(fd)
            }
            source.resume()
            watchDict[url] = source
        }
    }

    /// True, wenn der Ordner (rekursiv) keine echte, fertige Datei enthält
    /// (ignoriert versteckte Dateien und .part-Tempdateien). Ein leerer
    /// Unterordner wie `Folien/` ohne PDFs macht das Fach damit NICHT "voll".
    private func istOrdnerLeer(_ url: URL) -> Bool {
        istOrdnerLeerDatei(url)
    }

    /// Optional-Ausführer der Leer-Prüfung mit Debounce: Das erste Ordner-Event
    /// plant eine Prüfung nach 0,4 s; weitere Events im selben Fenster laufen
    /// in den Guard (leerPruefungGeplant) und lösen keinen zusätzlichen Scan aus.
    private func planeLeereFaecherPruefung() {
        guard !leerPruefungGeplant else { return }
        leerPruefungGeplant = true
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 400_000_000)
            leerPruefungGeplant = false
            aktualisiereLeereFaecher()
        }
    }

    /// Bestimmt (auf Hintergrund-Thread) neu, welche Fächer einen leeren
    /// Zielordner haben – der rekursive Scan ist teuer und darf den Main-Thread
    /// nicht blockieren; nur das Ergebnis wird auf den Main-Thread gehoben.
    private func aktualisiereLeereFaecher() {
        let engine = engine
        let faecher = self.faecher
        Task.detached(priority: .utility) {
            let leer = berechneLeereFaecher(faecher: faecher, engine: engine)
            await MainActor.run {
                self.leereFaecher = leer
            }
        }
    }

    func addFach(_ fach: Fach, name id: Int) {
        Task {
            do {
                try await engine.runAsync(["fach", "add", "--id", "\(id)", "--name", fach.name]) { _ in }
                reloadAll()
            } catch {
                errorMessage = error.localizedDescription
            }
        }
    }

    /// Legt ein Fach über die Quellen-Registry an.
    ///
    /// Nur noch dieser eine Aufruf: Name, Link und Zusatzfelder kommen aus dem
    /// Formular, das die Quelle selbst beschrieben hat. Eine neue Quelle
    /// braucht hier keine Änderung mehr.
    /// - Parameter kursId: bei Quellen mit Kursliste die echte Kurs-ID. Nötig,
    ///   sobald der Name frei wählbar ist: run.py löst `--kurs` sonst über den
    ///   Namen auf, und der ist jetzt einer, den ILIAS nie gesehen hat.
    /// - Parameter pfad: eigener Zielordner, direkt beim Anlegen. Leer bedeutet
    ///   „Standard“ und wird gar nicht erst mitgeschickt – sonst würde der
    ///   Standardpfad als gespeicherte Ausnahme dastehen.
    func addFach(quelle: QuellenEintrag, name: String, link: String?,
                 felder: [String: String] = [:], kursId: Int? = nil, pfad: String? = nil,
                 fertig: (() -> Void)? = nil) {
        Task {
            // Vor dem `do`, damit der `catch` die Sperre wieder freigeben kann:
            // Sonst drehte das Zahnrad endlos weiter, wenn das Anlegen scheitert.
            let sperre = quelle.hatKursliste ? kursId.map(String.init) : nil
            do {
                var args = ["fach", "add", "--quelle", quelle.quelle, "--name", name]
                if let link, !link.isEmpty {
                    args += ["--link", link]
                }
                if quelle.hatKursliste {
                    args += ["--kurs", kursId.map(String.init) ?? name]
                }
                for (schluessel, wert) in felder.sorted(by: { $0.key < $1.key })
                where !wert.isEmpty {
                    args += ["--feld", "\(schluessel)=\(wert)"]
                }
                if let pfad, !pfad.isEmpty {
                    args += ["--pfad", pfad]
                }
                // `runFach` hängt an `fach add` das `--no-browser` und – bei
                // vorhandenen Zugangsdaten – das `--auto-login` an. Dieser Weg
                // ging direkt an die Engine und bekam beides nicht: eine Quelle
                // mit Anmeldung stand damit grundlos als "nicht ermittelt" da,
                // weil die Ermittlung beim Anlegen/Login scheitern durfte.
                // Beides ist hier Pflicht, sonst entsteht genau die Lücke, die
                // der Klick auf "Neu ermitteln" flicken muss.
                args += ["--no-browser"]
                if quelle.brauchtAnmeldung && hatPasswortFuer(quelle.quelle) {
                    args += ["--auto-login"]
                }
                let zugangsdaten: String? = quelle.brauchtAnmeldung
                    && hatPasswortFuer(quelle.quelle)
                    ? stdinZugangsdaten() : nil
                // Die Ausgabe nicht wegwerfen: `fach add` meldet eine misslungene
                // Ermittlung nur als eine Zeile auf stdout. Ohne sie zu lesen,
                // bleibt ein Fehler beim Anlegen völlig stumm – so ist der
                // TypeError in `_ermittle_bindungen` lange unentdeckt geblieben.
                //
                // Die Sperre um den ganzen Aufruf: `fach add` ermittelt die
                // Endungen im selben Lauf, und das dauert bei ILIAS gut eine
                // Minute. Ohne sie zeigte „Neu ermitteln" in diesem Fenster
                // einen aktiven Knopf, während genau diese Frage schon läuft –
                // ein Klick wäre eine zweite ILIAS-Sitzung für dieselbe Antwort.
                //
                // Die Fach-ID kennt nur der Kurs-Pfad: `run.py` bildet sie bei
                // `--keine-endungen`: Das Anlegen schreibt nur config.json und
                // ist damit in unter einer Sekunde durch. Vorher hat `fach add`
                // die Endungen im selben Lauf ermittelt, und das dauert bei
                // ILIAS gut eine Minute – `reloadAll()` kam erst danach. Das
                // neue Fach war damit bis zu einer Minute lang nirgends zu
                // sehen, und wer in dieser Zeit noch einmal klickt oder das
                // Fenster für geschlossen hält, glaubt, es sei nicht angelegt
                // worden. Die Ermittlung läuft jetzt als eigener Schritt weiter
                // (unten), sichtbar am Zahnrad.
                args += ["--keine-endungen"]
                if let sperre { ermittlungLaeuft.insert(sperre) }
                let ausgabe = try await engine.runAsyncSammleAusgabe(
                    args, stdinText: zugangsdaten)
                for zeile in ausgabe.split(separator: "\n") {
                    Benachrichtigung.logg("fach add: \(zeile)")
                }
                // Sofort: das Fach ist jetzt in config.json und gehört in die
                // Seitenleiste, ohne auf die Ermittlung zu warten.
                reloadAll()
                // Erst danach: `fertig` sucht das neue Fach in der Liste, und
                // die ist ohne reloadAll noch leer.
                fertig?()
                guard let sperre else { return }
                // Die Endungen der neuen Bindung ermitteln. Läuft absichtlich
                // hinter dem Anlegen: der Nutzer sieht das Fach sofort, und das
                // Zahnrad zeigt, dass noch nicht alle Dateiendungen bekannt sind.
                await ermittleEndungenNachAnlegen(
                    fachId: sperre, quelle: quelle,
                    zugangsdaten: zugangsdaten)
            } catch {
                // Auch im Fehlerfall die Sperre freigeben, sonst dreht das
                // Zahnrad endlos.
                if let sperre { ermittlungLaeuft.remove(sperre) }
                errorMessage = error.localizedDescription
            }
        }
    }

    /// Ermittelt die Endungen einer gerade angelegten Bindung.
    ///
    /// Läuft nach `reloadAll`, damit das Fach schon sichtbar ist, und hält die
    /// Sperre aus `addFach` – die wird hier freigegeben, sobald ILIAS
    /// geantwortet hat. Läuft das Ganze in einem eigenen Task, wartet der
    /// aufrufende Dialog nicht darauf.
    private func ermittleEndungenNachAnlegen(fachId: String,
                                             quelle: QuellenEintrag,
                                             zugangsdaten: String?) async {
        defer { ermittlungLaeuft.remove(fachId) }
        guard let id = Int(fachId) else { return }
        let neu = await engine.ermittleEndungenNeu(
            fachId: id, bindung: "0", zugangsdaten: zugangsdaten)
        Benachrichtigung.logg("ermittleEndungenNachAnlegen fach=\(fachId)"
                              + " -> \(neu.count) Eintrag/Einträge")
        await ladeEndungen()
    }

    /// Legt ein Fach ins Archiv oder holt es zurück. Der Eintrag und der Ordner
    /// bleiben bestehen; nur Sync und Fristen-Scan lassen es aus.
    func setzeArchiviert(_ fach: Fach, _ archiviert: Bool) {
        runFach(["fach", archiviert ? "archivieren" : "entarchivieren", "--id", "\(fach.id)"])
    }

    /// Nur aktive Fächer – für Auto-Sync, Fristen-Scan, Menüs und Insel.
    var aktiveFaecher: [Fach] {
        faecher.filter { !$0.archiviert }
    }

    /// Benennt ein Fach um. Der Name ist zugleich Ordnername, deshalb wandert
    /// der Download-Ordner im Backend mit (siehe `run.py fach umbenennen`).
    /// `id` ist stabil, Regeln und Quellen bleiben erhalten.
    func benenneFachUm(id: Int, neuerName: String) {
        let name = neuerName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return }
        runFach(["fach", "umbenennen", "--id", "\(id)", "--neuer-name", name])
    }

    /// Was das Backend an StudySync-Dateien im Fachordner nachweisen kann.
    ///
    /// Die Liste kommt aus dem Hash-Cache des Backends, nicht aus einer
    /// Namensheuristik: `Folien/` ist ein StudySync-Ordner, kann aber eine Datei
    /// des Nutzers enthalten. Nur was der Sync selbst geschrieben und dessen
    /// Inhalt sich seither nicht geändert hat, steht hier.
    struct FachManifest: Decodable {
        struct Datei: Decodable {
            let pfad: String
            let sha256: String?
            let groesse: Int
            let symlink: Bool?
            let linkziel: String?
        }
        let ordner: String
        let studysyncOrdner: [String]
        let dateien: [Datei]
        /// Dateien in den StudySync-Ordnern ohne Nachweis (Nutzereigenes oder
        /// Altbestand von vor dem Besitzstand). Sie werden nicht angefasst.
        let unbekannt: Int
    }

    /// Fragt das Backend, welche Dateien im Fachordner nachweislich von
    /// StudySync stammen. `nil`, wenn das Fach nicht existiert.
    func ladeManifest(fuer fach: Fach) async -> FachManifest? {
        var roh: String?
        do {
            try await engine.runAsync(["fach", "dateien", "--id", "\(fach.id)"]) { zeile in
                if zeile.hasPrefix("MANIFEST=") {
                    roh = String(zeile.dropFirst("MANIFEST=".count))
                }
            }
        } catch {
            Benachrichtigung.logg("fach dateien Fehler: \(error.localizedDescription)")
            return nil
        }
        guard let roh, let daten = roh.data(using: .utf8) else { return nil }
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        guard let manifest = try? decoder.decode(FachManifest.self, from: daten) else {
            return nil
        }
        return manifest
    }

    /// Stimmt der Inhalt der Datei noch mit dem überein, was das Backend
    /// gesehen hat? Zwischen Manifest und Löschen können Sekunden liegen, und
    /// eine in der Zwischenzeit ersetzte Datei darf nicht mit weg.
    private func stimmtHash(_ pfad: URL, erwartet: String) -> Bool {
        guard !erwartet.isEmpty else { return false }
        var hasher = SHA256()
        do {
            let fh = try FileHandle(forReadingFrom: pfad)
            defer { try? fh.close() }
            while true {
                let block = try fh.read(upToCount: 1 << 20) ?? Data()
                if block.isEmpty { break }
                hasher.update(data: block)
            }
        } catch {
            return false
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined() == erwartet
    }

    /// Entfernt ein Fach aus der App. Mit `mitOrdner` wandern vorher die von
    /// StudySync nachweislich geschriebenen Dateien in den Papierkorb.
    ///
    /// Die Reihenfolge ist bewusst: erst die Dateien, dann der Eintrag. Ein
    /// Eintrag ohne seinen Ordner sähe aus, als wäre das Fach beim
    /// Herunterladen kaputtgegangen – und der Ordner stünde als Kopie zurück,
    /// ohne dass jemand etwas gemerkt hätte. Dasselbe Argument gilt beim
    /// Wechsel des Speicherorts.
    ///
    /// Gelöscht wird dateiweise, nicht ordnerweise: eine Datei des Nutzers in
    /// `Folien/` bleibt stehen, weil sie im Besitzstand des Backends nicht
    /// vorkommt. Ordner verschwinden nur, wenn sie danach leer sind.
    func entferneFach(_ fach: Fach,
                      mitOrdner: Bool,
                      manifest: FachManifest? = nil,
                      onAusgabe: ((String) -> Void)? = nil,
                      onErgebnis: ((String) -> Void)? = nil,
                      completion: (() -> Void)? = nil) {
        if mitOrdner, let manifest {
            let ergebnis = legeManifestInDenPapierkorb(manifest)
            if let problem = ergebnis.problem {
                // Der Ordner steht noch. Das Fach zu entfernen hieße, den
                // Inhalt zu verlieren, ohne es zu wissen – also bleibt der
                // Eintrag stehen und der Grund kommt zurück.
                onAusgabe?("[!] \(problem)")
                completion?()
                return
            }
            let stehen = manifest.unbekannt
            if stehen > 0 {
                onAusgabe?("[i] \(stehen) Datei(en) sind StudySync nicht zuzuordnen "
                           + "und bleiben im Ordner stehen.")
            }
            if ergebnis.aufgeraeumt > 0 {
                onAusgabe?("[i] \(ergebnis.aufgeraeumt) leere Ordner mitgenommen.")
            }
        }
        let ordner = fachOrdner(fuer: fach)
        let datumSpeicher = engine.projectDir.appendingPathComponent(".timeline_erstellt.json")
        runFach(["fach", "remove", "--id", "\(fach.id)"], beiErfolg: {
            TimelineDatumsSpeicher.entferne(ordner: ordner, speicher: datumSpeicher)
        }, completion: completion, onAusgabe: onAusgabe)
    }

    /// Verschiebt genau die Dateien aus dem Manifest in den Papierkorb und
    /// räumt danach die leeren StudySync-Ordner auf.
    ///
    /// Gibt `(nil, n)` zurück, wenn alles weg ist, sonst `(meldung, n)`. `n` ist
    /// die Zahl der leeren Ordner, die dabei mitgenommen wurden – nur für die
    /// Ausgabe, damit sichtbar bleibt, dass aufgeräumt und nicht nur gelöscht wurde.
    ///
    /// Der Papierkorb statt `removeItem`, weil ein Fehlklick hier Kosten hat und
    /// `trashItem` der einzige Weg ist, ein Löschen rückholbar zu machen.
    private func legeManifestInDenPapierkorb(
        _ manifest: FachManifest) -> (problem: String?, aufgeraeumt: Int) {
        let wurzel = URL(fileURLWithPath: manifest.ordner)
        var stehengeblieben: [String] = []
        var aufgeraeumt = 0
        for datei in manifest.dateien {
            let pfad = URL(fileURLWithPath: datei.pfad)
            // Symlinks werden nie geprüft und nie aufgelöst: `stat`/`read` auf
            // einem Link sähe die Zieldatei an, und die stünde als eigene Datei
            // weiterhin in der Liste.
            if datei.symlink == true {
                guard let ziel = datei.linkziel,
                      (try? FileManager.default.destinationOfSymbolicLink(atPath: pfad.path)) == ziel else {
                    stehengeblieben.append(pfad.lastPathComponent)
                    continue
                }
                inDenPapierkorb(pfad, fehlgeschlagen: &stehengeblieben)
                continue
            }
            // Fehlt die Datei inzwischen, ist das kein Fehlschlag: Sie wurde
            // zwischen Manifest und Löschen etwa in einem anderen Fenster
            // entfernt. Ohne diese Ausnahme ließe sich ein Fach nicht mehr
            // entfernen, nur weil eine seiner Dateien fehlt.
            guard FileManager.default.fileExists(atPath: pfad.path) else { continue }
            guard stimmtHash(pfad, erwartet: datei.sha256 ?? "") else {
                // Wurde zwischen Manifest und Löschen ersetzt: dann ist sie
                // nicht mehr die Datei, die das Backend gesehen hat.
                stehengeblieben.append(pfad.lastPathComponent)
                continue
            }
            inDenPapierkorb(pfad, fehlgeschlagen: &stehengeblieben)
        }
        // StudySync-Ordner, die danach nur noch aus leeren Unterordnern
        // bestehen, sind ebenfalls überflüssig. Die Liste kommt vom Backend,
        // damit hier dieselben Namen gelten wie beim Sortieren.
        for name in manifest.studysyncOrdner {
            let ordner = wurzel.appendingPathComponent(name)
            // Erst die leeren Unterordner **unterhalb** des StudySync-Ordners.
            // `studysyncOrdner` benennt nur die oberste Ebene, die Woche- und
            // Semesterordner darunter standen damit nie auf der Liste und wurden
            // nie angesehen: weil `Uebungen` die Nutzerdatei enthält, gilt er
            // als nicht leer, und `Woche 01`…`Woche 12` blieben als leeres
            // Gerippe stehen.
            aufgeraeumt += raeumeLeereUnterordner(ordner, fehlgeschlagen: &stehengeblieben)
            if istOrdnerLeer(ordner) {
                inDenPapierkorb(ordner, fehlgeschlagen: &stehengeblieben)
                aufgeraeumt += 1
            }
        }
        // War danach nichts mehr im Fachordner, ist er selbst nur noch eine
        // leere Hülle und gehört zum Fach. Liegen private Dateien drin, bleibt
        // er stehen – die hat der Nutzer dorthin gelegt.
        if stehengeblieben.isEmpty, istOrdnerLeer(wurzel) {
            inDenPapierkorb(wurzel, fehlgeschlagen: &stehengeblieben)
            aufgeraeumt += 1
        }
        guard stehengeblieben.isEmpty else {
            return ("Konnte \(stehengeblieben.count) Datei(en) nicht in den "
                + "Papierkorb verschieben – das Fach bleibt in der App.", aufgeraeumt)
        }
        return (nil, aufgeraeumt)
    }

    private func inDenPapierkorb(_ url: URL, fehlgeschlagen: inout [String]) {
        guard FileManager.default.fileExists(atPath: url.path) else { return }
        do {
            try FileManager.default.trashItem(at: url, resultingItemURL: nil)
        } catch {
            fehlgeschlagen.append(url.lastPathComponent)
        }
    }

    /// Nimmt leere Unterordner von `ordner` mit – `ordner` selbst bleibt stehen.
    ///
    /// Rekursiv von unten nach oben: wird ein Kind leer und mitgenommen, kann
    /// dadurch der Elternordner im selben Durchgang leer werden, und der fällt
    /// dann beim nächsten Schritt durch. Genau so verschwindet
    /// `Uebungen/Woche 01/…/Woche 12`, ohne dass `Uebungen` selbst drankommen
    /// müsste – die Nutzerdatei darin bleibt ja.
    ///
    /// Symlinks gelten dabei als Eintrag und werden nie aufgelöst: `stat` auf
    /// einem Link sähe das Ziel an, und ein Link auf einen leeren Ordner
    /// würde als leerer Ordner behandelt und mitgenommen.
    ///
    /// Gibt zurück, wie viele Ordner im Papierkorb gelandet sind.
    private func raeumeLeereUnterordner(_ ordner: URL,
                                        fehlgeschlagen: inout [String]) -> Int {
        var entfernt = 0
        let inhalt = (try? FileManager.default.contentsOfDirectory(
            at: ordner, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])) ?? []
        for eintrag in inhalt {
            var isDir: ObjCBool = false
            guard FileManager.default.fileExists(atPath: eintrag.path, isDirectory: &isDir),
                  isDir.boolValue else { continue }  // Datei gefunden: alles hier bleibt
            if (try? eintrag.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink) == true {
                continue
            }
            entfernt += raeumeLeereUnterordner(eintrag, fehlgeschlagen: &fehlgeschlagen)
            if istOrdnerLeer(eintrag) {
                inDenPapierkorb(eintrag, fehlgeschlagen: &fehlgeschlagen)
                entfernt += 1
            }
        }
        return entfernt
    }

    /// Führt einen `fach`-Befehl im Engine aus.
    ///
    /// `onAusgabe` bekommt jede Zeile, die der Engine auf stdout schreibt.
    /// Ohne diesen Rückweg landen Meldungen wie „der Zielordner ist belegt“
    /// nirgends: sie stehen nur im Log, und der Nutzer wundert sich, warum
    /// sein Pfad trotzdem nicht gesetzt wurde.
    func runFach(_ arguments: [String], beiErfolg: (() -> Void)? = nil,
                 completion: (() -> Void)? = nil,
                 onAusgabe: ((String) -> Void)? = nil) {
        // Nacheinander ausführen (siehe runFachKette) – verhindert parallele
        // Prozesse auf config.json.
        let vorherige = runFachKette
        runFachKette = Task { @MainActor in
            await vorherige?.value
            await runFachImpl(arguments, beiErfolg: beiErfolg, completion: completion, onAusgabe: onAusgabe)
        }
    }

    private func runFachImpl(_ arguments: [String], beiErfolg: (() -> Void)?, completion: (() -> Void)?,
                             onAusgabe: ((String) -> Void)?) async {
        // Bug 92: Der Abschluss muss auf JEDEN Pfad laufen – Early-Return
        // (fehlendes Passwort) und Fehlerfang haben ihn bisher verschluckt
        // und der Aufrufer (z. B. „Sync") hing dann auf ewig auf dem
        // Completion der Vorabspeicherung.
        defer { completion?() }
        do {
            var args = arguments
            var stdinText: String?
            let istKurse = arguments.first == "kurse"
            let istAnlegen = arguments.first == "fach"
                && (arguments.dropFirst().first == "add"
                    || arguments.dropFirst().first == "quelle-hinzu")
            if istKurse {
                kurseLaeuft = true
                kursFehler = nil
                // Die Kursliste kommt ausschließlich von ILIAS – also nur dann
                // Auto-Login anfordern, wenn ILIAS auch ein Passwort hat. Sonst
                // sucht das Backend vergebens nach ILIAS-Daten im Block.
                if hatPasswortFuer("ilias") {
                    args += ["--auto-login"]
                }
                // Kein sichtbares Fenster: die App hängt nie 30 Minuten in
                // einem Browser, der Fehler landet stattdessen als Meldung hier.
                args += ["--no-browser"]
                stdinText = stdinZugangsdaten()
            } else if istAnlegen && !arguments.contains("--keine-endungen") {
                // Beim Anlegen wird die neue Bindung einmal vermessen, damit die
                // Datei-Regeln sofort etwas zeigen. Eine Quelle mit Anmeldung
                // braucht dafür die hinterlegten Zugangsdaten – sonst stünde
                // sie grundlos als „nicht ermittelt" da.
                //
                // `--no-browser` ist Pflicht: es läuft im Hintergrund, und ein
                // Fenster, das der Nutzer erst suchen muss, wäre schlimmer als
                // die globale Liste mit einem Hinweis. „Neu ermitteln" im
                // Regel-Fenster ist der bewusste Weg für den Ernstfall.
                let quelleKennung = arguments.firstIndex(of: "--quelle")
                    .flatMap { $0 + 1 < arguments.count ? arguments[$0 + 1] : nil }
                if let quelleKennung,
                   quelle(fur: quelleKennung)?.brauchtAnmeldung == true,
                   hatPasswortFuer(quelleKennung) {
                    args += ["--auto-login"]
                    stdinText = stdinZugangsdaten()
                }
                args += ["--no-browser"]
            }
            defer {
                if istKurse { kurseLaeuft = false }
            }
            Benachrichtigung.logg("runFach: \(arguments.joined(separator: " "))")
            try await engine.runAsync(args, stdinText: stdinText) { zeile in
                Benachrichtigung.logg(zeile)
                onAusgabe?(zeile)
            }
            Benachrichtigung.logg("runFach fertig: \(arguments.first ?? "")")
            reloadAll()
            // Beim Anlegen und beim Anhängen einer Quelle hat das Backend die
            // Endungen der neuen Bindung ermittelt und in den Cache gelegt.
            // `reloadAll` liest nur config.json – ohne diesen Aufruf stünde im
            // Fenster weiter die globale Schätzung, bis zum nächsten Start.
            if istAnlegen {
                await ladeEndungen()
            }
            beiErfolg?()
        } catch {
            let roh = error.localizedDescription
            Benachrichtigung.logg("runFach Fehler: \(roh)")
            // Auch bei hinterlegtem Passwort kann die Anmeldung scheitern
            // (abgelaufene Sitzung, falsches Passwort, 2FA). Dann denselben
            // Dialog zeigen statt des Rohfehlers – und die Rohmeldung
            // trotzdem protokollieren, damit der Grund in der Logdatei steht.
            if istAnmeldeFehler(roh) {
                einstellungsDialog = EinstellungsDialog(
                    titel: "Die Anmeldung hat nicht geklappt",
                    text: "StudySync konnte sich nicht bei ILIAS anmelden. Prüfe "
                        + "unter Einstellungen → Anmeldungen deinen Benutzernamen "
                        + "und dein Passwort.",
                    knopf: "Zu den Anmeldungen")
                return
            }
            // Im Sheet gibt es keinen Alert vom Hauptfenster: der käme erst
            // nach „Abbrechen". Deshalb landet der Grund als Text direkt unter
            // der Kursliste (siehe `kursFehler` in den beiden Sheets).
            if arguments.first == "kurse" {
                kursFehler = lesbareKursfehler(roh)
                return
            }
            errorMessage = roh
        }
    }

    /// Holt aus der Engine-Ausgabe die Zeile, die dem Nutzer etwas sagt.
    ///
    /// `EngineError.nonZero` hängt die komplette Ausgabe an die Meldung –
    /// inklusive Playwright-Zeilen und Traceback. Im Sheet zählt die eine
    /// `[fehler]`-Zeile; nur wenn es keine gibt, wird der Rest gezeigt.
    private func lesbareKursfehler(_ roh: String) -> String {
        let zeilen = roh
            .split(separator: "\n", omittingEmptySubsequences: false)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
        for praefix in ["[fehler]", "[!]"] {
            if let treffer = zeilen.first(where: { $0.hasPrefix(praefix) }) {
                return String(treffer.dropFirst(praefix.count))
                    .trimmingCharacters(in: .whitespaces)
            }
        }
        return zeilen.last ?? roh
    }

    /// Erkennt die Fehlermeldung des Backends, die eine fehlende oder
    /// fehlgeschlagene Anmeldung meint. Bewusst am Wort, nicht an der
    /// Zeilenzahl: der Text ist stabil, die Länge nicht.
    private func istAnmeldeFehler(_ text: String) -> Bool {
        let t = text.lowercased()
        return t.contains("nicht eingeloggt")
            || t.contains("keine gültige sitzung")
            || t.contains("nur mit anmeldung")
            // Diese beiden Sätze stammen aus `AutoLoginFehler` bzw. dem
            // fehlgeschlagenen myLogin – ohne sie erschien statt des
            // Anmelde-Dialogs nur die rohe Engine-Ausgabe.
            || t.contains("auto-login fehlgeschlagen")
            || t.contains("anmeldung fehlgeschlagen")
    }

    private func syncMitWiederaufnahme(fachId: Int? = nil,
                                      onLine: @escaping (String) -> Void) async throws {
        try await syncWiederaufnahme.ausfuehren(onWarten: {
            self.letzterSyncInfo = "Sync wartet auf Aufwachen oder Netzwerk …"
            self.syncZustand = .wartet
            self.letzteFehlerZeileZuruecksetzen()
            self.pausiereSyncFortschritt()
            onLine("[i] Sync pausiert. Wird nach dem Aufwachen mit Netzwerk automatisch nachgeholt.")
        }) { abbruch in
            self.letzterSyncInfo = "Synchronisierung läuft …"
            self.syncZustand = .laeuft
            try await self.engine.runAsync(self.syncArgumente(fachId: fachId),
                                           stdinText: self.stdinZugangsdaten(), abbruch: abbruch) { zeile in
                // Bereits eingeplante UI-Zeilen des alten Versuchs können erst
                // nach dem Aufwachen zugestellt werden. Dann verwerfen.
                guard !abbruch.istAbgebrochen else { return }
                onLine(zeile)
            }
        }
    }

    func syncAlle(onLine: @escaping (String) -> Void, completion: @escaping () -> Void) {
        guard !syncRunning else {
            errorMessage = "Sync läuft bereits."
            return
        }
        syncRunning = true
        syncingFachId = nil
        loescheDateiMeldung()
        loescheFehlerMeldung()
        syncZustand = .laeuft
        NotificationCenter.default.post(name: .syncStatusGeaendert, object: nil)
        letzteFehlerZeileZuruecksetzen()
        syncNeueDateien = []
        syncAktualisierteDateien = []
        starteSyncFortschritt(fachId: nil)
        let onZeile: (String) -> Void = { [weak self] zeile in
            Benachrichtigung.logg(zeile)
            onLine(zeile)
            self?.behandeleEngineZeile(zeile)
        }
        Task {
            var fehler: String?
            do {
                try await syncMitWiederaufnahme(onLine: onZeile)
            } catch {
                fehler = error.localizedDescription
                errorMessage = fehler
            }
            letzterSyncFehlgeschlagen = fehler != nil
            AppStatistiken.letzterSyncFehlgeschlagen = letzterSyncFehlgeschlagen
            if let fehler { letzterSyncInfo = fehler }
            ladeWartungen()
            beendeSyncFortschritt(fachId: nil, fehler: fehler)
            benachrichtigeSync(id: nil, fehler: fehler)
            syncRunning = false
            syncingFachId = nil
            NotificationCenter.default.post(name: .syncStatusGeaendert, object: nil)
            completion()
            if fehler == nil {
                letzterSyncInfo = "Letzter Sync: \(Self.jetztZeitString())"
                benachrichtigeBeiNeuenAbgaben(fuer: faecher)
            }
            aktualisiereLeereFaecher()
            // Neu angelegte Zielordner (bzw. Unterordner) in die Überwachung
            // aufnehmen – der Watcher wird nur für bereits existierende Pfade
            // gesetzt (open() schlägt sonst fehl).
            erneuereOrdnerWatching()
        }
    }

    func syncAlle() {
        syncAlle(onLine: { _ in }, completion: {})
    }

    /// Läuft gerade ein Sync, der dieses Fach einschließt?
    ///
    /// „Alle Fächer“ (`syncingFachId == nil`) schließt jedes Fach ein; ein
    /// Einzel-Sync nur das gestartete. So zeigt die Detailansicht den Spinner
    /// nur am tatsächlich laufenden Fach.
    func synct(fachId: Int) -> Bool {
        guard syncRunning else { return false }
        guard let laufend = syncingFachId else { return true }
        return laufend == fachId
    }

    func syncFach(id: Int) {
        syncFach(id: id, onLine: { _ in }, completion: { _ in })
    }

    /// Wurzelevel des Download-Ordners aus der Konfiguration.
    var downloadDir: String { standardDownloadDir(engine) }

    func fachOrdner(fuer fach: Fach) -> URL {
        fachOrdnerFuer(fach, engine: engine)
    }

    /// Liegt im Ordner mindestens eine echte, fertige Datei?
    ///
    /// Für die Rückfrage vor einem Ordnerwechsel: einen leeren Ordner zu
    /// verschieben ist ein Vorgang ohne Risiko und ohne Nutzen – da fragt die
    /// Oberfläche gar nicht erst. Versteckte Dateien und `.part`-Reste zählen
    /// nicht mit, sonst wäre ein laufender Sync „nicht leer“.
    func enthaeltDateien(_ url: URL) -> Bool {
        !istOrdnerLeer(url)
    }

    /// Der Ordner, den ein Fach **ohne** eigenen Speicherort bekommen würde.
    ///
    /// `fachOrdner(fuer:)` beantwortet die Frage „wo liegt es jetzt?“. Für das
    /// Zurücksetzen braucht man aber die andere Frage: „wo läge es, wenn ich
    /// den eigenen Pfad entferne?“ – sonst kann der Rückfrage-Dialog nicht
    /// sagen, wohin der Ordner wandern würde.
    func standardOrdner(fuer fach: Fach) -> URL {
        fach.standardordner(downloadDir: standardDownloadDir(engine))
    }

    func oeffneImFinder(fach: Fach) {
        let ordner = fachOrdner(fuer: fach)
        oeffneImFinder(ordner: ordner)
    }

    func oeffneImFinder(ordner: URL) {
        if !FileManager.default.fileExists(atPath: ordner.path) {
            try? FileManager.default.createDirectory(at: ordner, withIntermediateDirectories: true)
        }
        NSWorkspace.shared.selectFile(nil, inFileViewerRootedAtPath: ordner.path)
    }

    func syncFach(id: Int, onLine: @escaping (String) -> Void, completion: @escaping (String?) -> Void) {
        guard !syncRunning else {
            if let fach = faecher.first(where: { $0.id == id }) {
                errorMessage = "Sync läuft bereits (\(fach.name))."
            }
            completion("Sync läuft bereits.")
            return
        }
        syncRunning = true
        syncingFachId = id
        loescheDateiMeldung()
        loescheFehlerMeldung()
        syncZustand = .laeuft
        // Der erste Sync eines Faches ermittelt dessen Endungen mit – der
        // Kursbaum wird dabei sowieso durchlaufen. Ohne diese Sperre läge der
        // Knopf „Neu ermitteln" im Regel-Fenster aktiv da, während ILIAS für
        // genau diese Fach-ID schon befragt wird; ein Klick darauf wäre eine
        // zweite Sitzung für dieselbe Antwort.
        ermittlungLaeuft.insert("\(id)")
        NotificationCenter.default.post(name: .syncStatusGeaendert, object: nil)
        letzteFehlerZeileZuruecksetzen()
        syncNeueDateien = []
        syncAktualisierteDateien = []
        starteSyncFortschritt(fachId: id)
        let onZeile: (String) -> Void = { [weak self] zeile in
            Benachrichtigung.logg(zeile)
            onLine(zeile)
            self?.behandeleEngineZeile(zeile)
        }
        Task {
            var fehler: String?
            do {
                try await syncMitWiederaufnahme(fachId: id, onLine: onZeile)
            } catch {
                fehler = error.localizedDescription
                errorMessage = fehler
            }
            letzterSyncFehlgeschlagen = fehler != nil
            AppStatistiken.letzterSyncFehlgeschlagen = letzterSyncFehlgeschlagen
            if let fehler { letzterSyncInfo = fehler }
            ladeWartungen()
            beendeSyncFortschritt(fachId: id, fehler: fehler)
            benachrichtigeSync(id: id, fehler: fehler)
            syncRunning = false
            syncingFachId = nil
            ermittlungLaeuft.remove("\(id)")
            NotificationCenter.default.post(name: .syncStatusGeaendert, object: nil)
            completion(fehler)
            if fehler == nil {
                letzterSyncInfo = "Letzter Sync: \(Self.jetztZeitString())"
                if let fach = faecher.first(where: { $0.id == id }) {
                    benachrichtigeBeiNeuenAbgaben(fach: fach)
                }
                // Der Sync hat die Endungen im Backend neu ermittelt. Ohne das
                // zeigte das Regel-Fenster bis zum nächsten Programmstart den
                // alten Stand – der Aufruf liest nur den Cache, ist also billig.
                await ladeEndungen()
            }
            aktualisiereLeereFaecher()
            erneuereOrdnerWatching()
        }
    }

    /// Nach einem Sync: frische Übungsblätter scannen und neue Abgabetermine benachrichtigen.
    private func benachrichtigeBeiNeuenAbgaben(fuer faecher: [Fach]) {
        let engine = engine
        let speicher = AbgabenSpeicher(projektDir: engine.projectDir)
        Task.detached(priority: .utility) {
            var dashboard: [DashboardTermin] = []
            for fach in faecher {
                let fachOrdner = fachOrdnerFuer(fach, engine: engine)
                let termine = await TerminExtraktor.extrahiereUebungen(in: fachOrdner.appendingPathComponent(fach.ziel["uebung"] ?? "Uebungen"), fach: fach)
                Self.stelleNeueVorschlaegeZu(fach: fach, termine: termine, speicher: speicher)
                dashboard += Self.dashboardTermine(fachName: fach.name, termine: termine)
            }
            let fertige = dashboard
            await MainActor.run { self.dashboardTermine = fertige }
        }
    }

    private func benachrichtigeBeiNeuenAbgaben(fach: Fach) {
        let engine = engine
        let speicher = AbgabenSpeicher(projektDir: engine.projectDir)
        let ordner = fachOrdnerFuer(fach, engine: engine).appendingPathComponent(fach.ziel["uebung"] ?? "Uebungen")
        Task.detached(priority: .utility) {
            let termine = await TerminExtraktor.extrahiereUebungen(in: ordner, fach: fach)
            Self.stelleNeueVorschlaegeZu(fach: fach, termine: termine, speicher: speicher)
            let neu = Self.dashboardTermine(fachName: fach.name, termine: termine)
            await MainActor.run {
                self.dashboardTermine = self.dashboardTermine.filter { $0.fachName != fach.name } + neu
            }
            await MainActor.run { [weak self] in
                self?.aktualisiereAutoInfo()
            }
        }
    }

    /// Liest die "[version]"-Zeilen des Python-Cores aus (Silent Updates):
    /// Ein Dozent hat ein Übungsblatt mit gleichem Namen ersetzt. Daraus wird
    /// eine Benachrichtigung „Blatt wurde aktualisiert“ erzeugt. Nebenbei zählt
    /// er für die Statistik: eingerückte "[neu]"/"[ok]"-Zeilen sind Downloads,
    /// "[version]"-Zeilen sind Silent Updates (nicht eingerückte "[ok]" wie
    /// z. B. der Auto-Login sind KEINE Downloads).
    static func versionsDateiname(_ zeile: String) -> String? {
        let inhalt = zeile.trimmingCharacters(in: .whitespaces)
        let marker = "[version]"
        let text = (inhalt.hasPrefix(marker) ? String(inhalt.dropFirst(marker.count)) : inhalt)
            .trimmingCharacters(in: .whitespaces)
        if let json = try? JSONDecoder().decode([String: String].self, from: Data(text.utf8)) {
            return json["datei"]
        }
        guard let start = zeile.range(of: "datei="),
              let ende = zeile.range(of: " pfad=", range: start.upperBound..<zeile.endIndex) else { return nil }
        return String(zeile[start.upperBound..<ende.lowerBound])
    }

    // MARK: - Sync-Fortschritt

    /// Beginnt die Fortschritts-Schätzung für einen Sync.
    ///
    /// Ohne Verlauf bleibt `syncFortschritt` `nil`: Der erste Sync eines Fachs
    /// lädt den ganzen Bestand, dafür gibt es keinen Vergleichswert. Ab dem
    /// zweiten Sync ist aus dem letzten Lauf bekannt, wie viele Datei-Zeilen
    /// die Engine abarbeitet; die Insel zeigt dann einen sich füllenden Ring
    /// statt eines drehenden.
    private func starteSyncFortschritt(fachId: Int?) {
        let jetzt = Date()
        var fortschritt: SyncFortschritt?

        if let fachId {
            let laeufe = SyncVerlaufSpeicher.laeufe(fuer: fachId)
            fortschritt = SyncSchaetzung.fortschritt(
                letzter: laeufe.last,
                rate: SyncSchaetzung.rate(laeufe),
                jetzt: jetzt
            )
        } else {
            // Sammel-Sync: zuerst die eigene Historie. Gibt es sie noch nicht
            // (etwa weil bisher nur der Auto-Sync einzelne Fächer gezogen hat),
            // werden die Erwartungswerte der Fächer summiert – sonst drehte der
            // Ring beim ersten manuellen „Alle Fächer“ trotz vorhandener Daten.
            let alle = SyncVerlaufSpeicher.laeufe(fuer: nil)
            if let gesamt = SyncSchaetzung.fortschritt(
                letzter: alle.last,
                rate: SyncSchaetzung.rate(alle),
                jetzt: jetzt
            ) {
                fortschritt = gesamt
            } else {
                var erwartet = 0
                var dauer = 0.0
                var geprueft = 0.0
                for fach in faecher {
                    let laeufe = SyncVerlaufSpeicher.laeufe(fuer: fach.id)
                    guard let teil = SyncSchaetzung.erwartet(
                        letzter: laeufe.last,
                        rate: SyncSchaetzung.rate(laeufe),
                        jetzt: jetzt
                    ) else { continue }
                    erwartet += teil
                    if let letzter = laeufe.last, letzter.geprueft > 0, letzter.dauer > 0 {
                        dauer += letzter.dauer
                        geprueft += Double(letzter.geprueft)
                    }
                }
                fortschritt = erwartet > 0
                    ? SyncFortschritt(erwartet: erwartet, start: jetzt,
                                      tempo: geprueft > 0 ? dauer / geprueft : nil)
                    : nil
            }
        }

        syncLauf = SyncLaufSteuerung(fachId: fachId, fortschritt: fortschritt, start: jetzt)
        syncFortschritt = fortschritt
    }

    /// Schreibt einen erfolgreichen Lauf in den Verlauf. Ein abgebrochener Lauf
    /// hat eine unbekannte Restmenge – er würde die nächste Schätzung nur
    /// verfälschen und bleibt deshalb außen vor.
    private func beendeSyncFortschritt(fachId: Int?, fehler: String?) {
        defer {
            syncFortschritt = nil
            syncLauf = nil
        }
        guard fehler == nil, let lauf = syncLauf,
              let eintrag = lauf.lauf(geladen: syncNeueDateien.count) else { return }
        SyncVerlaufSpeicher.merke(eintrag, fuer: fachId)
    }

    /// Nach einer Sync-Pause zählt für die Restzeit nur das Tempo seit dem
    /// Aufwachen – sonst wäre sie um die Wartezeit zu groß.
    private func pausiereSyncFortschritt() {
        guard var lauf = syncLauf else { return }
        lauf.pausiere()
        syncLauf = lauf
        syncFortschritt = lauf.fortschritt
    }

    /// Zählt die Datei-Ergebniszeilen der Engine für die Schätzung.
    ///
    /// Jede Datei erzeugt genau eine dieser Zeilen – gleich ob sie geladen,
    /// übersprungen oder ersetzt wurde. Nur so passt die Zahl zum
    /// Erwartungswert aus dem letzten Lauf.
    private func zaehleSyncZeile(_ zeile: String) {
        guard var lauf = syncLauf else { return }
        guard lauf.zaehle(zeile) else { return }
        syncLauf = lauf
        syncFortschritt = lauf.fortschritt
    }

    /// Restzeit des laufenden Syncs als Text („noch ca. 2 Min.“), sonst `nil`.
    var syncRestzeitText: String? { syncLauf?.restzeitText ?? syncFortschritt?.restzeitText() }

    private func behandeleEngineZeile(_ zeile: String) {
        zaehleSyncZeile(zeile)
        if zeile.hasPrefix("[wartung]") {
            // Die Engine hat ein Wartungsfenster erkannt und in .wartung.json
            // geschrieben. Sofort einlesen, damit Banner und Auto-Sync es
            // kennen, noch bevor der Prozess endet.
            ladeWartungen()
            fangeFehlerZeile(zeile)
        }
        if zeile.contains("[fehler]") {
            // Lesbare Fehlermeldung für die Menüleisten-Anzeige festhalten
            // (z. B. "[fehler] Download 'Blatt.pdf': Netzwerkfehler").
            fangeFehlerZeile(zeile)
        }
        if zeile.hasPrefix("  [version]") {
            let datei = Self.versionsDateiname(zeile)
            AppStatistiken.pdfAktualisiert()
            guard let datei, !datei.isEmpty else { return }
            Benachrichtigung.logg("Silent Update erkannt: \(datei)")
            if !syncAktualisierteDateien.contains(datei) {
                syncAktualisierteDateien.append(datei)
            }
            // Ohne eingeschaltete Insel keine Notch-Meldung – dann bleibt die
            // frühere macOS-Mitteilung als Rückfallebene aktiv.
            if !DynamicIslandEinstellungen.aktiv,
               AppEinstellungen.benachrichtigeBlattAktualisiert {
                let stem = (datei as NSString).deletingPathExtension
                Benachrichtigung.senden(
                    titel: "\(stem) aktualisiert",
                    body: "„\(datei)“ wurde durch eine korrigierte Version ersetzt. Die vorherige Fassung liegt im selben Ordner."
                )
            }
            return
        }
        if zeile.hasPrefix("  [neu]") || zeile.hasPrefix("  [ok]") {
            AppStatistiken.pdfGeladen()
            if let name = dateiNameAusZeile(zeile), !syncNeueDateien.contains(name) {
                syncNeueDateien.append(name)
            }
        }
    }

    /// Extrahiert den Dateinamen aus einer eingerückten "[ok]"/"[neu]"-Zeile
    /// (z.B. "  [ok] Blatt.pdf (via GET-Fallback)" oder "  [neu] Uebungen/Blatt.pdf -> …").
    private func dateiNameAusZeile(_ zeile: String) -> String? {
        var text = zeile
        var geprueft = false
        for praefix in ["  [ok] ", "  [neu] "] where text.hasPrefix(praefix) {
            text = String(text.dropFirst(praefix.count))
            geprueft = true
        }
        guard geprueft else { return nil }
        text = text.replacingOccurrences(of: " (", with: "\u{0}\u{0}(")
        if let idx = text.range(of: " (")?.lowerBound {
            text = String(text[..<idx])
        } else {
            text = text.replacingOccurrences(of: "\u{0}\u{0}(", with: " (")
        }
        text = text.replacingOccurrences(of: " ->", with: "\u{0}\u{0}->")
        if let idx = text.range(of: " ->")?.lowerBound {
            text = String(text[..<idx])
        } else {
            text = text.replacingOccurrences(of: "\u{0}\u{0}->", with: " ->")
        }
        let name = text.trimmingCharacters(in: .whitespaces)
        return name.isEmpty ? nil : name
    }

    /// Vom Sync-Anfang: die letzte Fehlerzeile ist wieder leer.
    private func letzteFehlerZeileZuruecksetzen() {
        letzteFehlerZeile = nil
    }

    /// Merkt sich die letzte lesbare "[fehler]"-Zeile des laufenden Syncs.
    private func fangeFehlerZeile(_ zeile: String) {
        guard let end = zeile.firstIndex(of: "]") else { return }
        let text = String(zeile[zeile.index(after: end)...]).trimmingCharacters(in: .whitespaces)
        if !text.isEmpty {
            letzteFehlerZeile = text
        }
    }

    private func benachrichtigeSync(id: Int?, fehler: String?) {
        let name: String
        if let id, let fach = faecher.first(where: { $0.id == id }) {
            name = fach.name
        } else {
            name = "Alle Fächer"
        }
        if let fehler {
            // Lesbare Meldung für Menüleiste und Insel: die letzte "[fehler]"-
            // Zeile des Syncs (z.B. "Download 'Blatt.pdf': Netzwerkfehler") ist
            // kürzer und verständlicher als der volle Engine-Stack.
            let lesbar = letzteFehlerZeile ?? String(fehler.split(whereSeparator: \.isNewline).first.map(String.init) ?? fehler)
            let gekuerzt = String(lesbar.prefix(160))
            AppSyncFehler.gemeldet(gekuerzt)
            AppStatistiken.syncFehlgeschlagen()
            let zustand = fehlerZustand(fachName: name, grund: gekuerzt)
            syncZustand = zustand
            zeigeFehlerKurz()

            // Ohne eingeschaltete Insel gibt es kein Fehler-Badge an der Notch;
            // dann bleibt die kritische Mitteilung als Rückfallebene aktiv.
            guard !DynamicIslandEinstellungen.aktiv else { return }
            // Rate-Limit: Bei permanentem Fehler (z.B. Netz) würde der 30s-Auto-
            // Sync-Timer sonst alle 30 Sekunden einen Banner abfeuern. Erst nach
            // Ablauf von fehlerPause ist wieder eine Fehlermeldung erlaubt.
            if let letzte = letzteFehlerBenachrichtigung,
               Date().timeIntervalSince(letzte) < Benachrichtigung.fehlerPause {
                return
            }
            letzteFehlerBenachrichtigung = Date()
            var body = "\(name)\n\(lesbar)"
            if case .fehlgeschlagen(_, _, let hinweis) = zustand, let hinweis {
                body += "\n\(hinweis)"
            }
            Benachrichtigung.senden(titel: "Sync fehlgeschlagen", body: body)
            return
        }

        AppSyncFehler.zuruecksetzen()
        AppStatistiken.syncErfolgreich()
        loescheFehlerMeldung()
        // Die frühere „Sync abgeschlossen“-/„Blatt aktualisiert“-Mitteilung
        // ersetzt die Insel: Sie zeigt neue und ersetzte Dateien kurz an.
        let meldung = SyncDateiMeldung(
            fachName: name,
            neueDateien: syncNeueDateien,
            aktualisierteDateien: syncAktualisierteDateien
        )
        // Erst die Meldung setzen, dann den Laufzustand zurücknehmen: So
        // bleibt die Anzeige ohne kurzes Ausblenden von „läuft“ zu „Dateien“
        // stehen.
        if !meldung.istLeer {
            zeigeDateiMeldung(meldung)
        }
        syncZustand = .bereit

        // Ohne eingeschaltete Insel bleibt die frühere macOS-Mitteilung als
        // Rückfallebene aktiv (abschaltbar über die Einstellungen).
        guard !DynamicIslandEinstellungen.aktiv,
              AppEinstellungen.benachrichtigeSyncAbgeschlossen else { return }
        let zusammenfassung = syncZusammenfassung()
        let body = zusammenfassung.isEmpty ? name : "\(name)\n\(zusammenfassung)"
        Benachrichtigung.senden(titel: "Sync abgeschlossen", body: body)
    }

    /// Kurze Liste der beim Sync neu geladenen Dateien ("3 neue Dateien: X, Y, Z").
    private func syncZusammenfassung() -> String {
        let dateien = syncNeueDateien
        guard !dateien.isEmpty else { return "" }
        let gezeigt = dateien.prefix(3).joined(separator: ", ")
        let rest = dateien.count - min(dateien.count, 3)
        let zusatz = rest > 0 ? " (+\(rest) weitere)" : ""
        let form = dateien.count == 1 ? "Datei" : "Dateien"
        return "\(dateien.count) neue \(form): \(gezeigt)\(zusatz)"
    }

    /// Baut den Fehlerzustand inklusive Anmelde-Hinweis, wenn die Sitzung
    /// abgelaufen ist und kein Auto-Login hinterlegt wurde.
    private func fehlerZustand(fachName: String, grund: String) -> SyncZustand {
        let gekuerzt = String(grund.prefix(160))
        let hinweis = Self.istSessionProblem(gekuerzt)
            && !AppEinstellungen.autoLoginVerfuegbar(quellen: quellen)
            ? Self.sessionHinweis : nil
        return .fehlgeschlagen(fachName: fachName, grund: gekuerzt, hinweis: hinweis)
    }

    /// Lässt den Fehlerzustand an der Notch kurz stehen, damit der Hinweis
    /// gelesen werden kann, und nimmt ihn danach zurück.
    private func zeigeFehlerKurz() {
        fehlerMeldungTask?.cancel()
        fehlerMeldungTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 12_000_000_000)
            guard !Task.isCancelled, let self else { return }
            guard case .fehlgeschlagen = self.syncZustand else { return }
            self.syncZustand = .bereit
            self.fehlerMeldungTask = nil
        }
    }

    private func loescheFehlerMeldung() {
        fehlerMeldungTask?.cancel()
        fehlerMeldungTask = nil
    }

    private func zeigeDateiMeldung(_ meldung: SyncDateiMeldung) {
        dateiMeldungTask?.cancel()
        syncDateiMeldung = meldung
        dateiMeldungTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 9_000_000_000)
            guard !Task.isCancelled else { return }
            if self?.syncDateiMeldung == meldung {
                self?.syncDateiMeldung = nil
            }
        }
    }

    private func loescheDateiMeldung() {
        dateiMeldungTask?.cancel()
        dateiMeldungTask = nil
        syncDateiMeldung = nil
    }

    private static let sessionHinweis = "Session abgelaufen – bitte einmal im Browser einloggen (run.py login) oder unter Einstellungen → Anmeldungen ein Passwort hinterlegen."

    /// Erkennt Session-Probleme im Sync-Fehlertext (Session abgelaufen / nicht
    /// eingeloggt) für die proaktive "bitte einloggen"-Warnung.
    nonisolated static func istSessionProblem(_ text: String) -> Bool {
        let t = text.lowercased()
        return t.contains("session") || t.contains("abgelaufen") || t.contains("nicht eingeloggt")
    }

    // MARK: - Automatischer Sync

    private func startAutoTimer() {
        let t = Timer(timeInterval: 30, repeats: true) { [weak self] _ in
            Task { @MainActor in
                self?.pruefeAutomatik()
            }
        }
        RunLoop.main.add(t, forMode: .common)
        autoTimer = t
    }

    /// Sofort prüfen, wenn das Netz zurückkommt – statt bis zum nächsten
    /// 30-s-Tick zu warten.
    private func starteNetzMonitor() {
        netzMonitor.pathUpdateHandler = { [weak self] pfad in
            let erreichbar = pfad.status == .satisfied
            Task { @MainActor in
                guard let self else { return }
                let vorher = self.netzPfadErreichbar
                self.netzPfadErreichbar = erreichbar
                self.syncWiederaufnahme.netzGeaendert(erreichbar: erreichbar)
                // Nur der Übergang „kein Netz → Netz“ löst aus. Ein Wechsel
                // zwischen WLAN und LAN ist kein neuer Anlass.
                if erreichbar && !vorher {
                    self.pruefeAutomatik()
                }
            }
        }
        netzMonitor.start(queue: netzQueue)
    }

    func pausiereAutomatikFuerRuhezustand() {
        syncWiederaufnahme.einschlafen()
        aufwachTask?.cancel()
        autoSyncBereitAb = .distantFuture
    }

    /// Dateizugriff und Netzwerk brauchen nach dem Aufwachen etwas Zeit.
    /// Die Sperre gilt auch für Timer- und Netzwerk-Callbacks.
    func pruefeAutomatikNachAufwachen() {
        syncWiederaufnahme.aufwachen()
        aufwachTask?.cancel()
        autoSyncBereitAb = Date().addingTimeInterval(5)
        aufwachTask = Task { [weak self] in
            do { try await Task.sleep(nanoseconds: 5_000_000_000) }
            catch { return }
            self?.pruefeAutomatik()
        }
    }

    /// Die App wird gleich beendet: Ein laufender Sync wird abgebrochen und
    /// darf nicht als Fehlschlag im Backoff landen.
    func markiereAppBeendet() {
        beendeGerade = true
        aufwachTask?.cancel()
        syncWiederaufnahme.beenden()
    }

    /// Ist für diese Quellen-Kennung ein Passwort hinterlegt?
    private func hatPasswortFuer(_ kennung: String) -> Bool {
        AnmeldeSpeicher.shared.hatAnmeldung(kennung)
    }

    /// Quellen, die bei diesem Lauf tatsächlich vorkommen.
    private func beteiligteQuellen(fachId: Int?) -> [String] {
        let faecher = fachId.map { id in self.faecher.filter { $0.id == id } } ?? faecher
        // Bug 71: über die Bindungen gehen, nicht über die einzelne erste
        // Quelle – ein Fach mit ILIAS + Nextcloud-Bindung braucht für
        // --auto-login auch beide Quellen im stdin-Block.
        return Set(faecher.flatMap { $0.bindungen.map(\.quelle) }).sorted()
    }

    /// Sync-Aufruf.
    ///
    /// `--auto-login` kommt nur hinein, wenn mindestens eine der beteiligten
    /// Quellen auch wirklich ein Passwort hat – sonst sucht das Backend im
    /// stdin-Block vergebens danach. `--no-browser` ist immer dabei: die App
    /// öffnet nie ungefragt ein Browserfenster und blockiert damit nie einen
    /// Sync-Slot; fehlende Anmeldung wird als Meldung gemeldet.
    private func syncArgumente(fachId: Int? = nil) -> [String] {
        var args = ["sync", "--faechtner"]
        if let fachId {
            args += ["--fach-id", "\(fachId)"]
        }
        if beteiligteQuellen(fachId: fachId).contains(where: hatPasswortFuer) {
            args += ["--auto-login"]
        }
        args += ["--no-browser"]
        return args
    }

    /// Zugangsdaten je Quelle als JSON-Block für stdin – nie als Argument,
    /// damit nichts in der Prozessliste landet.
    ///
    /// Jede Quelle mit hinterlegtem Passwort kommt als eigener Eintrag hinein:
    /// ILIAS bekommt nur ihre Daten, DaphneTF nur ihre. Quellen ohne Eintrag
    /// laufen mit vorhandener Sitzung bzw. anonym weiter.
    ///
    /// Rate-Limit: Schlägt der Schlüsselbund-Zugriff mehrfach hintereinander fehl
    /// (Eintrag gelöscht, Zugriff verweigert), wird der Zugriff 15 Minuten
    /// pausiert und einmalig benachrichtigt – sonst schlägt er bei jedem
    /// Timer-Tick erneut fehl.
    private func stdinZugangsdaten() -> String? {
        if let gesperrtBis = autoLoginGesperrtBis, Date() < gesperrtBis {
            return nil
        }
        var block: [String: [String: String]] = [:]
        var fehlgeschlagen = false
        for quelle in quellen where quelle.brauchtAnmeldung {
            let benutzer = AppEinstellungen.quellenBenutzer(quelle.quelle)
            guard !benutzer.isEmpty else { continue }
            guard let passwort = Schluesselbund.holePasswort(
                fuer: quelle.quelle, benutzer: benutzer) else {
                fehlgeschlagen = true
                continue
            }
            block[quelle.quelle] = ["benutzer": benutzer, "passwort": passwort]
        }

        guard !block.isEmpty else {
            if fehlgeschlagen {
                autoLoginFehlschlaege += 1
                if autoLoginFehlschlaege >= autoLoginFehlerSchwelle {
                    benachrichtigeAutoLoginProblem()
                    autoLoginGesperrtBis = Date().addingTimeInterval(autoLoginSperre)
                    autoLoginFehlschlaege = 0
                }
            }
            return nil
        }
        autoLoginFehlschlaege = 0
        autoLoginGesperrtBis = nil
        guard let daten = try? JSONSerialization.data(
            withJSONObject: block, options: [.sortedKeys]),
              let text = String(data: daten, encoding: .utf8) else { return nil }
        return text + "\n"
    }

    private func benachrichtigeAutoLoginProblem() {
        Benachrichtigung.senden(
            titel: "Auto-Login fehlgeschlagen",
            body: "Das Passwort konnte mehrfach nicht aus dem Schlüsselbund gelesen werden. Bitte in den Einstellungen erneut speichern."
        )
    }

    private var stateUrl: URL {
        engine.projectDir.appendingPathComponent(".autosync_ausgefuehrt.json")
    }

    private func leseAutoState() {
        autoState = mitStateSperre { liesAutoStateDatei() }
    }

    /// Liest die State-Datei – RUFT NUR UNTER mitStateSperre AUF.
    private func liesAutoStateDatei() -> [String: String] {
        guard let data = try? Data(contentsOf: stateUrl),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: String] else {
            return [:]
        }
        return obj
    }

    /// Schreibt den Stand – RUFT NUR UNTER mitStateSperre AUF.
    private func schreibeAutoState(_ inhalt: [String: String]) {
        guard let data = try? JSONSerialization.data(withJSONObject: inhalt) else { return }
        try? data.write(to: stateUrl, options: .atomic)
    }

    /// Bug 107: Exklusive Dateisperre (flock auf `.lock`-Datei) für
    /// `.autosync_ausgefuehrt.json` – autosync.py schreibt dieselbe Datei
    /// und würde sonst überschrieben (bzw. unsere Zwischenstände löschen).
    private func mitStateSperre<T>(_ body: () -> T) -> T {
        let fd = open(stateUrl.path + ".lock", O_WRONLY | O_CREAT, 0o644)
        if fd >= 0 { flock(fd, LOCK_EX) }
        defer {
            if fd >= 0 {
                flock(fd, LOCK_UN)
                close(fd)
            }
        }
        return body()
    }

    /// Ändert den State atomar: unter der Dateisperre lesen, Änderung
    /// anwenden, schreiben – und den frischen Stand (inkl. der Schlüssel,
    /// die ein anderer Schreiber zwischenzeitlich gesetzt hat) übernehmen.
    private func aktualisiereAutoState(_ aenderung: (inout [String: String]) -> Void) {
        let frisch = mitStateSperre { () -> [String: String] in
            var s = liesAutoStateDatei()
            aenderung(&s)
            schreibeAutoState(s)
            return s
        }
        autoState = frisch
    }

    /// Plan-Slots des Faches: für jeden Plan-Tag der jüngste erreichte Slot
    /// (≤ jetzt). Ist der heutige Slot noch nicht erreicht, ist es der der
    /// Vorwoche. So bleiben verpasste Termine offen und werden nachgeholt.
    private func erreichteSlots(plan: [String: [String]]) -> [Date] {
        let cal = Calendar.current
        let jetzt = Date()
        let nowIdx = (cal.component(.weekday, from: jetzt) - 1 + 7) % 7
        var treffer: [Date] = []
        for (tag, zeiten) in plan {
            for zeit in zeiten where !zeit.isEmpty {
                guard let tagIdx = tage.firstIndex(of: tag) else { continue }
                let parts = zeit.split(separator: ":")
                guard let h = Int(parts.first ?? ""), let m = Int(parts.count > 1 ? parts[1] : "") else { continue }
                guard (0...23).contains(h), (0...59).contains(m) else { continue }
                let rueck = (nowIdx - tagIdx + 7) % 7
                guard var occ = cal.date(byAdding: .day, value: -rueck, to: jetzt),
                      let slot = cal.date(bySettingHour: h, minute: m, second: 0, of: occ) else { continue }
                occ = slot
                if occ > jetzt {
                    guard let vorher = cal.date(byAdding: .day, value: -7, to: occ) else { continue }
                    occ = vorher
                }
                treffer.append(occ)
            }
        }
        return treffer
    }

    /// Jüngster bereits erreichter Plan-Slot, wenn er noch nicht erledigt ist.
    ///
    /// Der State merkt sich nur den zuletzt erledigten Slot. Alles davor gilt
    /// als abgedeckt, weil ein späterer Sync den früheren Inhalt mitgeladen hat.
    /// Ohne diese Regel würden sich bei mehreren Terminen pro Woche/Tag die
    /// Slots nach jedem Erfolg gegenseitig wieder als offen markieren – der
    /// 30-s-Timer würde dann endlos abwechselnd synchronisieren.
    private func offenerSlot(_ fach: Fach) -> Date? {
        guard let neuester = erreichteSlots(plan: fach.plan).max() else { return nil }
        guard let roh = autoState[String(fach.id)], let erledigt = Self.slotDatum(roh) else {
            return neuester
        }
        return neuester > erledigt ? neuester : nil
    }

    /// Nach einer Plan-Änderung gelten die bereits erreichten Slots als erledigt.
    ///
    /// Sonst zählt ein neu hinzugekommener Slot, der vor „jetzt“ liegt (ohne
    /// State-Eintrag also sofort als verpasst), und der 30-s-Timer startet einen
    /// Sync, obwohl nur der Zeitplan geändert wurde.
    func markiereAutoSyncSlotsErledigt(fachId: Int, plan: [String: [String]]) {
        guard let neuester = erreichteSlots(plan: plan).max() else { return }
        aktualisiereAutoState { state in
            state[String(fachId)] = erledigtKey(neuester)
        }
    }

    /// Stabiler Marker für einen Termin-Slot (z. B. "2026-09-08T21:57"). Format
    /// identisch zu autosync.py/_erledigt_key, damit CLI-Aufrufe einer One-Shot-
    /// Variante (run.py autosync run) denselben State mitlesen können.
    private func erledigtKey(_ datum: Date) -> String {
        let f = DateFormatter()
        // Bug 77: ohne feste Locale/TimeZone würde auf nicht-gregorianischen
        // Systemkalendern ein anderes Format entstehen als in autosync.py.
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = TimeZone.current
        f.dateFormat = "yyyy-MM-dd'T'HH:mm"
        return f.string(from: datum)
    }

    /// Parst einen Slot-Marker im Format von `erledigtKey`.
    private static func slotDatum(_ raw: String) -> Date? {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = TimeZone.current
        f.dateFormat = "yyyy-MM-dd'T'HH:mm"
        return f.date(from: raw)
    }

    // MARK: - Backoff nach fehlgeschlagenem Auto-Sync

    private func backoffKeys(_ id: Int) -> (bis: String, versuche: String, letzte: String) {
        let f = String(id)
        return ("\(f)_backoff_bis", "\(f)_backoff_versuche", "\(f)_backoff_letzte")
    }

    /// Liefert (Sperre-bis, Versuche). Versuche werden verworfen, wenn der letzte
    /// Fehlschlag älter als 24 h ist – der Zähler läuft sonst nie wieder runter.
    private func leseBackoff(_ id: Int, jetzt: Date,
                             state: [String: String]) -> (bis: Date?, versuche: Int) {
        let kb = backoffKeys(id)
        var versuche = 0
        if let letzteRaw = state[kb.letzte], let letzte = Self.isoDatum(letzteRaw),
           jetzt.timeIntervalSince(letzte) <= backoffAlterMax,
           let roh = state[kb.versuche], let v = Int(roh) {
            versuche = v
        }
        return (state[kb.bis].flatMap(Self.isoDatum), versuche)
    }

    private func setzeBackoff(_ id: Int, erfolg: Bool, jetzt: Date,
                              state: inout [String: String]) {
        let kb = backoffKeys(id)
        if erfolg {
            state.removeValue(forKey: kb.bis)
            state.removeValue(forKey: kb.versuche)
            state.removeValue(forKey: kb.letzte)
            return
        }
        let staffel = leseBackoff(id, jetzt: jetzt, state: state).versuche
        let stufe = min(staffel, backoffStufen.count - 1)
        state[kb.bis] = Self.isoString(jetzt.addingTimeInterval(backoffStufen[stufe]))
        state[kb.versuche] = "\(staffel + 1)"
        state[kb.letzte] = Self.isoString(jetzt)
    }

    // MARK: - Netz-Erreichbarkeit (vor dem teuren Sync)

    /// Host, gegen den vor dem Sync geprüft wird.
    ///
    /// Reihenfolge: der Host aus dem Link (das gilt für jede Quelle mit einem
    /// Link-Feld, auch für künftige), sonst der feste Host der Quelle
    /// (ILIAS). Quellen komplett ohne beides werden nicht geprüft.
    private func hostFuer(_ fach: Fach) -> String? {
        if quelle(fuer: fach)?.brauchtLink == true {
            return fach.link.flatMap { URL(string: $0)?.host }
        }
        return fach.quelle == "ilias" ? "ilias.uni-freiburg.de" : nil
    }

    private func netzErreichbarFuer(_ fach: Fach) async -> Bool {
        // Die tatsächlichen Quellen verwenden ihren eigenen Host, Port und Timeout.
        return netzPfadErreichbar
    }

    /// Meldet übersprungene Fächer höchstens alle 10 Minuten. Bei längerem
    /// Ausfall liefe der 30-s-Tick sonst mit 120 Zeilen pro Stunde ins Log.
    private func loggeNetzWarnung(_ namen: [String]) {
        guard !namen.isEmpty else { return }
        if let zuletzt = netzWarnungZuletzt, Date().timeIntervalSince(zuletzt) < 600 {
            return
        }
        netzWarnungZuletzt = Date()
        Benachrichtigung.logg("Auto-Sync übersprungen (Host nicht erreichbar): \(namen.joined(separator: ", "))")
    }

    private func loggeWartungWarnung(_ namen: [String]) {
        guard !namen.isEmpty else { return }
        if let zuletzt = wartungWarnungZuletzt, Date().timeIntervalSince(zuletzt) < 600 {
            return
        }
        wartungWarnungZuletzt = Date()
        let ende = aktiveWartungen.first.map { $0.bisText() } ?? "?"
        Benachrichtigung.logg("Auto-Sync pausiert (Wartung bis \(ende)): \(namen.joined(separator: ", "))")
    }

    // MARK: - Wartungsfenster

    /// Liest `.wartung.json` neu. Billig genug für den 30-s-Tick und wird nach
    /// jedem Sync sowie bei jeder `[wartung]`-Zeile aufgerufen.
    func ladeWartungen(jetzt: Date = Date()) {
        let neu = WartungStore.lese(projektDir: engine.projectDir, jetzt: jetzt)
            .values.sorted { $0.bis < $1.bis }
        if neu != aktiveWartungen {
            aktiveWartungen = neu
        }
    }

    /// Laufendes Wartungsfenster für einen Host.
    func wartungFuer(_ host: String?) -> Wartungsfenster? {
        Wartung.fenster(fuerHost: host, in: aktiveWartungen)
    }

    private func pruefeAutomatik() {
        // Auch ohne aktiven Auto-Sync einlesen, damit ein abgelaufenes Fenster
        // das Banner spätestens im nächsten Tick verschwinden lässt.
        ladeWartungen()
        guard Date() >= autoSyncBereitAb, !beendeGerade else { return }
        guard AppEinstellungen.autoSyncAktiv, !syncRunning && !autoLaeuft else { return }
        leseAutoState()
        let jetzt = Date()
        struct Kandidat { let fach: Fach; let occ: Date }
        var wartungsNamen: [String] = []
        let kandidaten: [Kandidat] = faecher.filter { !$0.archiviert }.compactMap { fach in
            // Ohne Anmeldung kann aus diesem Fach nichts laden – dann auch
            // keinen (fehlschlagenden) Auto-Sync anstoßen. Der Hinweis auf der
            // Übersicht weist den Nutzer auf die fehlende Anmeldung hin.
            if fachBrauchtFehlendeAnmeldung(fach) { return nil }
            // Wartungsfenster der Quelle: Bis zum genannten Ende gar nicht erst
            // starten. Der Plan-Slot bleibt offen und wird danach nachgeholt –
            // ohne Backoff und ohne Fehlermeldung im Minutentakt.
            if wartungFuer(hostFuer(fach)) != nil {
                wartungsNamen.append(fach.name)
                return nil
            }
            // Verpasste Termine verfallen nicht: Der Vergleich läuft auf den
            // Plan-Slot, nicht auf "heute" – war der Laptop am Termintag zu,
            // wird der Sync beim nächsten Timer-Durchlauf nachgeholt.
            guard let occ = offenerSlot(fach) else { return nil }
            // Backoff: Nach einem Fehlschlag nicht im Minutentakt erneut
            // versuchen (der Plan-Slot bleibt trotzdem offen).
            if let bis = leseBackoff(fach.id, jetzt: jetzt, state: autoState).bis, jetzt < bis {
                return nil
            }
            return Kandidat(fach: fach, occ: occ)
        }
        if !wartungsNamen.isEmpty { loggeWartungWarnung(wartungsNamen) }
        guard !kandidaten.isEmpty else { return }
        // In-Prozess-Sperre: parallele Syncs unmöglich (manuell + automatisch
        // konkurrieren über dieselbe syncRunning-Flag). Die State-Markierung
        // passiert NUR bei Erfolg – stirbt die App während des Syncs, bleibt
        // der Slot offen und wird beim nächsten Tick erneut versucht.
        //
        // Die Sperre steht VOR dem Netz-Check: Sonst könnten der 30-s-Tick,
        // das Aufwachen und die Netzrückkehr gleichzeitig hier hineinlaufen,
        // während der erste Aufruf noch auf die Netz-Sonde wartet (bis zu 5 s
        // pro Host).
        aktualisiereAutoInfo()
        autoLaeuft = true
        Task { [weak self] in
            guard let self else { return }
            // Netz-Check: Den teuren Python-Sync nur bei erreichbarem Host starten.
            // Der Reihe nach, bis einer erreichbar ist: Ist der Host des ersten
            // Faches tot (alter Link, DNS-Fehler), darf er die anderen Fächer
            // nicht dauerhaft blockieren. Pro Host wird nur einmal geprüft.
            var erreichbar: Kandidat?
            var geprueft: [String: Bool] = [:]
            var uebersprungen: [String] = []
            for k in kandidaten {
                let host = self.hostFuer(k.fach) ?? ""
                let ok: Bool
                if let zwischen = geprueft[host] {
                    ok = zwischen
                } else {
                    ok = await self.netzErreichbarFuer(k.fach)
                    geprueft[host] = ok
                }
                if ok {
                    erreichbar = k
                    break
                }
                uebersprungen.append(k.fach.name)
            }
            guard let kandidat = erreichbar else {
                // Kein Fehlschlag: „Laptop zugeklappt“ oder „kein Internet“ ist
                // kein gescheiterter Versuch. Würde das den Backoff hochzählen,
                // wartete die App nach der Rückkehr des Netzes bis zu einer
                // Stunde, obwohl längst wieder gesynct werden könnte. Der Slot
                // bleibt offen; der nächste Tick (oder die Netz-/Aufwach-
                // Meldung) versucht es sofort erneut.
                self.loggeNetzWarnung(uebersprungen)
                self.autoLaeuft = false
                return
            }
            // Wieder online: Die nächste Störung soll sofort im Log stehen.
            self.netzWarnungZuletzt = nil
            // Während der Netz-Sonde kann der Laptop erneut zugeklappt werden.
            guard Date() >= self.autoSyncBereitAb, !self.beendeGerade else {
                self.autoLaeuft = false
                return
            }
            // Bug 79: Auto-Lock ist bereits gesetzt (siehe oben) – der teure
            // Netz-/CLI-Teil darf keinen zweiten Sync parallel starten.
            self.syncFach(id: kandidat.fach.id, onLine: { _ in }, completion: { [weak self] fehler in
                guard let self else { return }
                self.autoLaeuft = false
                if fehler != nil {
                    // Sync fehlgeschlagen (Netz, Session, Crash): Der Slot bleibt
                    // offen und wird nach Ablauf des Backoff-Fensters erneut
                    // versucht (verhindert Minutentakt bei anhaltendem Ausfall).
                    // Wird die App gerade beendet, ist der Abbruch aber kein
                    // Fehlschlag – sonst startete der nächste Lauf mit Backoff.
                    guard !self.beendeGerade else { return }
                    // Wartung ist kein Fehlschlag: Die Engine hat das Fenster in
                    // .wartung.json gemerkt. Kein Backoff hochzählen – nach dem
                    // Ende des Fensters soll der offene Slot sofort nachgeholt
                    // werden.
                    self.ladeWartungen()
                    if self.wartungFuer(self.hostFuer(kandidat.fach)) != nil {
                        return
                    }
                    self.aktualisiereAutoState { state in
                        self.setzeBackoff(kandidat.fach.id, erfolg: false, jetzt: Date(), state: &state)
                    }
                    return
                }
                self.ladeWartungen()
                // Nur bei Erfolg den Slot als erledigt markieren und den Backoff
                // zurücksetzen, dann das nächste fällige Fach direkt abarbeiten.
                // Bug 107: alles unter einer Dateisperre – sonst überschreibt
                // autosync.py die Markierung (oder wir deren Backoff-Stand).
                self.aktualisiereAutoState { state in
                    self.setzeBackoff(kandidat.fach.id, erfolg: true, jetzt: Date(), state: &state)
                    state[String(kandidat.fach.id)] = self.erledigtKey(kandidat.occ)
                }
                self.pruefeAutomatik()
            })
        }
    }

    func aktualisiereAutoInfo() {
        let jetzt = Date()
        let cal = Calendar.current
        let weekday = cal.component(.weekday, from: jetzt)
        let jetztMinute = cal.component(.hour, from: jetzt) * 60 + cal.component(.minute, from: jetzt)
        var beste: (daysAhead: Int, minuteOfDay: Int)? = nil
        for fach in faecher where !fach.archiviert {
            for (tag, zeiten) in fach.plan {
                for zeit in zeiten where !zeit.isEmpty {
                    let idx = tage.firstIndex(of: tag) ?? 0
                    let parts = zeit.split(separator: ":")
                    let minute = (Int(parts.first ?? "0") ?? 0) * 60 + (Int(parts.count > 1 ? parts[1] : "0") ?? 0)
                    var daysAhead = (idx + 8 - weekday) % 7
                    // Heute-Termin bereits verstrichen → als "nächste Woche" anzeigen,
                    // sonst zeigt die Menüleiste einen Sync in der Vergangenheit.
                    if daysAhead == 0 && minute <= jetztMinute {
                        daysAhead = 7
                    }
                    if beste == nil || daysAhead < beste!.daysAhead || (daysAhead == beste!.daysAhead && minute < beste!.minuteOfDay) {
                        beste = (daysAhead, minute)
                    }
                }
            }
        }
        guard let besten = beste else {
            autoSyncInfo = "Automatischer Sync nicht geplant"
            return
        }
        let tagKurz: String
        if besten.daysAhead == 0 {
            tagKurz = "heute"
        } else if besten.daysAhead == 1 {
            tagKurz = "morgen"
        } else {
            let zielWochentag = (weekday + besten.daysAhead - 1) % 7
            tagKurz = tageKurz[zielWochentag]
        }
        let h = besten.minuteOfDay / 60
        let m = besten.minuteOfDay % 60
        autoSyncInfo = String(format: "Nächster automatischer Sync: %@ %02d:%02d", tagKurz, h, m)
    }

    private static func jetztZeitString() -> String {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd'T'HH:mm:ss"
        return f.string(from: Date())
    }

    private static func isoDatum(_ raw: String) -> Date? {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd'T'HH:mm:ss"
        return f.date(from: raw)
    }

    private static func isoString(_ d: Date) -> String {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd'T'HH:mm:ss"
        return f.string(from: d)
    }

    // MARK: - KlaDaBa (Altklausuren & Prüfungsmaterial)

    /// Durchsucht den KlaDaBa-Katalog (~479 Kurse) und liefert sortierte Treffer.
    func suchKlaDaBaKurse(query: String) async -> [KlaDaBaKurs] {
        do {
            return try await engine.suchKlaDaBaKurse(query: query)
        } catch {
            return []
        }
    }

    /// Lädt die Einträge für einen Kurs – entweder über die ausgewählte
    /// KlaDaBa-Kurs-ID oder per Namensabgleich auf den Fachnamen (Fallback).
    ///
    /// `mitDateien: true` liefert zusätzlich die Dateiliste je Eintrag. Die
    /// Oberfläche braucht sie, um vor dem Download zu zeigen, was in einem
    /// Eintrag steckt und was schon lokal ist. Ergebnis wird zwischengespeichert,
    /// weil die Detailseiten der KlaDaBa mit Mindestabstand abgerufen werden.
    ///
    /// Der Zwischenspeicher trennt Katalog und Detailansicht als zwei
    /// Einträge: eine Liste ohne Dateien darf nie eine mit Dateien verdecken
    /// und umgekehrt – sonst fehlen nach einem Wechsel die Dateinamen.
    ///
    /// Mit `cache: true` (der Normalfall für die Katalogansicht) nutzt der
    /// Engine den Platten-Cache und prüft im Hintergrund. `onZwischenstand`
    /// bekommt dann den gespeicherten Stand, sobald er da ist, und den
    /// frischen, sobald der nachkommt – die Ansicht zeigt also sofort etwas
    /// und ersetzt es später, statt minutenlang auf den Server zu warten.
    func ladeAltklausuren(
        fuer fach: Fach,
        kladabaKursId: Int? = nil,
        mitDateien: Bool = false,
        cache: Bool = true,
        onFortschritt: ((Int, Int) -> Void)? = nil,
        onZwischenstand: ((KlaDaBaAntwort) -> Void)? = nil
    ) async -> KlaDaBaAntwort? {
        let basis = kladabaKursId.map { "id-\($0)" } ?? "name-\(fach.id)"
        // Dateien und Katalog sind verschiedene Antworten und dürfen sich
        // nicht gegenseitig ersetzen.
        let schluessel = "\(basis)|dateien=\(mitDateien)"
        if let treffer = altklausurenCache[schluessel] {
            onFortschritt?(treffer.submissions.count, treffer.submissions.count)
            return treffer
        }
        do {
            let antwort = try await engine.holeAltklausuren(
                kurs: kladabaKursId.map { String($0) } ?? fach.name,
                details: mitDateien,
                cache: cache,
                onAntwort: onZwischenstand
            )
            if let antwort {
                altklausurenCache[schluessel] = antwort
            }
            onFortschritt?(antwort?.submissions.count ?? 0, antwort?.submissions.count ?? 0)
            return antwort
        } catch {
            onFortschritt?(0, 0)
            return nil
        }
    }

    /// Lädt die ausgewählten Einträge herunter und meldet jedes Ereignis.
    ///
    /// Bewusst über IDs und nicht über Dozentennamen: nur so lädt genau das,
    /// was in der Oberfläche angehakt ist.
    func downloadAltklausuren(
        fuer fach: Fach,
        kursId: Int? = nil,
        submissionIds: [Int],
        onEreignis: @escaping (AltklausurEreignis) -> Void
    ) async throws {
        try await engine.downloadAltklausuren(
            kurs: kursId.map { String($0) } ?? fach.name,
            submissionIds: submissionIds,
            dest: fachOrdner(fachId: fach.id).path,
            stdinText: stdinZugangsdaten(),
            onEreignis: onEreignis
        )
    }


    func altklausurenOrdner(fach: Fach) -> URL {
        fachOrdner(fachId: fach.id)
            .appendingPathComponent("Altklausuren & Pruefungsmaterial")
    }

    /// Der gehaltene Zustand des Altklausuren-Tabs, einmalig je Fach.
    func altklausurenZustand(fuer fach: Fach) -> AltklausurenZustand {
        if let vorhanden = altklausurenZustaende[fach.id] { return vorhanden }
        let neu = AltklausurenZustand()
        altklausurenZustaende[fach.id] = neu
        return neu
    }

    func hatLokaleAltklausuren(fach: Fach) -> Bool {
        let ordner = altklausurenOrdner(fach: fach)
        var isDir: ObjCBool = false
        return FileManager.default.fileExists(atPath: ordner.path, isDirectory: &isDir) && isDir.boolValue
    }

}

/// Datei-Funktion (nicht MainActor-gebunden) für den Fach-Zielordner.
/// Woher der Standard-Download-Ordner kommt.
///
/// `downloadDir` aus der Config, und wenn die nicht lesbar ist, der
/// mitgelieferte `downloads/`-Ordner neben dem Projekt. Genau diese Rückfall-
/// Kette stand dreimal an drei Stellen im Code.
func standardDownloadDir(_ engine: EngineClient) -> String {
    if let cfg = try? engine.loadConfig() {
        return cfg.download_dir
    }
    return engine.projectDir.appendingPathComponent("downloads").path
}

private func fachOrdnerFuer(_ fach: Fach, engine: EngineClient) -> URL {
    fach.zielordner(downloadDir: standardDownloadDir(engine))
}

/// Freie (nicht MainActor-gebundene) Zielordner-Berechnung für Hintergrund-Scans.
private func zielOrdnerDatei(_ fach: Fach, engine: EngineClient) -> URL {
    fach.zielordner(downloadDir: standardDownloadDir(engine))
}

/// Freie Variante von istOrdnerLeer – läuft auf Hintergrund-Threads.
private func istOrdnerLeerDatei(_ url: URL) -> Bool {
    let fm = FileManager.default
    var isDir: ObjCBool = false
    guard fm.fileExists(atPath: url.path, isDirectory: &isDir), isDir.boolValue else {
        return true
    }
    guard let enumerator = fm.enumerator(
        at: url,
        includingPropertiesForKeys: [.isRegularFileKey],
        options: [.skipsHiddenFiles]
    ) else {
        return true
    }
    for case let fileURL as URL in enumerator {
        guard fileURL.pathExtension.lowercased() != "part" else { continue }
        if (try? fileURL.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true {
            return false // Mindestens eine echte Datei vorhanden.
        }
    }
    return true
}

/// Freie Variante von aktualisiereLeereFaecher (berechnet nur das Ergebnis,
/// ohne Main-Actor-State anzufassen).
private func berechneLeereFaecher(faecher: [Fach], engine: EngineClient) -> Set<Int> {
    var leer = Set<Int>()
    for fach in faecher where istOrdnerLeerDatei(zielOrdnerDatei(fach, engine: engine)) {
        leer.insert(fach.id)
    }
    return leer
}

/// Meldung mit einem Knopf, der die Anmeldungen öffnet.
///
/// `id` nur, damit SwiftUI den Dialog als Element erkennt; der Inhalt selbst
/// entscheidet, ob er wieder aufgeht.
struct EinstellungsDialog: Identifiable {
    let id = UUID()
    let titel: String
    let text: String
    let knopf: String
}
