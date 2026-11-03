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
        guard info.ok else {
            if info.keinGitRepo {
                keinGitRepo = true
                NotificationCenter.default.post(name: .updateStatusGeaendert, object: nil)
            }
            return
        }
        keinGitRepo = false
        anzahlNeueCommits = info.anzahl
        meldung = info.meldung
        verfuegbar = info.anzahl > 0 && !(info.meldung ?? "").isEmpty
        NotificationCenter.default.post(name: .updateStatusGeaendert, object: nil)
    }

    /// Startet das Update als getrennten Shell-Prozess (nohup-artig), damit
    /// der laufende App-Prozess – der von der Shell per `pkill` beendet wird –
    /// den Vorgang nicht mit abwürgt.
    ///
    /// Ablauf: config.json sichern → `git pull --ff-only` → Build
    /// (build_app.sh) → pkill (alte App) → Neustart → Health-Check. JEDER
    /// Fehlschlag stellt das Repo auf den vorherigen Commit zurück (Rollback);
    /// schlägt der Self-Health-Check nach dem Neustart fehl, wird ebenso
    /// zurückgesetzt, neu gebaut und neu gestartet. Das Endergebnis landet als
    /// Marker unter `UpdateStatus.pfad`, den die App beim nächsten Start liest
    /// und dem Nutzer als Benachrichtigung zeigt.
    func ladeHerunterUndStarteNeu() {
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
        let script = """
        # REPO/STATUS/SHUTDOWN kommen aus der Umgebung (Bug 78).
        LOG="/tmp/studysync-update.log"
        {
          mkdir -p "$(dirname "$STATUS")"
          ALTER_COMMIT="$(/usr/bin/git -C "$REPO" rev-parse HEAD 2>/dev/null || echo unbekannt)"
          ROLLBACK=0
          echo "== $(date +%H:%M:%S) Update gestartet, Rollback-Punkt: $ALTER_COMMIT =="
          # E: config.json VOR allem anderen sichern (Fächerliste ist unersetzbar).
          if [ -f "$REPO/config.json" ]; then
            cp "$REPO/config.json" "$REPO/config.json.bak-$(date +%Y%m%d-%H%M%S)"
            echo "== $(date +%H:%M:%S) config.json gesichert =="
          fi
          ZIEL="/Applications/StudySync.app"
          [ -d "$ZIEL" ] || ZIEL="$HOME/Applications/StudySync.app"
          if /usr/bin/git -C "$REPO" pull --ff-only origin main; then
            echo "== $(date +%H:%M:%S) Pull ok, baue neu …"
          else
            echo "== $(date +%H:%M:%S) PULL FEHLGESCHLAGEN (Netz oder lokale Änderungen) =="
            ROLLBACK=1
          fi
          if [ "$ROLLBACK" = 0 ]; then
            if bash "$REPO/app/build_app.sh"; then
              echo "== $(date +%H:%M:%S) Build ok, alte App beenden …"
              # Läuft der Mac gerade herunter oder startet neu? Dann die App
              # weder beenden noch wieder aufstarten – sonst steht sie mitten
              # im Shutdown nochmal auf. Der neue Stand ist installiert und
              # kommt beim nächsten Anmelden automatisch zum Tragen.
              if [ -f "$SHUTDOWN" ]; then
                echo "== $(date +%H:%M:%S) HERUNTERFAHREN läuft – kein App-Neustart =="
                printf '{"status":"ok","zeit":"%s","meldung":"Update installiert, aber nicht neu gestartet – der Mac fuhr gerade herunter. StudySync startet beim nächsten Anmelden mit dem neuen Stand."}' "$(date -u +%Y-%m-%dT%H:%M:%SZ)" > "$STATUS"
                exit 0
              fi
              # Bug 86: Erst die Alt-Instanz erfassen, dann beenden und auf
              # ihr tatsächliches Ende warten – sonst meldet der Health-Check
              # weiter unten einen Prozess, der nur das Beiben verzögert.
              ALT_PIDS="$(pgrep -x StudySync | tr '\n' ' ')"
              pkill -x StudySync || true
              echo "== $(date +%H:%M:%S) pkill exit=$? (Alt: $ALT_PIDS) =="
              for _ in $(seq 1 20); do
                pgrep -x StudySync >/dev/null || break
                sleep 0.5
              done
              if pgrep -x StudySync >/dev/null; then
                echo "== $(date +%H:%M:%S) Alt-Instanz hängt noch – pkill -9 =="
                pkill -9 -x StudySync || true
                sleep 1
              fi
              open "$ZIEL"
              echo "== $(date +%H:%M:%S) Neustart angestoßen ($ZIEL) =="
            else
              echo "== $(date +%H:%M:%S) BUILD FEHLGESCHLAGEN =="
              ROLLBACK=1
            fi
          fi
          if [ "$ROLLBACK" = 1 ]; then
            echo "== $(date +%H:%M:%S) FEHLGESCHLAGEN, rolle zurück auf $ALTER_COMMIT =="
            if /usr/bin/git -C "$REPO" reset --hard "$ALTER_COMMIT"; then
              echo "== Zurückgesetzt auf $ALTER_COMMIT =="
            else
              echo "== ROLLBACK FEHLGESCHLAGEN – Repo-Zustand bitte manuell prüfen =="
            fi
            printf '{"status":"fehlgeschlagen","zeit":"%s","meldung":"Update fehlgeschlagen – auf den vorherigen Stand zurückgesetzt. Details: /tmp/studysync-update.log"}' "$(date -u +%Y-%m-%dT%H:%M:%SZ)" > "$STATUS"
            exit 1
          fi
          echo "== $(date +%H:%M:%S) Health-Check …"
          sleep 5
          # Bug 86: Nicht irgendein StudySync-Prozess zählt, sondern ein
          # NEUER – ein Prozess der Alt-Instanz, der das Beenden verzögert
          # hat, darf den Health-Check nicht fälschlich grün machen.
          NEUER_PID=""
          for pid in $(pgrep -x StudySync); do
            case " $ALT_PIDS " in
              *" $pid "*) ;;
              *) NEUER_PID="$pid"; break ;;
            esac
          done
          if [ -n "$NEUER_PID" ]; then
            echo "== Health-Check ok (neue PID $NEUER_PID), Update abgeschlossen =="
            NEUER_COMMIT="$(/usr/bin/git -C "$REPO" rev-parse --short HEAD)"
            printf '{"status":"ok","zeit":"%s","meldung":"Update auf Commit %s erfolgreich installiert."}' "$(date -u +%Y-%m-%dT%H:%M:%SZ)" "$NEUER_COMMIT" > "$STATUS"
          else
            echo "== $(date +%H:%M:%S) App nach Neustart NICHT gestartet – selbstheilender Rollback =="
            /usr/bin/git -C "$REPO" reset --hard "$ALTER_COMMIT" || true
            bash "$REPO/app/build_app.sh" || true
            pkill -x StudySync || true
            sleep 2
            open "$ZIEL" || true
            printf '{"status":"fehlgeschlagen","zeit":"%s","meldung":"App startete nach dem Update nicht – alter Stand wiederhergestellt. Details: /tmp/studysync-update.log"}' "$(date -u +%Y-%m-%dT%H:%M:%SZ)" > "$STATUS"
          fi
        } > "$LOG" 2>&1
        """
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/bash")
        p.arguments = ["-lc", script]
        p.environment = umgebung
        do {
            try p.run()
            // bewusst NICHT warten – pkill beendet diesen Prozess gerade selbst.
        } catch {
            Benachrichtigung.logg("AppUpdate-Start fehlgeschlagen: \(error.localizedDescription)")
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
        let data = out.fileHandleForReading.readDataToEndOfFile()
        guard let text = String(data: data, encoding: .utf8) else { return nil }
        return text.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}