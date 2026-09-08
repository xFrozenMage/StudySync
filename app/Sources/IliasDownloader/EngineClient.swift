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
        if let stdinText {
            inPipe.fileHandleForWriting.write(Data(stdinText.utf8))
        }
        inPipe.fileHandleForWriting.closeFile()

        let data = outPipe.fileHandleForReading.readDataToEndOfFile()
        proc.waitUntilExit()

        if let text = String(data: data, encoding: .utf8) {
            text.split(separator: "\n", omittingEmptySubsequences: false).forEach {
                onLine?(String($0))
            }
        }
        if proc.terminationStatus != 0 {
            throw EngineError.nonZero(String(data: data, encoding: .utf8) ?? "")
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