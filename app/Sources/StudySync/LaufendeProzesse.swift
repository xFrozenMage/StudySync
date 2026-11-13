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

    func beendeKinder(prozessID pid: pid_t, erzwingen: Bool = false) {
        if erzwingen, let kinder = kindProzessIDs(von: pid) {
            // Vor dem Beenden des Elternprozesses erfassen, sonst werden die
            // Browser-Kinder umgehängt und sind nicht mehr zuordenbar. Nur
            // Nachkommen genau dieses Versuchs anfassen, nie andere Syncs.
            for kind in kinder.reversed() { kill(kind, SIGTERM) }
            if !kinder.isEmpty { usleep(150_000) }
            for kind in kinder.reversed() { kill(kind, SIGKILL) }
            return
        }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/pkill")
        p.arguments = [erzwingen ? "-KILL" : "-TERM", "-P", String(pid)]
        p.standardOutput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        try? p.run()
        // Bug 117: pkill ist normalerweise sofort fertig – aber ein hängender
        // Aufruf darf den Main-Thread beim Beenden nicht blockieren. Deshalb
        // höchstens kurz warten (2 s) und dann hart abbrechen; die Signale
        // sind dann längst raus.
        let deadline = Date().addingTimeInterval(2.0)
        while p.isRunning && Date() < deadline {
            usleep(20_000)
        }
        if p.isRunning {
            p.terminate()
        }
    }

    private func kindProzessIDs(von wurzel: pid_t) -> [pid_t]? {
        // Eine temporäre Datei statt Pipe verhindert, dass eine große
        // Prozesstabelle den ps-Prozess beim Schreiben blockiert.
        let datei = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        guard FileManager.default.createFile(atPath: datei.path, contents: nil) else { return nil }
        defer { try? FileManager.default.removeItem(at: datei) }
        guard let ausgabe = try? FileHandle(forWritingTo: datei) else { return nil }
        defer { try? ausgabe.close() }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/ps")
        p.arguments = ["-axo", "pid=,ppid="]
        p.standardOutput = ausgabe
        p.standardError = FileHandle.nullDevice
        do { try p.run() } catch { return nil }
        let ende = Date().addingTimeInterval(2)
        while p.isRunning && Date() < ende { usleep(20_000) }
        if p.isRunning {
            kill(p.processIdentifier, SIGKILL)
            p.waitUntilExit()
            return nil
        }
        guard p.terminationStatus == 0, let text = try? String(contentsOf: datei, encoding: .utf8) else { return nil }
        var tabelle: [pid_t: [pid_t]] = [:]
        for zeile in text.split(separator: "\n") {
            let zahlen = zeile.split(whereSeparator: \.isWhitespace).compactMap { pid_t($0) }
            if zahlen.count == 2 { tabelle[zahlen[1], default: []].append(zahlen[0]) }
        }
        var ergebnis: [pid_t] = []
        var offen = [wurzel]
        var gesehen: Set<pid_t> = [wurzel]
        while let eltern = offen.popLast() {
            for kind in tabelle[eltern] ?? [] where gesehen.insert(kind).inserted {
                ergebnis.append(kind)
                offen.append(kind)
            }
        }
        return ergebnis
    }
}
