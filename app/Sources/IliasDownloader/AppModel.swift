import Foundation
import SwiftUI
import UserNotifications

@MainActor
final class AppModel: ObservableObject {
    @Published var faecher: [Fach] = []
    @Published var kurse: [Kurs] = []
    @Published var errorMessage: String?
    @Published var syncRunning = false
    @Published var autoSyncInfo: String = "Automatischer Sync nicht geplant"
    /// Steigt nach jeder Bestätigung/Vorschlags-Aktion – FachDetailView lädt dann neu.
    @Published var abgabenRevision = 0

    let engine = EngineClient(projectDir: EngineClient.defaultProjectDir)

    private var autoTimer: Timer?
    private var autoLaeuft = false
    private var autoState: [String: String] = [:]

    private let tage = [
        "sonntag", "montag", "dienstag", "mittwoch",
        "donnerstag", "freitag", "samstag",
    ]
    private let tageKurz = [
        "So", "Mo", "Di", "Mi", "Do", "Fr", "Sa",
    ]

    init() {
        reloadAll()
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
    }

    /// Scannt beim Start alle Fächer und schlägt unbestätigte Abgabetermine einmalig
    /// per Benachrichtigung mit "In Erinnerungen"-Aktion vor.
    private func vorschlageTermineFuerAlleFaecher() {
        let engine = self.engine
        let speicher = AbgabenSpeicher(projektDir: engine.projectDir)
        let faecher = self.faecher
        Task.detached(priority: .utility) {
            var vorschlaege: [(fach: Fach, termine: [Abgabetermin])] = []
            for fach in faecher {
                let fachOrdner = fachOrdnerFuer(fach, engine: engine)
                let termine = TerminExtraktor.extrahiereUebungen(in: fachOrdner.appendingPathComponent("Uebungen"))
                let bestaetigt = speicher.bestaetigteQuellen(fachId: fach.id)
                let offen = termine.filter { !bestaetigt.contains($0.quelle) }
                guard !offen.isEmpty else { continue }
                let fp = speicher.vorschlagsFingerprint(fachId: fach.id, termine: termine)
                guard speicher.markiereVorgeschlagen(fachId: fach.id, fingerprint: fp) else { continue }
                vorschlaege.append((fach, offen))
            }
            for (fach, offen) in vorschlaege {
                let zeilen = offen.prefix(4).map { "• \($0.titel)" }.joined(separator: "\n")
                let mehr = offen.count > 4 ? "\n… und \(offen.count - 4) weitere" : ""
                Benachrichtigung.sendeAbgabenVorschlag(
                    titel: "Abgabetermine gefunden",
                    body: "\(fach.name):\n\(zeilen)\(mehr)",
                    fachId: fach.id,
                    quellen: offen.map { $0.quelle }
                )
            }
        }
    }

    // MARK: - Abgabetermin-Vorschläge (aus Notification-Aktion / App)

    private func verarbeiteAbgabenAktion(_ response: UNNotificationResponse) {
        guard response.notification.request.content.categoryIdentifier == "ABGABEN" else { return }
        if response.actionIdentifier == "BESTAETIGEN" {
            let info = response.notification.request.content.userInfo
            if let fachId = info["fachId"] as? Int,
               let quellen = info["quellen"] as? [String] {
                bestaetigeAbgaben(fachId: fachId, quellen: quellen)
            }
        }
    }

    func bestaetigeAbgaben(fachId: Int, quellen: [String]) {
        let speicher = AbgabenSpeicher(projektDir: engine.projectDir)
        let ordner = fachOrdner(fachId: fachId)
        let name = faecher.first { $0.id == fachId }?.name ?? "Fach \(fachId)"
        let uebungen = ordner.appendingPathComponent("Uebungen")
        var termine = TerminExtraktor.extrahiereUebungen(in: uebungen)
        var betroffen = termine.filter { quellen.contains($0.quelle) }
        if betroffen.isEmpty {
            // Fallback: evtl. liegt der Ordner direkt anders – ganzes Fach durchsuchen.
            termine = TerminExtraktor.extrahiereUebungen(in: ordner)
            betroffen = termine.filter { quellen.contains($0.quelle) }
        }
        if betroffen.isEmpty {
            // Ohne erkennbaren Termin nur als "bestätigt" merken (kein Reminder möglich).
            for q in quellen { speicher.markiereBestaetigt(fachId: fachId, quelle: q) }
        }
        for termin in betroffen {
            speicher.markiereBestaetigt(fachId: fachId, quelle: termin.quelle)
            ErinnerungenStore.shared.bestaetige(
                termin: termin,
                fachName: name,
                hinweisDatum: "\(termin.datumKurz), \(termin.zeitKurz.isEmpty ? "ganztags" : termin.zeitKurz + " Uhr")"
            )
        }
        abgabenRevision += 1
    }

