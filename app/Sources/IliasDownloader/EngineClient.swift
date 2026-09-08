import Foundation

/// Startet run.py als Subprozess und liefert stdout als String.
struct EngineClient {
    let projectDir: URL

    /// Projektordner: aus Info.plist (vom Build-Skript gesetzt) oder Standardpfad.
    static var defaultProjectDir: URL {
        if let p = Bundle.main.object(forInfoDictionaryKey: "ILIASProjectDir") as? String {
            return URL(fileURLWithPath: p)
        }
        let home = FileManager.default.homeDirectoryForCurrentUser
        return home.appendingPathComponent("Desktop/Ilias letzter versuch")
    }

    var python: URL { projectDir.appendingPathComponent("venv/bin/python") }
    var runPy: URL { projectDir.appendingPathComponent("run.py") }
    var configUrl: URL { projectDir.appendingPathComponent("config.json") }

    func runAsync(_ arguments: [String], stdinText: String? = nil, onLine: @escaping (String) -> Void) async throws {
        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
            DispatchQueue.global().async {
                do {
                    try run(arguments, stdinText: stdinText) { zeile in
                        // onLine berührt UI-State => immer auf dem Main-Thread ankommen lassen.
                        DispatchQueue.main.async { onLine(zeile) }
                    }
                    cont.resume()
                } catch {
                    cont.resume(throwing: error)
                }
            }
        }
    }

    /// Synchron (auf Hintergrund-Thread), liest config.json zurück.
    func run(_ arguments: [String], stdinText: String? = nil, onLine: ((String) -> Void)? = nil) throws {
        let proc = Process()
        proc.executableURL = python
        proc.arguments = [runPy.path] + arguments
        proc.currentDirectoryURL = projectDir

        let outPipe = Pipe()
        proc.standardOutput = outPipe
        proc.standardError = outPipe

        // Zugangsdaten (Auto-Login) nur über stdin übergeben – niemals als Argument.
        let inPipe = Pipe()
        proc.standardInput = inPipe

        try proc.run()

        // Zugangsdaten (Auto-Login) nur über stdin übergeben – niemals als Argument.
        if let stdinText {
            inPipe.fileHandleForWriting.write(Data(stdinText.utf8))
        }
        inPipe.fileHandleForWriting.closeFile()

        // Zeilen asynchron an `onLine` reichen, während der Prozess noch läuft
        // (readabilityHandler), statt erst nach dem Ende zu blockieren. Unfertige
        // Teile gepuffert. Der Handler läuft auf einem Hintergrund-Thread; Caller,
        // die UI-State anfassen, müssen selbst auf den Main-Thread kommen (siehe runAsync).
        let out = outPipe.fileHandleForReading
        var puffer: String = ""
        var kompletteAusgabe: String = ""
        let lock = NSLock()
        out.readabilityHandler = { handle in
            let data = handle.availableData
            guard !data.isEmpty else { return }
            lock.lock()
            guard let neu = String(bytes: data, encoding: .utf8) else {
                lock.unlock()
                return
            }
            puffer += neu
            kompletteAusgabe += neu
            var start = puffer.startIndex
            while let nl = puffer[start...].firstIndex(of: "\n") {
                let zeile = String(puffer[start..<nl])
                start = puffer.index(after: nl)
                onLine?(zeile.hasSuffix("\r") ? String(zeile.dropLast()) : zeile)
            }
            if start != puffer.startIndex {
                puffer.removeSubrange(puffer.startIndex..<start)
            }
            lock.unlock()
        }

        proc.waitUntilExit()
        out.readabilityHandler = nil

        // Nach dem Abmelden des Handlers könnte noch Text im Kernel-Pipe-Puffer
        // liegen (letzte Ausgabe direkt vor Prozess-Ende, z.B. Traceback). Synchron
        // bis EOF nachlesen, sonst geht der Schluss verloren. Blockiert nur kurz,
        // da der Prozess bereits beendet ist (EOF erreicht).
        lock.lock()
        let restDaten = out.readDataToEndOfFile()
        if !restDaten.isEmpty, let neu = String(bytes: restDaten, encoding: .utf8) {
            puffer += neu
            kompletteAusgabe += neu
        }

        var start = puffer.startIndex
        while let nl = puffer[start...].firstIndex(of: "\n") {
            let zeile = String(puffer[start..<nl])
            start = puffer.index(after: nl)
            onLine?(zeile.hasSuffix("\r") ? String(zeile.dropLast()) : zeile)
        }
        if start != puffer.startIndex {
            puffer.removeSubrange(puffer.startIndex..<start)
        }
        let rest = puffer
        lock.unlock()
        if !rest.isEmpty {
            onLine?(rest)
        }

        if proc.terminationStatus != 0 {
            throw EngineError.nonZero(kompletteAusgabe)
        }
    }

    func loadConfig() throws -> Konfig {
        guard FileManager.default.fileExists(atPath: configUrl.path) else {
            return Konfig(
                selected_courses: nil,
                download_dir: projectDir.appendingPathComponent("downloads").path,
                fach: [],
                kurse: []
            )
        }
        let data = try Data(contentsOf: configUrl)
        return try JSONDecoder().decode(Konfig.self, from: data)
    }
}

enum EngineError: LocalizedError {
    case nonZero(String)

    var errorDescription: String? {
        switch self {
        case .nonZero(let out): return "run.py beendete mit Fehler:\n\(out)"
        }
    }
}