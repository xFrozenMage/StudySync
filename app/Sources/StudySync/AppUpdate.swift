import AppKit
import Foundation

/// Prüft gegen das git-Repository (Projektordner) auf ein neues App-Update.
///
/// Ablauf: `git fetch origin` → lokales `HEAD` mit `origin/main` vergleichen.
/// Ist origin/main weiter, gelten die Anzahl neuer Commits und die letzte
/// Commit-Meldung als „Update verfügbar“. Das Update selbst holt den neuen
/// Stand, baut die App neu (build_app.sh) und startet sie neu.
@MainActor
final class AppUpdate {
    static let shared = AppUpdate()

    /// true, sobald ein frisches `origin/main` vorliegt.
    private(set) var verfuegbar = false
    /// Anzahl Commits, die vor Ort fehlen.
    private(set) var anzahlNeueCommits = 0
    /// Betreff der letzten Commit-Meldung („git message“) auf origin/main.
    private(set) var meldung: String?
    /// true, wenn der Projektordner kein .git hat (z. B. ZIP-Download von GitHub).
    private(set) var keinGitRepo = false
    private(set) var pruefungFehlgeschlagen = false
    private(set) var laeuft = false
    private(set) var blockiert = false
    private var updateProzess: Process?

    private var letztePruefung: Date?
    private let mindestAbstand: TimeInterval = 5 * 60

    /// Prüft einmal (mind. 5 min Abstand), auf dem Hintergrund.
    func pruefe(force: Bool = false) {
        if !force, let letzte = letztePruefung,
           Date().timeIntervalSince(letzte) < mindestAbstand {
            return
        }
        letztePruefung = Date()
        let repo = Selbst.projektOrdner()
        Task.detached(priority: .utility) {
            let info = GitUpdateInfo.pruefe(repo: repo)
            await MainActor.run {
                AppUpdate.shared.verarbeitet(info: info)
            }
        }
    }

    /// Frisches Ergebnis übernehmen. Bei git-Fehler (z. B. offline) wird der
    /// bisherige Zustand bewusst NICHT angetastet – sonst verschwände ein
    /// erkanntes Update einfach, nur weil gerade kein Netz da ist.
    private func verarbeitet(info: GitUpdateInfo) {
        keinGitRepo = info.keinGitRepo
        pruefungFehlgeschlagen = !info.ok && !info.keinGitRepo
        guard info.ok else {
            NotificationCenter.default.post(name: .updateStatusGeaendert, object: nil)
            return
        }
        blockiert = info.blockiert
        anzahlNeueCommits = info.anzahl
        meldung = info.meldung
        verfuegbar = info.anzahl > 0 && !(info.meldung ?? "").isEmpty
        NotificationCenter.default.post(name: .updateStatusGeaendert, object: nil)
    }

    /// Startet das Update als getrennten Shell-Prozess (nohup-artig), damit
    /// der laufende App-Prozess – der von der Shell per `pkill` beendet wird –
    /// den Vorgang nicht mit abwürgt.
    ///
    /// Der Hilfsprozess baut und verifiziert das neue Paket in einer separaten Arbeitskopie.
    func ladeHerunterUndStarteNeu() {
        guard !laeuft else { return }
        let repo = Selbst.projektOrdner()
        let statusPfad = UpdateStatus.pfad.path
        let shutdownPfad = ShutdownMarke.pfad.path
        // Bug 78: Die Pfade dürfen NICHT in den Bash-String interpoliert
        // werden – ein Pfad mit `$` oder Backticks wäre Command Injection
        // gewesen (das Escapen gegen " hilft dagegen nicht). Sie laufen als
        // Umgebungsvariablen über Process.environment, das Skript referenziert
        // sie nur noch als "$REPO"/"$STATUS"/"$SHUTDOWN".
        var umgebung = ProcessInfo.processInfo.environment
        umgebung["REPO"] = repo
        umgebung["STATUS"] = statusPfad
        umgebung["SHUTDOWN"] = shutdownPfad
        umgebung["TARGET"] = Bundle.main.bundleURL.path
        let p = Process()
        p.executableURL = URL(fileURLWithPath: repo).appendingPathComponent("venv/bin/python")
        p.arguments = [URL(fileURLWithPath: repo).appendingPathComponent("app/update_app.py").path]
        p.environment = umgebung
        p.terminationHandler = { _ in
            Task { @MainActor in
                self.updateProzess = nil
                self.laeuft = false
                self.zeigeStatusBeimStart()
                NotificationCenter.default.post(name: .updateStatusGeaendert, object: nil)
            }
        }
        do {
            try p.run()
            updateProzess = p
            laeuft = true
            NotificationCenter.default.post(name: .updateStatusGeaendert, object: nil)
        } catch {
            Benachrichtigung.senden(titel: "Update fehlgeschlagen", body: error.localizedDescription)
        }
    }

