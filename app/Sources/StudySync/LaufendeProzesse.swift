import Foundation

/// Buchhaltung über die gerade laufenden `run.py`-Kindprozesse.
///
/// Jeder Sync, jede Kursliste und jede Abgabe startet einen eigenen Python-
/// Prozess, der wiederum einen Playwright-Chromium aufmacht. `EngineClient`
/// registriert die Prozesse hier, damit die App sie beim Beenden wirklich
/// einsammeln kann. Ohne das bleiben Python und Chromium als Waisen zurück:
/// Sie halten Dateizugriffe und Netzwerkverbindungen offen und stören
/// Herunterfahren, Neustart und das nächste Starten der App.
final class LaufendeProzesse: @unchecked Sendable {
    static let shared = LaufendeProzesse()

    private let lock = NSLock()
    private var prozesse: [ObjectIdentifier: Process] = [:]

    private init() {}

    func registriere(_ proc: Process) {
        lock.lock()
        defer { lock.unlock() }
        prozesse[ObjectIdentifier(proc)] = proc
    }

    /// Prozess ist von selbst fertig (oder wurde gar nicht gestartet) – nicht
    /// mehr aufräumen.
    func abmelde(_ proc: Process) {
        lock.lock()
        defer { lock.unlock() }
        prozesse.removeValue(forKey: ObjectIdentifier(proc))
    }

    /// Beendet alle registrierten Prozesse. Bewusst ohne zu warten: das wird
    /// auch aus `applicationWillTerminate` heraus aufgerufen, und der Shutdown
    /// soll nicht deswegen hängen bleiben.
    func beendeAlle() {
        lock.lock()
        let liste = Array(prozesse.values)
        lock.unlock()

        for proc in liste where proc.isRunning {
            // Erst die eigenen Kinder (Playwright-Chromium) – sie würden sonst
            // verwaist, sobald der Python-Prozess stirbt. Dann Python selbst.
            beendeKinder(prozessID: proc.processIdentifier)
            proc.terminate()
        }
    }

    private func beendeKinder(prozessID pid: pid_t) {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/pkill")
        p.arguments = ["-TERM", "-P", String(pid)]
        p.standardOutput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        try? p.run()
        p.waitUntilExit()
    }
}
