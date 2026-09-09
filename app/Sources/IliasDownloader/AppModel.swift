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
    private var markerTimer: Timer?
    private var autoLaeuft = false
    private var autoState: [String: String] = [:]
    private var bearbeiteterSyncMarker: String?
    /// Serialisiert alle runFach-Python-Prozesse: Jeder Aufruf lädt und
    /// schreibt die komplette config.json – parallele Prozesse würden sich
    /// sonst gegenseitig überschreiben (Lost Update, z.B. Plan vs. Regeln).
    private var runFachKette: Task<Void, Never>?

    private var ordnerWatchQueue = DispatchQueue(label: "de.iliasdownloader.ordnerwatch")
    private var watchDict: [URL: DispatchSourceFileSystemObject] = [:]

    private let tage = [
        "sonntag", "montag", "dienstag", "mittwoch",
        "donnerstag", "freitag", "samstag",
    ]
    private let tageKurz = [
        "So", "Mo", "Di", "Mi", "Do", "Fr", "Sa",
    ]

    init() {
        Benachrichtigung.logPfad = engine.projectDir.appendingPathComponent(".abgaben_log.txt")
        reloadAll()
        AppEinstellungen.initialisiereLoginItemEinmal()
        leseAutoState()
        bearbeiteterSyncMarker = liesSyncMarker()
        startAutoTimer()
        startMarkerBeobachter()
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

    private func sanitize(_ name: String) -> String {
        var s = name
        for ch in "\\/:*?\"<>|" {
            s = s.replacingOccurrences(of: String(ch), with: "_")
        }
        let t = s.trimmingCharacters(in: .whitespacesAndNewlines)
        return t.isEmpty ? "kurs" : t
    }

    // MARK: - Deployment / Rebuild

    func reloadAll() {
        do {
            let cfg = try engine.loadConfig()
            faecher = cfg.fach
            kurse = cfg.kurse
            aktualisiereAutoInfo()
        } catch {
            errorMessage = "config.json konnte nicht gelesen werden: \(error.localizedDescription)"
            faecher = []
            kurse = []
        }
        erneuereOrdnerWatching()
        aktualisiereLeereFaecher()
    }

    // MARK: - Ordner-Watching (Zielordner der Fächer)

    /// Zielordner eines Fachs (eigener `pfad` ODER downloads/<Fachname>).
    private func zielOrdner(for fach: Fach) -> URL {
        if let pfad = fach.pfad, !pfad.isEmpty {
            return URL(fileURLWithPath: pfad)
        }
        let base: URL
        if let cfg = try? engine.loadConfig() {
            base = URL(fileURLWithPath: cfg.download_dir)
        } else {
            base = engine.projectDir.appendingPathComponent("downloads")
        }
        return base.appendingPathComponent(sanitize(fach.name))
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
                DispatchQueue.main.async { self?.aktualisiereLeereFaecher() }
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

    /// Bestimmt neu, welche Fächer einen leeren Zielordner haben.
    private func aktualisiereLeereFaecher() {
        var leer = Set<Int>()
        for fach in faecher {
            if istOrdnerLeer(zielOrdner(for: fach)) {
                leer.insert(fach.id)
            }
        }
        leereFaecher = leer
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
        syncRunning = true
        let fachIds = faecher.map { $0.id }
        for fachId in fachIds { markiereSyncLaeuft(fuer: fachId) }
        Task {
            var fehler: String?
            do {
                try await engine.runAsync(syncArgumente(), stdinText: stdinZugangsdaten(), onLine: onLine)
            } catch {
                fehler = error.localizedDescription
                errorMessage = fehler
            }
            syncRunning = false
            completion()
            benachrichtigeSync(id: nil, fehler: fehler)
            if fehler == nil {
                letzterSyncInfo = "Letzter Sync: \(Self.jetztZeitString())"
                benachrichtigeBeiNeuenAbgaben(fuer: faecher)
            }
            markeSyncBearbeitet()
            aktualisiereLeereFaecher()
            // Neu angelegte Zielordner (bzw. Unterordner) in die Überwachung
            // aufnehmen – der Watcher wird nur für bereits existierende Pfade
            // gesetzt (open() schlägt sonst fehl).
            erneuereOrdnerWatching()
            for fachId in fachIds { entmarkiereSync(fuer: fachId) }
        }
    }

    func syncFach(id: Int, onLine: @escaping (String) -> Void, completion: @escaping (String?) -> Void) {
        syncRunning = true
        markiereSyncLaeuft(fuer: id)
        Task {
            var fehler: String?
            do {
                try await engine.runAsync(syncArgumente(fachId: id), stdinText: stdinZugangsdaten(), onLine: onLine)
            } catch {
                fehler = error.localizedDescription
                errorMessage = fehler
            }
            syncRunning = false
            completion(fehler)
            benachrichtigeSync(id: id, fehler: fehler)
            if fehler == nil {
                letzterSyncInfo = "Letzter Sync: \(Self.jetztZeitString())"
                if let fach = faecher.first(where: { $0.id == id }) {
                    benachrichtigeBeiNeuenAbgaben(fach: fach)
                }
            }
            markeSyncBearbeitet()
            aktualisiereLeereFaecher()
            erneuereOrdnerWatching()
            entmarkiereSync(fuer: id)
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

    private func benachrichtigeSync(id: Int?, fehler: String?) {
        let name: String
        if let id, let fach = faecher.first(where: { $0.id == id }) {
            name = fach.name
        } else {
            name = "Alle Fächer"
        }
        if let fehler {
            Benachrichtigung.senden(titel: "Sync fehlgeschlagen", body: "\(name)\n\(fehler)")
        } else {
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

    // MARK: - Sync-Marker (externer Sync via LaunchAgent/Daemon)

    private var syncMarkerUrl: URL {
        engine.projectDir.appendingPathComponent("logs/letzter_sync.txt")
    }

    private func liesSyncMarker() -> String? {
        guard let s = try? String(contentsOf: syncMarkerUrl, encoding: .utf8) else { return nil }
        return s.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func startMarkerBeobachter() {
        let t = Timer(timeInterval: 15, repeats: true) { [weak self] _ in
            Task { @MainActor in
                self?.pruefeSyncMarker()
            }
        }
        RunLoop.main.add(t, forMode: .common)
        markerTimer = t
    }

    /// Fremder Sync erkannt → Übungsblätter scannen und neue Abgabetermine vorschlagen.
    private func pruefeSyncMarker() {
        guard let inhalt = liesSyncMarker() else { return }
        guard inhalt != bearbeiteterSyncMarker else { return }
        bearbeiteterSyncMarker = inhalt
        let zeit = inhalt.split(separator: " ").first.map(String.init) ?? "?"
        letzterSyncInfo = "Letzter Sync: \(zeit)"
        Benachrichtigung.logg("Externer Sync erkannt (Markierer \(inhalt)) – Scan startet")
        benachrichtigeBeiNeuenAbgaben(fuer: faecher)
        aktualisiereAutoInfo()
        aktualisiereLeereFaecher()
    }

    private func markeSyncBearbeitet() {
        bearbeiteterSyncMarker = liesSyncMarker()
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

    /// Stabiler Marker für einen Termin-Slot (z. B. "2026-09-08T21:57") – geteilt
    /// mit dem Python-Daemon (autosync.py/_erledigt_key).
    private func erledigtKey(_ datum: Date) -> String {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd'T'HH:mm"
        return f.string(from: datum)
    }

    /// Marker-Datei, die der Hintergrund-Daemon (autosync_daemon.py) vor einem
    /// Sync anlegt und nach Abschluss entfernt (`logs/running-<fach_id>`).
    private func runningMarker(fuer fachId: Int) -> URL {
        engine.projectDir.appendingPathComponent("logs/running-\(fachId)")
    }

    /// Solange dieser Marker existiert, synct die App das Fach gerade – der
    /// Daemon prüft ihn (logs/running-<id>, mtime < 1 h) und überspringt das
    /// Fach dann. So starten App und Daemon nie gleichzeitig run.py für dasselbe
    /// Fach (klare .part-Kollisionen und doppelte Synchronisation).
    private func markiereSyncLaeuft(fuer fachId: Int) {
        let url = runningMarker(fuer: fachId)
        try? FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try? Date().timeIntervalSince1970.description.write(to: url, atomically: true, encoding: .utf8)
    }

    private func entmarkiereSync(fuer fachId: Int) {
        try? FileManager.default.removeItem(at: runningMarker(fuer: fachId))
    }

    /// True, wenn der Daemon dieses Fach gerade (oder innerhalb der letzten
    /// Stunde) synchronisiert – dann nicht parallel einen zweiten Sync starten.
    private func daemonLaeuftFuer(fachId: Int) -> Bool {
        let url = runningMarker(fuer: fachId)
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: url.path),
              let mtime = (attrs[.modificationDate] as? Date)?.timeIntervalSince1970 else {
            return false
        }
        return Date().timeIntervalSince1970 - mtime < 3600
    }

    // MARK: - Globaler Sync-Mutex + 30s-Takt (geteilt mit dem Python-Daemon)
    //
    // Damit es NIE zwei Syncs gleichzeitig gibt – egal ob die App oder der
    // Daemon zuschlägt – wird ein globaler Lock (logs/.sync_lock) per atomarem
    // O_EXCL erzeugt. Solange er liegt, darf niemand einen weiteren Sync
    // starten. Zusätzlich hält eine Pacing-Datei den jüngsten Sync-Start fest;
    // sie garantiert, dass zwischen zwei Fächern (auch App↔Daemon) mindestens
    // 30 Sekunden liegen. Nach einem Absturz verfällt der Lock nach 15 min.
    private static let syncLockVeraltetSeit = 900.0
    private static let syncTaktSekunden = 30.0
    private static let syncLockDateFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd'T'HH:mm:ss"
        return f
    }()

    private var syncLockPfad: URL {
        engine.projectDir.appendingPathComponent("logs/.sync_lock")
    }
    private var syncPacePfad: URL {
        engine.projectDir.appendingPathComponent("logs/.autosync_pace.json")
    }

    private func sperreSync(fachId: Int) -> Bool {
        let pfad = syncLockPfad
        for _ in 0..<2 {
            if FileManager.default.fileExists(atPath: pfad.path) {
                if let attrs = try? FileManager.default.attributesOfItem(atPath: pfad.path),
                   let mtime = (attrs[.modificationDate] as? Date)?.timeIntervalSince1970,
                   Date().timeIntervalSince1970 - mtime < Self.syncLockVeraltetSeit {
                    return false
                }
                try? FileManager.default.removeItem(at: pfad)
            }
            let fd = open(pfad.path, O_CREAT | O_EXCL | O_WRONLY, 0o600)
            if fd >= 0 {
                let inhalt = "{\"pid\":\(ProcessInfo.processInfo.processIdentifier)," +
                             "\"fach\":\(fachId),\n" +
                             "\"start\":\"\(Self.syncLockDateFormatter.string(from: Date()))\"}\n"
                let data = Data(inhalt.utf8)
                _ = data.withUnsafeBytes { write(fd, $0.baseAddress, data.count) }
                close(fd)
                return true
            }
            if errno == EEXIST { return false }
        }
        return false
    }

    private func freigabeSync() {
        try? FileManager.default.removeItem(at: syncLockPfad)
    }

    /// Unter gehaltenem Lock: warten bis mindestens 30s seit dem letzten
    /// Sync-Start vergangen sind, dann den eigenen Start eintragen.
    private func warteTakt() async {
        while true {
            var rest = 0.0
            if let data = try? Data(contentsOf: syncPacePfad),
               let obj = try? JSONSerialization.jsonObject(with: data) as? [String: String],
               let letzterStr = obj["letzter_start"],
               let letzter = Self.syncLockDateFormatter.date(from: letzterStr) {
                rest = Self.syncTaktSekunden - Date().timeIntervalSince(letzter)
            }
            if rest <= 0 { break }
            try? await Task.sleep(nanoseconds: UInt64(rest * 1_000_000_000))
        }
        let obj = ["letzter_start": Self.syncLockDateFormatter.string(from: Date())]
        if let data = try? JSONSerialization.data(withJSONObject: obj) {
            try? data.write(to: syncPacePfad, options: .atomic)
        }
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
                // wird der Sync beim nächsten Lauf nachgeholt.
                if autoState[id] != erledigtKey(occ), !daemonLaeuftFuer(fachId: fach.id) {
                    return Kandidat(fach: fach, occ: occ)
                }
            }
            return nil
        }
        guard let kandidat = kandidaten.first else { return }
        // Globaler Sync-Mutex (App + Daemon teilen ihn): belegt → nächster
        // Timer-Durchlauf (30s) versucht es erneut. So starten nie zwei Fächer
        // gleichzeitig, egal wer sie anpackt.
        guard sperreSync(fachId: kandidat.fach.id) else { return }
        autoLaeuft = true
        autoState[String(kandidat.fach.id)] = erledigtKey(kandidat.occ)
        schreibeAutoState()
        Task { @MainActor in
            // 30s-Abstand zum letzten Sync-Start (anderer Prozess/anderes Fach).
            await warteTakt()
            syncFach(id: kandidat.fach.id, onLine: { _ in }, completion: { [weak self] fehler in
                guard let self else { return }
                self.autoLaeuft = false
                self.freigabeSync()
                if fehler != nil {
                    // Sync fehlgeschlagen (Netz, Session, Crash): Markierung zurücknehmen,
                    // damit das Fach beim nächsten Timer-Durchlauf erneut versucht wird.
                    // Kein sofortiger Neuaufruf – sonst Endlos-Spam solange der Fehler besteht.
                    self.leseAutoState()
                    self.autoState.removeValue(forKey: String(kandidat.fach.id))
                    self.schreibeAutoState()
                    return
                }
                // Nur bei Erfolg direkt das nächste fällige Fach abarbeiten.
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