    /// Liest die Update-Status-Marker-Datei nach einem Selbstupdate und zeigt
    /// das Ergebnis als Benachrichtigung an. Die Datei wird danach gelöscht,
    /// damit die Meldung nur einmal erscheint.
    func zeigeStatusBeimStart() {
        guard let status = UpdateStatus.lesen() else { return }
        UpdateStatus.loeschen()
        let erfolgreich = status.status == "ok"
        Benachrichtigung.logg("Update-Status beim Start: \(status.status) – \(status.meldung)")
        // „App-Update-Meldungen“ sind bewusst nicht abschaltbar – Installations-
        // und Fehlerstatus sollen immer gemeldet werden.
        Benachrichtigung.senden(
            titel: erfolgreich ? "Update installiert" : "Update fehlgeschlagen",
            body: status.meldung
        )
    }

    /// Die Formel „/usr/bin/git -C <repo> …“ steht hier zentral, damit wir in
    /// `pruefe` und `ladeHerunterUndStarteNeu` dieselben Befehle nutzen.
    fileprivate enum Selbst {
        static func projektOrdner() -> String {
            EngineClient.defaultProjectDir.path
        }
    }
}

/// Ergebnis eines Selbstupdates, das die App beim nächsten Start liest.
///
/// Wird vom Update-Skript in `~/Library/Application Support/StudySync/
/// update_status.json` geschrieben (Erfolg oder Fehlschlag + Meldedung) und
/// hier beim Start ausgelesen und als Benachrichtigung angezeigt – damit ein
/// fehlgeschlagenes Update nicht nur im /tmp-Log versackt.
struct UpdateStatus: Codable {
    var status: String
    var zeit: String
    var meldung: String

    static var pfad: URL {
        let appSupport = FileManager.default.urls(
            for: .applicationSupportDirectory, in: .userDomainMask
        ).first!
        return appSupport
            .appendingPathComponent("StudySync", isDirectory: true)
            .appendingPathComponent("update_status.json")
    }

    static func lesen() -> UpdateStatus? {
        guard let data = try? Data(contentsOf: pfad) else { return nil }
        return try? JSONDecoder().decode(UpdateStatus.self, from: data)
    }

    static func loeschen() {
        try? FileManager.default.removeItem(at: pfad)
    }
}

/// Ergebnis einer git-Prüfung (pure Helfer, auf Hintergrund-Thread).
struct GitUpdateInfo {
    /// true, wenn die Prüfung zu einem Ergebnis kam (fetch + Vergleich ok).
    var ok = false
    var anzahl = 0
    var blockiert = false
    var meldung: String?
    /// true, wenn im Projektordner kein .git-Verzeichnis liegt.
    var keinGitRepo = false

    static func pruefe(repo: String) -> GitUpdateInfo {
        var info = GitUpdateInfo()
        guard FileManager.default.fileExists(atPath: repo + "/.git") else {
            info.keinGitRepo = true
            return info
        }
        // Ohne erfolgreichen fetch nichts vergleichen (offline → ok=false).
        guard git(repo, "fetch", "--quiet", "origin") != nil else { return info }
        guard let lokal = git(repo, "rev-parse", "HEAD"),
              let remote = git(repo, "rev-parse", "origin/main") else {
            return info
        }
        guard let zweig = git(repo, "rev-parse", "--abbrev-ref", "HEAD"),
              let status = git(repo, "status", "--porcelain", "--untracked-files=no"),
              let vergleich = git(repo, "rev-list", "--left-right", "--count", "\(lokal)...\(remote)")
        else { return info }
        let zahlen = vergleich.split(whereSeparator: \.isWhitespace).compactMap { Int($0) }
        guard zahlen.count == 2 else { return info }
        info.ok = true
        guard zahlen[1] > 0 else { return info }
        guard zweig == "main", status.isEmpty, zahlen[0] == 0 else {
            info.blockiert = true
            return info
        }
        info.anzahl = zahlen[1]
        info.meldung = git(repo, "log", "-1", "--format=%s", remote)
        info.ok = info.meldung != nil
        return info
    }

    /// Führt ein git-Kommando aus; Rückgabe stdout (getrimmt) bei Erfolg, sonst nil.
    /// Timeout 45 s, damit ein hängendes git fetch uns nicht blockiert.
    static func git(_ repo: String, _ args: String...) -> String? {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/git")
        p.arguments = ["-C", repo] + args
        // Die Ausgabe kann größer als eine Pipe werden, etwa bei vielen lokalen Änderungen.
        let datei = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        guard FileManager.default.createFile(atPath: datei.path, contents: nil, attributes: [.posixPermissions: 0o600]),
              let out = try? FileHandle(forUpdating: datei) else { return nil }
        defer {
            try? out.close()
            try? FileManager.default.removeItem(at: datei)
        }
        p.standardOutput = out
        // Bug 87: Die stderr-Pipe wurde nie entleert – bei genug Ausgabe
        // (z. B. git-Versionshinweisen oder Hook-Warnungen) blockiert der
        // Prozess im Full-Pipe-Deadlock. stderr wird hier nicht gebraucht,
        // also direkt auf /dev/null leiten.
        p.standardError = FileHandle.nullDevice
        do { try p.run() } catch { return nil }

        let deadline = Date().addingTimeInterval(45)
        while p.isRunning {
            if Date() > deadline {
                p.terminate()
                return nil
            }
            usleep(50_000)
        }
        p.waitUntilExit()
        guard p.terminationStatus == 0 else { return nil }
        try? out.seek(toOffset: 0)
        let data = out.readDataToEndOfFile()
        guard let text = String(data: data, encoding: .utf8) else { return nil }
        return text.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}