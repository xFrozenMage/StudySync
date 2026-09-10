import Foundation
import SwiftUI
import UserNotifications
import Darwin

@MainActor
final class AppModel: ObservableObject {
    @Published var faecher: [Fach] = []
    @Published var kurse: [Kurs] = []
    @Published var errorMessage: String?
    @Published var syncRunning = false
    @Published var kurseLaeuft = false
    @Published var autoSyncInfo: String = "Automatischer Sync nicht geplant"
    @Published var letzterSyncInfo: String = "Noch kein Sync beendet"
    /// Fächer, deren Zielordner auf der Platte (aktuell) leer ist.
    @Published var leereFaecher: Set<Int> = []

    let engine = EngineClient(projectDir: EngineClient.defaultProjectDir)

    private var autoTimer: Timer?
    private var autoLaeuft = false
    private var autoState: [String: String] = [:]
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
        AppEinstellungen.stellSicherLoginItem()
        leseAutoState()
        startAutoTimer()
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
    }

    /// Scannt beim Start alle Fächer und schlägt neue Abgabetermine per Benachrichtigung vor.
    private func vorschlageTermineFuerAlleFaecher() {
        let engine = self.engine
        let speicher = AbgabenSpeicher(projektDir: engine.projectDir)
        let faecher = self.faecher
        Benachrichtigung.logg("Start-Scan beginnt (Fächer: \(faecher.count))")
        Task.detached(priority: .utility) {
            for (i, fach) in faecher.enumerated() {
                Benachrichtigung.logg("  Scan \(i): \(fach.name)")
                let fachOrdner = fachOrdnerFuer(fach, engine: engine)
                let termine = await TerminExtraktor.extrahiereUebungen(in: fachOrdner.appendingPathComponent("Uebungen"), fach: fach)
                Benachrichtigung.logg("  Scan \(i): \(termine.count) Termine")
                Self.stelleNeueVorschlaegeZu(fach: fach, termine: termine, speicher: speicher)
                Benachrichtigung.logg("  Scan \(i): fertig")
            }
            Benachrichtigung.logg("Start-Scan Ende")
        }
    }

    /// Benachrichtigt für jede noch nicht erledigte Abgabe genau einmal.
    /// (wird vom Start-Scan und nach jedem Sync aufgerufen)
    nonisolated static func stelleNeueVorschlaegeZu(fach: Fach, termine: [Abgabetermin], speicher: AbgabenSpeicher) {
        for termin in speicher.ausstehende(fachId: fach.id, termine: termine) {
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
            let datei = fachOrdner(fachId: fachId)
                .appendingPathComponent("Uebungen")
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
        let uebungen = fachOrdner(fachId: fachId).appendingPathComponent("Uebungen")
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
        let uebungen = fachOrdner(fachId: fachId).appendingPathComponent("Uebungen")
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
            faecher = cfg.fach
            kurse = cfg.kurse
            aktualisiereAutoInfo()
        } catch {
            // Beschädigte oder gerade (nicht-atomar) weggeschriebene config.json:
            // Keinesfalls die bestehende Fachliste leeren – das würde die 30s-
            // Timer-Logik (pruefeAutomatik) aushebeln und Fächer aus dem Watching
            // werfen. Die nächste erfolgreiche Ladung spielt die Konfiguration
            // von selbst wieder ein.
            errorMessage = "config.json konnte nicht gelesen werden: \(error.localizedDescription)"
        }
        erneuereOrdnerWatching()
        aktualisiereLeereFaecher()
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

    func addFachWeb(name: String, link: String) {
        Task {
            do {
                try await engine.runAsync(["fach", "add", "--quelle", "web", "--link", link, "--name", name]) { _ in }
                reloadAll()
            } catch {
                errorMessage = error.localizedDescription
            }
        }
    }

    func runFach(_ arguments: [String], completion: (() -> Void)? = nil) {
        // Nacheinander ausführen (siehe runFachKette) – verhindert parallele
        // Prozesse auf config.json.
        let vorherige = runFachKette
        runFachKette = Task { @MainActor in
            await vorherige?.value
            await runFachImpl(arguments, completion: completion)
        }
    }

    private func runFachImpl(_ arguments: [String], completion: (() -> Void)?) async {
        do {
            // Für "kurse" (Kursliste aktualisieren) den Auto-Login verwenden,
            // damit kein sichtbares Browserfenster nötig ist.
            var args = arguments
            var stdinText: String?
            let istKurse = arguments.first == "kurse"
            if istKurse {
                kurseLaeuft = true
                if AppEinstellungen.autoLoginVerfuegbar {
                    args += ["--auto-login"]
                }
                stdinText = stdinZugangsdaten()
            }
            defer {
                if istKurse { kurseLaeuft = false }
            }
            Benachrichtigung.logg("runFach: \(arguments.joined(separator: " "))")
            try await engine.runAsync(args, stdinText: stdinText) { _ in }
            Benachrichtigung.logg("runFach fertig: \(arguments.first ?? "")")
            reloadAll()
            completion?()
        } catch {
            Benachrichtigung.logg("runFach Fehler: \(error.localizedDescription)")
            errorMessage = error.localizedDescription
        }
    }

    func syncAlle(onLine: @escaping (String) -> Void, completion: @escaping () -> Void) {
        guard !syncRunning else {
            errorMessage = "Sync läuft bereits."
            return
        }
        syncRunning = true
        NotificationCenter.default.post(name: .syncStatusGeaendert, object: nil)
        letzteFehlerZeileZuruecksetzen()
        let onZeile: (String) -> Void = { [weak self] zeile in
            onLine(zeile)
            self?.behandeleEngineZeile(zeile)
        }
        Task {
            var fehler: String?
            do {
                try await engine.runAsync(syncArgumente(), stdinText: stdinZugangsdaten(), onLine: onZeile)
            } catch {
                fehler = error.localizedDescription
                errorMessage = fehler
            }
            syncRunning = false
            NotificationCenter.default.post(name: .syncStatusGeaendert, object: nil)
            completion()
            benachrichtigeSync(id: nil, fehler: fehler)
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

    func syncFach(id: Int, onLine: @escaping (String) -> Void, completion: @escaping (String?) -> Void) {
        guard !syncRunning else {
            if let fach = faecher.first(where: { $0.id == id }) {
                errorMessage = "Sync läuft bereits (\(fach.name))."
            }
            completion("Sync läuft bereits.")
            return
        }
        syncRunning = true
        NotificationCenter.default.post(name: .syncStatusGeaendert, object: nil)
        letzteFehlerZeileZuruecksetzen()
        let onZeile: (String) -> Void = { [weak self] zeile in
            onLine(zeile)
            self?.behandeleEngineZeile(zeile)
        }
        Task {
            var fehler: String?
            do {
                try await engine.runAsync(syncArgumente(fachId: id), stdinText: stdinZugangsdaten(), onLine: onZeile)
            } catch {
                fehler = error.localizedDescription
                errorMessage = fehler
            }
            syncRunning = false
            NotificationCenter.default.post(name: .syncStatusGeaendert, object: nil)
            completion(fehler)
            benachrichtigeSync(id: id, fehler: fehler)
            if fehler == nil {
                letzterSyncInfo = "Letzter Sync: \(Self.jetztZeitString())"
                if let fach = faecher.first(where: { $0.id == id }) {
                    benachrichtigeBeiNeuenAbgaben(fach: fach)
                }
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
            for fach in faecher {
                let fachOrdner = fachOrdnerFuer(fach, engine: engine)
                let termine = await TerminExtraktor.extrahiereUebungen(in: fachOrdner.appendingPathComponent("Uebungen"), fach: fach)
                Self.stelleNeueVorschlaegeZu(fach: fach, termine: termine, speicher: speicher)
            }
        }
    }

    private func benachrichtigeBeiNeuenAbgaben(fach: Fach) {
        let engine = engine
        let speicher = AbgabenSpeicher(projektDir: engine.projectDir)
        let ordner = fachOrdnerFuer(fach, engine: engine).appendingPathComponent("Uebungen")
        Task.detached(priority: .utility) {
            let termine = await TerminExtraktor.extrahiereUebungen(in: ordner, fach: fach)
            Self.stelleNeueVorschlaegeZu(fach: fach, termine: termine, speicher: speicher)
        }
    }

    /// Liest die "[version]"-Zeilen des Python-Cores aus (Silent Updates):
    /// Ein Dozent hat ein Übungsblatt mit gleichem Namen ersetzt. Daraus wird
    /// eine Benachrichtigung „Blatt wurde aktualisiert“ erzeugt. Nebenbei zählt
    /// er für die Statistik: eingerückte "[neu]"/"[ok]"-Zeilen sind Downloads,
    /// "[version]"-Zeilen sind Silent Updates (nicht eingerückte "[ok]" wie
    /// z. B. der Auto-Login sind KEINE Downloads).
    private func behandeleEngineZeile(_ zeile: String) {
        if zeile.contains("[fehler]") {
            // Lesbare Fehlermeldung für die Menüleisten-Anzeige festhalten
            // (z. B. "[fehler] Download 'Blatt.pdf': Netzwerkfehler").
            fangeFehlerZeile(zeile)
        }
        if zeile.hasPrefix("  [version]") {
            var datei = ""
            for teil in zeile.split(separator: " ") where teil.hasPrefix("datei=") {
                datei = String(teil.dropFirst("datei=".count))
            }
            AppStatistiken.pdfAktualisiert()
            guard !datei.isEmpty else { return }
            Benachrichtigung.logg("Silent Update erkannt: \(datei)")
            guard AppEinstellungen.benachrichtigeBlattAktualisiert else { return }
            let stem = (datei as NSString).deletingPathExtension
            Benachrichtigung.senden(
                titel: "\(stem) aktualisiert",
                body: "„\(datei)“ wurde durch eine korrigierte Version ersetzt – die alte Version liegt als .v1.pdf daneben."
            )
            return
        }
        if zeile.hasPrefix("  [neu]") || zeile.hasPrefix("  [ok]") {
            AppStatistiken.pdfGeladen()
        }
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
        if let fehler {
            // Lesbare Meldung für die Menüleiste: die letzte "[fehler]"-Zeile des
            // Syncs (z.B. "Download 'Blatt.pdf': Netzwerkfehler") ist kürzer und
            // verständlicher als der volle Engine-Stack. Fallback: erster Fehler-
            // Zeile aus der Exception, gekürzt auf eine Zeile.
            let lesbar = letzteFehlerZeile ?? String(fehler.split(whereSeparator: \.isNewline).first.map(String.init) ?? fehler)
            AppSyncFehler.gemeldet(String(lesbar.prefix(160)))
            AppStatistiken.syncFehlgeschlagen()
        } else {
            AppSyncFehler.zuruecksetzen()
            AppStatistiken.syncErfolgreich()
        }
        let name: String
        if let id, let fach = faecher.first(where: { $0.id == id }) {
            name = fach.name
        } else {
            name = "Alle Fächer"
        }
        if let fehler {
            // Rate-Limit: Bei permanentem Fehler (z.B. Netz) würde der 30s-Auto-
            // Sync-Timer sonst alle 30 Sekunden einen Banner abfeuern. Erst nach
            // Ablauf von fehlerPause ist wieder eine Fehlermeldung erlaubt.
            if let letzte = letzteFehlerBenachrichtigung,
               Date().timeIntervalSince(letzte) < Benachrichtigung.fehlerPause {
                return
            }
            letzteFehlerBenachrichtigung = Date()
            if AppEinstellungen.benachrichtigeSyncFehler {
                Benachrichtigung.senden(titel: "Sync fehlgeschlagen", body: "\(name)\n\(fehler)")
            }
        } else if AppEinstellungen.benachrichtigeSyncAbgeschlossen {
            Benachrichtigung.senden(titel: "Sync abgeschlossen", body: name)
        }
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

    /// Sync-Aufruf: bei aktivem Auto-Login zusätzlich das Flag setzen.
    private func syncArgumente(fachId: Int? = nil) -> [String] {
        var args = ["sync", "--faechtner"]
        if let fachId {
            args += ["--fach-id", "\(fachId)"]
        }
        if AppEinstellungen.autoLoginVerfuegbar {
            args += ["--auto-login"]
        }
        return args
    }

    /// Zugangsdaten für den Auto-Login (gibt das Passwort nur über stdin weiter,
    /// nie als Argument). Retour: nil wenn Auto-Login nicht verfügbar.
    private func stdinZugangsdaten() -> String? {
        guard AppEinstellungen.autoLoginVerfuegbar, !AppEinstellungen.autoLoginBenutzer.isEmpty,
              let passwort = Schluesselbund.holePassword(fuer: AppEinstellungen.autoLoginBenutzer) else {
            return nil
        }
        return "\(AppEinstellungen.autoLoginBenutzer)\n\(passwort)\n"
    }

    private var stateUrl: URL {
        engine.projectDir.appendingPathComponent(".autosync_ausgefuehrt.json")
    }

    private func leseAutoState() {
        guard let data = try? Data(contentsOf: stateUrl),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: String] else {
            autoState = [:]
            return
        }
        autoState = obj
    }

    private func schreibeAutoState() {
        guard let data = try? JSONSerialization.data(withJSONObject: autoState) else { return }
        try? data.write(to: stateUrl, options: .atomic)
    }

    /// Plan-Slots des Faches: für jeden Plan-Tag der jüngste erreichte Slot
    /// (≤ jetzt). Ist der heutige Slot noch nicht erreicht, ist es der der
    /// Vorwoche. So bleiben verpasste Termine offen und werden nachgeholt.
    private func erreichteSlots(_ fach: Fach) -> [Date] {
        let cal = Calendar.current
        let jetzt = Date()
        let nowIdx = (cal.component(.weekday, from: jetzt) - 1 + 7) % 7
        var treffer: [Date] = []
        for (tag, zeit) in fach.plan where !zeit.isEmpty {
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
        return treffer
    }

    /// Stabiler Marker für einen Termin-Slot (z. B. "2026-09-08T21:57"). Format
    /// identisch zu autosync.py/_erledigt_key, damit CLI-Aufrufe einer One-Shot-
    /// Variante (run.py autosync run) denselben State mitlesen können.
    private func erledigtKey(_ datum: Date) -> String {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd'T'HH:mm"
        return f.string(from: datum)
    }

    private func pruefeAutomatik() {
        guard AppEinstellungen.autoSyncAktiv, !syncRunning && !autoLaeuft else { return }
        leseAutoState()
        struct Kandidat { let fach: Fach; let occ: Date }
        let kandidaten: [Kandidat] = faecher.compactMap { fach in
            for occ in erreichteSlots(fach) {
                let id = String(fach.id)
                // Verpasste Termine verfallen nicht: Der Vergleich läuft auf den
                // Plan-Slot, nicht auf "heute" – war der Laptop am Termintag zu,
                // wird der Sync beim nächsten Timer-Durchlauf nachgeholt.
                if autoState[id] != erledigtKey(occ) {
                    return Kandidat(fach: fach, occ: occ)
                }
            }
            return nil
        }
        guard let kandidat = kandidaten.first else { return }
        // In-Prozess-Sperre: parallele Syncs unmöglich (manuell + automatisch
        // konkurrieren über dieselbe syncRunning-Flag). Die State-Markierung
        // passiert NUR bei Erfolg – stirbt die App während des Syncs, bleibt
        // der Slot offen und wird beim nächsten Tick erneut versucht.
        autoLaeuft = true
        syncFach(id: kandidat.fach.id, onLine: { _ in }, completion: { [weak self] fehler in
            guard let self else { return }
            self.autoLaeuft = false
            if fehler != nil {
                // Sync fehlgeschlagen (Netz, Session, Crash): State unangetastet,
                // der Slot bleibt offen und wird im nächsten Timer-Durchlauf
                // erneut versucht (kein Endlos-Spam – Fehler bremsen den Tick).
                return
            }
            // Nur bei Erfolg den Slot als erledigt markieren, dann das nächste
            // fällige Fach direkt hinterher abarbeiten.
            self.leseAutoState()
            self.autoState[String(kandidat.fach.id)] = self.erledigtKey(kandidat.occ)
            self.schreibeAutoState()
            self.pruefeAutomatik()
        })
    }

    func aktualisiereAutoInfo() {
        let jetzt = Date()
        let cal = Calendar.current
        let weekday = cal.component(.weekday, from: jetzt)
        let jetztMinute = cal.component(.hour, from: jetzt) * 60 + cal.component(.minute, from: jetzt)
        var beste: (daysAhead: Int, minuteOfDay: Int)? = nil
        for fach in faecher {
            for (tag, zeit) in fach.plan where !zeit.isEmpty {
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
}

/// Datei-Funktion (nicht MainActor-gebunden) für den Fach-Zielordner.
private func fachOrdnerFuer(_ fach: Fach, engine: EngineClient) -> URL {
    if let pfad = fach.pfad, !pfad.isEmpty {
        return URL(fileURLWithPath: pfad)
    }
    let base: URL
    if let cfg = try? engine.loadConfig() {
        base = URL(fileURLWithPath: cfg.download_dir)
    } else {
        base = engine.projectDir.appendingPathComponent("downloads")
    }
    return base.appendingPathComponent(dateiNameSafe(fach.name))
}

private func dateiNameSafe(_ name: String) -> String {
    var s = name
    for ch in "\\/:*?\"<>|" {
        s = s.replacingOccurrences(of: String(ch), with: "_")
    }
    let t = s.trimmingCharacters(in: .whitespacesAndNewlines)
    return t.isEmpty ? "kurs" : t
}

/// Freie (nicht MainActor-gebundene) Zielordner-Berechnung für Hintergrund-Scans.
private func zielOrdnerDatei(_ fach: Fach, engine: EngineClient) -> URL {
    if let pfad = fach.pfad, !pfad.isEmpty {
        return URL(fileURLWithPath: pfad)
    }
    let base: URL
    if let cfg = try? engine.loadConfig() {
        base = URL(fileURLWithPath: cfg.download_dir)
    } else {
        base = engine.projectDir.appendingPathComponent("downloads")
    }
    return base.appendingPathComponent(dateiNameSafe(fach.name))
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