    private func fachOrdner(fachId: Int) -> URL {
        guard let fach = faecher.first(where: { $0.id == fachId }) else {
            return engine.projectDir.appendingPathComponent("downloads")
        }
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
        Task {
            do {
                try await engine.runAsync(arguments) { _ in }
                reloadAll()
                completion?()
            } catch {
                errorMessage = error.localizedDescription
            }
        }
    }

    func syncAlle(onLine: @escaping (String) -> Void, completion: @escaping () -> Void) {
        syncRunning = true
        Task {
            var fehler: String?
            do {
                try await engine.runAsync(["sync", "--faechtner"], onLine: onLine)
            } catch {
                fehler = error.localizedDescription
                errorMessage = fehler
            }
            syncRunning = false
            completion()
            benachrichtigeSync(id: nil, fehler: fehler)
            if fehler == nil {
                benachrichtigeBeiNeuenAbgaben(fuer: faecher)
            }
        }
    }

    func syncFach(id: Int, onLine: @escaping (String) -> Void, completion: @escaping () -> Void) {
        syncRunning = true
        Task {
            var fehler: String?
            do {
                try await engine.runAsync(["sync", "--faechtner", "--fach-id", "\(id)"], onLine: onLine)
            } catch {
                fehler = error.localizedDescription
                errorMessage = fehler
            }
            syncRunning = false
            completion()
            benachrichtigeSync(id: id, fehler: fehler)
            if fehler == nil, let fach = faecher.first(where: { $0.id == id }) {
                benachrichtigeBeiNeuenAbgaben(fach: fach)
            }
        }
    }

    /// Nach einem Sync: frische Übungsblätter scannen und bei neuen, noch unbestätigten
    /// Abgabeterminen benachrichtigen (Fingerprint-Dedupe: nur bei Änderung).
    private func benachrichtigeBeiNeuenAbgaben(fuer faecher: [Fach]) {
        for fach in faecher { benachrichtigeBeiNeuenAbgaben(fach: fach) }
    }

    private func benachrichtigeBeiNeuenAbgaben(fach: Fach) {
        let engine = engine
        let speicher = AbgabenSpeicher(projektDir: engine.projectDir)
        let ordner = fachOrdnerFuer(fach, engine: engine).appendingPathComponent("Uebungen")
        Task.detached(priority: .utility) {
            let termine = TerminExtraktor.extrahiereUebungen(in: ordner)
            let bestaetigt = speicher.bestaetigteQuellen(fachId: fach.id)
            let offen = termine.filter { !bestaetigt.contains($0.quelle) }
            guard !offen.isEmpty else { return }
            let fingerprint = speicher.vorschlagsFingerprint(fachId: fach.id, termine: termine)
            guard speicher.markiereVorgeschlagen(fachId: fach.id, fingerprint: fingerprint) else { return }
            let zeilen = offen.prefix(4).map { "• \($0.titel)" }.joined(separator: "\n")
            let mehr = offen.count > 4 ? "\n… und \(offen.count - 4) weitere" : ""
            Benachrichtigung.sendeAbgabenVorschlag(
                titel: "Abgabetermine gefunden",
                body: "\(fach.name):\n\(zeilen)\(mehr)",
                fachId: fach.id,
                quellen: offen.map { $0.quelle }
            )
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

    private func faelligeFaecher() -> [Fach] {
        let now = Date()
        let cal = Calendar.current
        let heute = tage[cal.component(.weekday, from: now) - 1]
        return faecher.compactMap { fach in
            guard let zeit = fach.plan[heute], !zeit.isEmpty else { return nil }
            let parts = zeit.split(separator: ":")
            let h = Int(parts.first ?? "0") ?? 0
            let m = Int(parts.count > 1 ? parts[1] : "0") ?? 0
            if let ziel = cal.date(bySettingHour: h, minute: m, second: 0, of: now), now >= ziel {
                return fach
            }
            return nil
        }
    }

    private func heuteKey() -> String {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd"
        return f.string(from: Date())
    }

    private func pruefeAutomatik() {
        guard !syncRunning && !autoLaeuft else { return }
        let heute = heuteKey()
        let kandidaten = faelligeFaecher().filter { autoState[String($0.id)] != heute }
        guard let fach = kandidaten.first else { return }
        autoLaeuft = true
        autoState[String(fach.id)] = heute
        schreibeAutoState()
        syncFach(id: fach.id, onLine: { _ in }, completion: { [weak self] in
            self?.autoLaeuft = false
            self?.pruefeAutomatik()
        })
    }

    func aktualisiereAutoInfo() {
        let jetzt = Date()
        let cal = Calendar.current
        let weekday = cal.component(.weekday, from: jetzt)
        var beste: (daysAhead: Int, minuteOfDay: Int)? = nil
        for fach in faecher {
            for (tag, zeit) in fach.plan where !zeit.isEmpty {
                let idx = tage.firstIndex(of: tag) ?? 0
                let daysAhead = (idx + 7 - weekday) % 7
                let parts = zeit.split(separator: ":")
                let minute = (Int(parts.first ?? "0") ?? 0) * 60 + (Int(parts.count > 1 ? parts[1] : "0") ?? 0)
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