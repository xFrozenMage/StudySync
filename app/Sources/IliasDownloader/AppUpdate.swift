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
        guard info.ok else { return }
        anzahlNeueCommits = info.anzahl
        meldung = info.meldung
        verfuegbar = info.anzahl > 0 && !(info.meldung ?? "").isEmpty
        NotificationCenter.default.post(name: .updateStatusGeaendert, object: nil)
    }

    /// Startet das Update als getrennten Shell-Prozess (nohup-artig), damit
    /// der laufende App-Prozess – der von der Shell per `pkill` beendet wird –
    /// den Vorgang nicht mit abwürgt: Pull → Build (build_app.sh) → Neustart.
    func ladeHerunterUndStarteNeu() {
        let repo = Selbst.projektOrdner()
        let escRepo = repo.replacingOccurrences(of: "\"", with: "\\\"")
        let script = """
        cd "\(escRepo)" && { \
        echo "== $(date +%H:%M:%S) Update gestartet ==" && \
        /usr/bin/git pull --ff-only origin main && \
        { echo "== $(date +%H:%M:%S) Pull ok, baue neu …" && \
        bash app/build_app.sh && \
        { echo "== $(date +%H:%M:%S) Build ok, alte App beenden …" && \
        pkill -x IliasDownloader; echo "== $(date +%H:%M:%S) pkill exit=$? ==" && \
        sleep 2 && open "/Applications/IliasDownloader.app" ; \
        echo "== $(date +%H:%M:%S) Neustart angestoßen ==" ; } ; } ; \
        } > /tmp/ilias-update.log 2>&1
        """
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/bash")
        p.arguments = ["-lc", script]
        do {
            try p.run()
            // bewusst NICHT warten – pkill beendet diesen Prozess gerade selbst.
        } catch {
            Benachrichtigung.logg("AppUpdate-Start fehlgeschlagen: \(error.localizedDescription)")
        }
    }

    /// Die Formel „/usr/bin/git -C <repo> …“ steht hier zentral, damit wir in
    /// `pruefe` und `ladeHerunterUndStarteNeu` dieselben Befehle nutzen.
    fileprivate enum Selbst {
        static func projektOrdner() -> String {
            EngineClient.defaultProjectDir.path
        }
    }
}

/// Ergebnis einer git-Prüfung (pure Helfer, auf Hintergrund-Thread).
struct GitUpdateInfo {
    /// true, wenn die Prüfung zu einem Ergebnis kam (fetch + Vergleich ok).
    var ok = false
    var anzahl = 0
    var meldung: String?

    static func pruefe(repo: String) -> GitUpdateInfo {
        var info = GitUpdateInfo()
        // Ohne erfolgreichen fetch nichts vergleichen (offline → ok=false).
        guard git(repo, "fetch", "--quiet", "origin") != nil else { return info }
        guard let lokal = git(repo, "rev-parse", "HEAD"),
              let remote = git(repo, "rev-parse", "origin/main") else {
            info.ok = true
            return info
        }
        info.ok = true
        guard lokal != remote else { return info }
        guard let nStr = git(repo, "rev-list", "--count", "HEAD..origin/main"),
              let n = Int(nStr) else { return info }
        info.anzahl = n
        info.meldung = git(repo, "log", "-1", "--format=%s", "origin/main")
        return info
    }

    /// Führt ein git-Kommando aus; Rückgabe stdout (getrimmt) bei Erfolg, sonst nil.
    /// Timeout 45 s, damit ein hängendes git fetch uns nicht blockiert.
    static func git(_ repo: String, _ args: String...) -> String? {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/git")
        p.arguments = ["-C", repo] + args
        let out = Pipe()
        p.standardOutput = out
        p.standardError = Pipe()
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
        let data = out.fileHandleForReading.readDataToEndOfFile()
        guard let text = String(data: data, encoding: .utf8) else { return nil }
        return text.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}