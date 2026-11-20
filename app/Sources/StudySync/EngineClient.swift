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
        // Nur Fallback, wenn der Bundle-Pfad fehlt (z.B. direktes Ausführen).
        return home.appendingPathComponent("Desktop/StudySync")
    }

    var python: URL { projectDir.appendingPathComponent("venv/bin/python") }
    var runPy: URL { projectDir.appendingPathComponent("run.py") }
    var configUrl: URL { projectDir.appendingPathComponent("config.json") }

    /// Startet run.py und liefert Zeile für Zeile den Output.
    ///
    /// Zustellung auf dem Main-Thread während des Laufs. Die Fortsetzung wird
    /// hinter der letzten Zeile eingereiht: Bei Rückkehr sind alle Zeilen da.
    func runAsync(_ arguments: [String], stdinText: String? = nil, abbruch: EngineAbbruch? = nil,
                  onLine: @escaping (String) -> Void) async throws {
        // Bug 74: Früher wurde erst die komplette Ausgabe abgewartet und dann
        // alles auf einmal weitergegeben. `run` liefert die Zeilen aber ohnehin
        // schon während der Prozess läuft (readabilityHandler) – also direkt
        // durchreichen, damit Fortschrittsmeldungen lebendig wirken.
        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
            DispatchQueue.global().async {
                do {
                    _ = try run(arguments, stdinText: stdinText, onLine: { line in
                        DispatchQueue.main.async { onLine(line) }
                    }, abbruch: abbruch)
                    // Hinter allen zuvor eingereihten Zeilen zustellen, damit
                    // der Abschluss keine Fortschritts-/Dateimeldung überholt.
                    DispatchQueue.main.async { cont.resume() }
                } catch {
                    DispatchQueue.main.async { cont.resume(throwing: error) }
                }
            }
        }
    }

    /// Wie `runAsync`, liefert aber die **vollständige** Ausgabe als String.
    ///
    /// Das ist die Form, die `holeJSON` braucht: Sie darf nicht auf zeilenweise
    /// Zustellung warten, weil die Antwort genau dann schon fertig ist, wenn der
    /// Prozess beendet ist.
    func runAsyncSammleAusgabe(_ arguments: [String],
                               stdinText: String? = nil) async throws -> String {
        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<String, Error>) in
            DispatchQueue.global().async {
                do {
                    // onLine bleibt hier leer: gesammelt wird in `run` ohnehin,
                    // und jede Zeile extra zu spiegeln wäre doppelte Arbeit.
                    let ausgabe = try run(arguments, stdinText: stdinText) { _ in }
                    cont.resume(returning: ausgabe)
                } catch {
                    cont.resume(throwing: error)
                }
            }
        }
    }

    /// Synchron (auf Hintergrund-Thread), liest config.json zurück.
    ///
    /// Liefert die vollständige Ausgabe zurück – siehe `runAsyncSammleAusgabe`.
    @discardableResult
    func run(_ arguments: [String], stdinText: String? = nil, onLine: ((String) -> Void)? = nil,
             timeout: TimeInterval = 7200, abbruch: EngineAbbruch? = nil) throws -> String {
        try Self.mitStartWiederholung {
            try abbruch?.pruefe()
            // Tatsächlich öffnen statt fileExists/isReadableFile: Nur so prüft
            // macOS den Dokumente-Zugriff im Kontext der nativen App, bevor
            // der Interpreter schon beim Einlesen von pyvenv.cfg abstürzt.
            for datei in [projectDir.appendingPathComponent("venv/pyvenv.cfg"), runPy] {
                do {
                    let handle = try FileHandle(forReadingFrom: datei)
                    defer { try? handle.close() }
                    _ = try handle.read(upToCount: 1)
                } catch {
                    guard Self.istZugriffsfehler(error) else { throw error }
                    throw EngineError.projektZugriff(datei.path)
                }
            }
            return try runEinmal(arguments, stdinText: stdinText, onLine: onLine, timeout: timeout, abbruch: abbruch)
        }
    }

    /// Ausschließlich Fehler VOR Ausführung von run.py wiederholen. Ein Sync
    /// oder Upload, der bereits angefangen hat, darf nie doppelt laufen.
    static func mitStartWiederholung<T>(warte: (TimeInterval) -> Void = Thread.sleep(forTimeInterval:),
                                        aktion: () throws -> T) throws -> T {
        for versuch in 0...3 {
            do { return try aktion() }
            catch {
                let wiederholen: Bool
                switch error {
                case EngineError.projektZugriff: wiederholen = true
                case EngineError.nonZero(let ausgabe):
                    wiederholen = istPythonStartZugriffsfehler(ausgabe)
                default: wiederholen = false
                }
                guard wiederholen else { throw error }
                guard versuch < 3 else {
                    if case EngineError.nonZero = error {
                        throw EngineError.projektZugriff("venv/pyvenv.cfg")
                    }
                    throw error
                }
                warte([0.5, 1.0, 2.0][versuch])
            }
        }
        preconditionFailure("Alle Versuche liefern einen Wert oder werfen einen Fehler")
    }

    static func istPythonStartZugriffsfehler(_ ausgabe: String) -> Bool {
        ausgabe.hasPrefix("Fatal Python error: init_import_site: Failed to import the site module")
            && ausgabe.contains("PermissionError: [Errno 1] Operation not permitted:")
            && ausgabe.contains("/venv/pyvenv.cfg'")
    }

    private static func istZugriffsfehler(_ error: Error) -> Bool {
        let e = error as NSError
        if e.domain == NSPOSIXErrorDomain { return e.code == Int(EPERM) || e.code == Int(EACCES) }
        if e.domain == NSCocoaErrorDomain && e.code == NSFileReadNoPermissionError { return true }
        if let ursache = e.userInfo[NSUnderlyingErrorKey] as? Error { return istZugriffsfehler(ursache) }
        return false
    }

    private func runEinmal(_ arguments: [String], stdinText: String?, onLine: ((String) -> Void)?,
                          timeout: TimeInterval, abbruch: EngineAbbruch?) throws -> String {
        let proc = Process()
        proc.executableURL = python
        // `-u`: ungepufferte Ausgabe. Wird run.py nach dem Timeout beendet
        // (SIGTERM/SIGKILL), geht der Inhalt des stdio-Puffers sonst verloren –
        // die Fehlermeldung in der App endete dann nach dem Doppelpunkt, ohne
        // zu sagen, wie weit der Sync gekommen war.
        proc.arguments = ["-u", runPy.path] + arguments
        proc.currentDirectoryURL = projectDir
        // Engine-Regler aus den Einstellungen als Umgebungsvariablen übergeben.
        // run.py reicht die Umgebung an seine Kindprozesse (Chromium) weiter.
        var umgebung = ProcessInfo.processInfo.environment
        for (schluessel, wert) in AppEinstellungen.engineReglerUmgebung {
            umgebung[schluessel] = wert
        }
        proc.environment = umgebung

        let outPipe = Pipe()
        proc.standardOutput = outPipe
        proc.standardError = outPipe

        // Zugangsdaten (Auto-Login) nur über stdin übergeben – niemals als Argument.
        let inPipe = Pipe()
        proc.standardInput = inPipe

        try abbruch?.pruefe()
        try proc.run()
        // Fürs Beenden vormerken: wenn die App gerade beendet wird, sammelt
        // `LaufendeProzesse` diesen Prozess samt Chromium-Kindern ein.
        LaufendeProzesse.shared.registriere(proc)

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
        var roh = Data()
        let lock = NSLock()

        func verarbeite(_ text: String) {
            puffer += text
            kompletteAusgabe += text
            var start = puffer.startIndex
            while let nl = puffer[start...].firstIndex(of: "\n") {
                let zeile = String(puffer[start..<nl])
                start = puffer.index(after: nl)
                onLine?(zeile.hasSuffix("\r") ? String(zeile.dropLast()) : zeile)
            }
            if start != puffer.startIndex {
                puffer.removeSubrange(puffer.startIndex..<start)
            }
        }

        func dekodiere() {
            // Nur vollständige UTF-8-Sequenzen verarbeiten: Wird ein Mehrbyte-
            // Zeichen (z.B. Umlaut) von einer Chunk-Grenze zerteilt, liefert
            // String(bytes:encoding:) nil – den Rest bis zum nächsten Chunk
            // aufheben, statt den ganzen Chunk zu verwerfen.
            if let text = String(bytes: roh, encoding: .utf8) {
                verarbeite(text)
                roh.removeAll(keepingCapacity: true)
            } else if roh.count >= 262_144 {
                // Nicht nur ein angebrochenes Schluss-Zeichen: tolerant fallen
                // lassen gegen ein Ewighängen (defekter Stream).
                verarbeite(String(decoding: roh, as: UTF8.self))
                roh.removeAll(keepingCapacity: true)
            }
        }

        out.readabilityHandler = { handle in
            let data = handle.availableData
            guard !data.isEmpty else {
                // EOF: Der Handler würde auf dem leeren Pipe-Ende sonst dauer-
                // laufen (CPU-Spin). Abmelden – der Rest wird unten synchron
                // über readDataToEndOfFile() nachgelesen.
                handle.readabilityHandler = nil
                return
            }
            lock.lock()
            roh.append(data)
            dekodiere()
            lock.unlock()
        }

        // Auf Prozess-Ende warten – aber mit Timeout, damit ein hängendes run.py
        // (Netzwerk-/Serverproblem ohne Rückkehr) nicht den syncRunning-Guard der
        // App dauerhaft blockiert. Eskalation: SIGINT → SIGTERM → SIGKILL.
        let deadline = Date().addingTimeInterval(timeout)
        var abgelaufen = false
        while proc.isRunning {
            if abbruch?.istAbgebrochen == true {
                // Nur diesen Sync samt Browser-Treiber beenden; andere
                // Engine-Aufrufe (insbesondere Uploads) bleiben unberührt.
                LaufendeProzesse.shared.beendeKinder(prozessID: proc.processIdentifier, erzwingen: true)
                if proc.isRunning { proc.interrupt() }
                if !warteAufEnde(proc, sekunden: 2) { proc.terminate() }
                if !warteAufEnde(proc, sekunden: 2) {
                    kill(proc.processIdentifier, SIGKILL)
                }
                break
            }
            if Date() > deadline {
                abgelaufen = true
                proc.interrupt()
                if !warteAufEnde(proc, sekunden: 15) {
                    proc.terminate()
                }
                if !warteAufEnde(proc, sekunden: 15) {
                    kill(proc.processIdentifier, SIGKILL)
                    _ = warteAufEnde(proc, sekunden: 5)
                }
                break
            }
            usleep(200_000)
        }
        proc.waitUntilExit()
        LaufendeProzesse.shared.abmelde(proc)
        out.readabilityHandler = nil

        // Nach dem Abmelden des Handlers könnte noch Text im Kernel-Pipe-Puffer
        // liegen (letzte Ausgabe direkt vor Prozess-Ende, z.B. Traceback). Synchron
        // bis EOF nachlesen, sonst geht der Schluss verloren. Blockiert nur kurz,
        // da der Prozess bereits beendet ist (EOF erreicht).
        lock.lock()
        roh.append(out.readDataToEndOfFile())
        dekodiere()
        // Verbliebener, an einer Byte-Grenze abgeschnittener Rest: tolerant
        // dekodieren (letztes Zeichen ggf. als Ersatzzeichen) statt verwerfen.
        if !roh.isEmpty {
            verarbeite(String(decoding: roh, as: UTF8.self))
            roh.removeAll(keepingCapacity: true)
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
        let gesamtAusgabe = kompletteAusgabe
        lock.unlock()
        if !rest.isEmpty {
            onLine?(rest)
        }

        try abbruch?.pruefe()
        if abgelaufen {
            throw EngineError.timeout(gesamtAusgabe)
        }
        if proc.terminationStatus != 0 {
            throw EngineError.nonZero(gesamtAusgabe)
        }
        return gesamtAusgabe
    }

    /// Blockiert bis Prozess-Ende, maximal `sekunden` lang. Liefert false bei Timeout.
    private func warteAufEnde(_ proc: Process, sekunden: TimeInterval) -> Bool {
        let ende = Date().addingTimeInterval(sekunden)
        while proc.isRunning {
            if Date() > ende { return false }
            usleep(50_000)
        }
        return true
    }

    /// Gecachter Konfigurationsstand, gültig solange Pfad, Größe und
    /// Änderungszeit der Datei unverändert sind.
    ///
    /// `loadConfig` hängt in berechneten Eigenschaften (`downloadDir`,
    /// `fachOrdner`, …) und wird pro Aufruf neu ausgewertet – also bei jedem
    /// Rendern. Ohne diesen Eintrag kostet jede Anzeige einen Datei-Read, ein
    /// JSON-Decode und im Fehlerfall zwei `Thread.sleep` auf dem Haupt-Thread.
    /// Der Abgleich dagegen ist ein einzelner `stat`.
    private static var configCache: (pfad: String, mtime: Date?, groesse: Int, wert: Konfig)?
    private static let configCacheLock = NSLock()

    /// Leert den Cache – nach jedem Schreiben, damit keine Zeitgranularität
    /// einen frisch gespeicherten Stand noch als aktuell durchgehen lässt.
    static func leereConfigCache() {
        configCacheLock.lock()
        configCache = nil
        configCacheLock.unlock()
    }

    func loadConfig() throws -> Konfig {
        let attribute = try? FileManager.default.attributesOfItem(atPath: configUrl.path)
        let mtime = attribute?[.modificationDate] as? Date
        let groesse = (attribute?[.size] as? NSNumber)?.intValue ?? -1

        EngineClient.configCacheLock.lock()
        let zwischengespeichert = EngineClient.configCache
        EngineClient.configCacheLock.unlock()
        if let alt = zwischengespeichert, mtime != nil,
           alt.pfad == configUrl.path, alt.mtime == mtime, alt.groesse == groesse {
            return alt.wert
        }

        // Mehrfach lesen, nicht einmal urteilen. Python schreibt die Datei
        // atomar, aber zwischen dem Feststellen der Dateigröße und dem Lesen
        // kann ein `os.replace` dazwischenkommen – dann passt die
        // angekündigte Länge nicht mehr zum Inhalt, und die Meldung „ist
        // beschädigt“ wäre falsch. Genau so ist sie in der Praxis entstanden:
        // im Hintergrund wurde ein Fach gespeichert.
        var letzterFehler: Error?
        for versuch in 0..<3 {
            if versuch > 0 {
                // Das Ersetzen der Datei dauert keine Millisekunden; kurz
                // warten und neu lesen genügt.
                Thread.sleep(forTimeInterval: 0.15 * Double(versuch))
            }
            do {
                let data = try Data(contentsOf: configUrl)
                let wert = try JSONDecoder().decode(Konfig.self, from: data)
                EngineClient.configCacheLock.lock()
                EngineClient.configCache = (configUrl.path, mtime, groesse, wert)
                EngineClient.configCacheLock.unlock()
                return wert
            } catch {
                letzterFehler = error
            }
        }
        if (letzterFehler as? CocoaError)?.code == .fileReadNoSuchFile {
            EngineClient.leereConfigCache()
            return Konfig(
                selected_courses: nil,
                download_dir: projectDir.appendingPathComponent("downloads").path,
                fach: [],
                kurse: []
            )
        }
        guard let fehler = letzterFehler as? DecodingError else {
            throw EngineError.configBeschädigt("Die Konfigurationsdatei konnte nicht geöffnet werden.",
                                              ursache: letzterFehler?.localizedDescription)
        }
        switch fehler {
        case DecodingError.keyNotFound(let key, _):
            throw EngineError.configBeschädigt("In der Konfiguration fehlt „\(key.stringValue)“.")
        case DecodingError.typeMismatch(_, let context), DecodingError.valueNotFound(_, let context):
            let pfad = context.codingPath.map(\.stringValue).joined(separator: ".")
            throw EngineError.configBeschädigt("Die Konfiguration enthält einen ungültigen Wert", ursache: pfad)
        case DecodingError.dataCorrupted(let context):
            throw EngineError.configBeschädigt("Das JSON der Konfiguration konnte nicht gelesen werden.",
                                              ursache: context.debugDescription)
        @unknown default:
            throw EngineError.configBeschädigt("Die Konfiguration konnte nicht ausgewertet werden.",
                                              ursache: fehler.localizedDescription)
        }
    }

    /// Sucht Kurse in der KlaDaBa nach einem Suchbegriff und liefert alle Treffer als Array.
    func suchKlaDaBaKurse(query: String) async throws -> [KlaDaBaKurs] {
        var args = ["altklausuren", "search", "--json"]
        if !query.isEmpty {
            args += ["--query", query]
        }
        var gesamt = ""
        try await runAsync(args) { zeile in
            gesamt += zeile + "\n"
        }
        // Bug 75: nicht den Rohausgabestring dekodieren (Logzeilen davor/dahinter
        // würden das JSON zerstören), sondern erst den JSON-Ausschnitt extrahieren.
        guard let data = jsonAuszug(aus: gesamt) else { return [] }
        let result = try JSONDecoder().decode(KlaDaBaSucheAntwort.self, from: data)
        return result.courses
    }

    /// Testet die Zugangsdaten einer Quelle (`run.py quellen test-login`).
    ///
    /// Wirft bewusst nicht: falsche Zugangsdaten sind ein normales Ergebnis
    /// (ok: false), kein Fehler. Das Passwort geht – wie überall – nur über
    /// stdin, nie als Argument, damit es nicht in der Prozessliste landet.
    func testeQuellenLogin(quelle: String, benutzer: String, passwort: String) async -> (ok: Bool, meldung: String) {
        // Format wie in AppModel.runFachImpl: eine Zeile JSON, je Quelle ein
        // Eintrag auf oberster Ebene (so erwartet es _lese_stdin).
        let block = [quelle: ["benutzer": benutzer, "passwort": passwort]]
        let stdin = String(data: (try? JSONEncoder().encode(block)) ?? Data(), encoding: .utf8)

        var ausgabe = ""
        var fehler: String?
        do {
            try await runAsync(["quellen", "test-login", "--quelle", quelle,
                                "--benutzer", benutzer],
                               stdinText: stdin) { zeile in
                ausgabe += zeile + "\n"
            }
        } catch {
            fehler = error.localizedDescription
        }

        // "[ok] Erfolgreich" bzw. "[fehler] Passwort falsch" – die Meldung
        // ist für den Nutzer das Interessante, nicht der Exitcode.
        let zeilen = ausgabe.split(separator: "\n").map(String.init)
        for zeile in zeilen where zeile.hasPrefix("[fehler]") {
            return (false, String(zeile.dropFirst("[fehler]".count)).trimmingCharacters(in: .whitespaces))
        }
        for zeile in zeilen where zeile.hasPrefix("[ok]") || zeile.hasPrefix("[i]") {
            return (true, String(zeile.dropFirst(3)).trimmingCharacters(in: .whitespaces))
        }
        return (false, fehler ?? (zeilen.last ?? "Keine Antwort vom Backend."))
    }

    /// Liest die Quellen-Registry aus dem Backend (`run.py quellen`).
    ///
    /// Kommt dort keine Antwort (Python fehlt, Projektordner falsch, altes
    /// Backend), bleibt der eingebaute Stand – der Add-Dialog ist also nie
    /// leer und eine Quelle nie unbenutzbar.
    func holeQuellen() async -> [QuellenEintrag] {
        // `quellen list --json` ist die Schnittstelle. Ohne `--json` gibt
        // run.py die menschenlesbare Liste aus – es gab hier einmal `["quellen"]`,
        // was still auf `Quellen.offline` landete und damit auch auf `false`
        // für endungen_ermitteln: der Knopf „Neu ermitteln" war unsichtbar.
        struct Antwort: Decodable { let quellen: [QuellenEintrag] }
        return await holeJSON(["quellen", "list", "--json"]) { (antwort: Antwort) in
            antwort.quellen.isEmpty ? Quellen.offline : antwort.quellen
        } ?? Quellen.offline
    }

    /// Holt die verfügbaren Abgabe-Plattformen (`run.py abgabe orte --json`).
    ///
    /// Fällt auf `Abgabeorte.offline` zurück – ein Fach ohne funktionierenden
    /// Engine soll trotzdem seinen Abgabe-Reiter behalten, nur ohne Auswahl.
    func holeAbgabeorte() async -> [AbgabeortEintrag] {
        await holeJSON(["abgabe", "orte", "--json"]) { (orte: [AbgabeortEintrag]) in
            orte.isEmpty ? Abgabeorte.offline : orte
        } ?? Abgabeorte.offline
    }

    /// Holt die Endungen nach Typ (`run.py dateitypen --json`).
    ///
    /// `nil` heißt: keine Liste, die Oberfläche blendet dann die Endungsauswahl
    /// aus, statt eine eigene zu bauen. Lieber eine fehlende Auswahl als eine,
    /// die der Sync nicht versteht.
    func holeDateitypen() async -> DateitypAntwort? {
        await holeJSON(["dateitypen", "--json"]) { (antwort: DateitypAntwort) in antwort }
    }

    /// Holt die ermittelten Endungen aller Bindungen (`run.py endungen --json`).
    ///
    /// Dieser Aufruf liest **nur den Cache** – ohne Fach-Angabe ermittelt das
    /// Backend nichts neu. Er kostet deshalb kaum mehr als ein Dateilesen und
    /// ist damit unkritisch beim Programmstart aufrufbar. Neu ermittelt wird
    /// erst auf ausdrückliche Anforderung, siehe `ermittleEndungenNeu`.
    func holeEndungen() async -> [EndungsEintrag] {
        await holeJSON(["endungen", "--json"]) { (antwort: EndungsAntwort) in
            antwort.bindungen
        } ?? []
    }

    /// Ermittelt die Endungen **einer** Bindung frisch (`--refresh`).
    ///
    /// Das ist die teure Variante: sie kann einen ILIAS-Kursbaum ablaufen und
    /// braucht dort eine gültige Sitzung. Deshalb nur ausdrücklich anfordern –
    /// aus dem Klick auf „Neu ermitteln" im Datei-Regeln-Fenster.
    ///
    /// Kommt nichts Brauchbares zurück, bleibt der Aufrufer beim alten Stand;
    /// der Fehler steckt in `EndungsEintrag.fehler` und wird dort angezeigt.
    func ermittleEndungenNeu(fachId: Int, bindung: String,
                             zugangsdaten: String?) async -> [EndungsEintrag] {
        // `--json` ist Pflicht, nicht Kosmetik: ohne die Flag druckt run.py die
        // Kurzform ("Cplus [html#0]: 2: .pdf, .tsv") und der Decoder sieht
        // Text. Das Ergebnis war richtig – es kam nur nicht als JSON an, was
        // als "Aufruf fehlgeschlagen" endete.
        let args = ["endungen", "--id", "\(fachId)", "--bindung", bindung,
                    "--refresh", "--no-browser", "--json"]
        return await holeJSON(args, stdinText: zugangsdaten) {
            (antwort: EndungsAntwort) in antwort.bindungen
        } ?? []
    }

    /// Einen `run.py`-Aufruf, dessen Ausgabe JSON ist, mit Rückfallwert.
    ///
    /// Die Ausgabe kann Logzeilen enthalten – wie bei `holeQuellen` zählt erst
    /// die erste Zeile ab dem ersten `{`. Deshalb steht das Zusammensuchen
    /// hier einmal und nicht in jedem Aufrufer.
    private func holeJSON<D: Decodable, R>(_ args: [String],
                                          stdinText: String? = nil,
                                          _ auswertung: @escaping (D) -> R) async -> R? {
        let gesamt: String
        do {
            gesamt = try await runAsyncSammleAusgabe(args, stdinText: stdinText)
        } catch {
            Benachrichtigung.logg("holeJSON \(args.joined(separator: " ")): "
                                  + "run.py-Fehler -> \(error)")
            return nil
        }
        let decoder = JSONDecoder()
        let ausschnitte = Self.jsonAusschnitte(gesamt)
        var letzterFehler: Error?
        for ausschnitt in ausschnitte {
            guard let data = ausschnitt.data(using: .utf8) else { continue }
            do {
                return auswertung(try decoder.decode(D.self, from: data))
            } catch {
                // Bewusst still: `jsonAusschnitte` probiert auch jede Logzeile
                // durch, die mit „[i]" oder „[ok]" beginnt. Ein Fehler pro
                // Versuch zu protokollieren hieß, vier „Dekodierfehler" zu
                // schreiben und den Aufruf danach als defekt aussehen zu
                // lassen, obwohl die Antwort eine Zeile später sauber da war.
                letzterFehler = error
            }
        }
        // Nichts war brauchbar. Das ist bisher nur als „nichts zurück" gelandet,
        // ohne Hinweis, woran es lag – dabei ist die Ursache meist eine Zeile
        // Logtext, die man im Terminal nie sieht.
        Benachrichtigung.logg("holeJSON \(args.joined(separator: " ")): keine verwertbare "
                              + "Antwort. \(gesamt.count) Zeichen, "
                              + "\(ausschnitte.count) JSON-Kandidat(en), "
                              + "letzter Versuch: \(letzterFehler.map(String.init(describing:)) ?? "-"), "
                              + "Anfang: "
                              + String(gesamt.prefix(200)).replacingOccurrences(of: "\n", with: " | "))
        return nil
    }

    /// Alle Stellen in einer Ausgabe, an denen ein vollständiger JSON-Wert
    /// stehen könnte – in Textreihenfolge.
    ///
    /// Nötig, weil stderr im selben Rohr landet wie stdout: Playwright schreibt
    /// beim Beenden gelegentlich „Task was destroyed but it is pending!" dazu,
    /// und ein Decoder, der bis zum letzten Byte liest, scheitert daran. Die
    /// Antwort wäre damit weg, nur weil sich eine Bibliothek hinterher
    /// beschwert – bei der Endungs-Ermittlung mit Browser genau der Fall, der
    /// den Nutzer gerade denkt, es gäbe keine Dateien.
    ///
    /// Die Aufruferin probiert die Ausschnitte der Reihe nach durch: Der erste
    /// muss nicht das gesuchte JSON sein, eine Logzeile wie „[i] läuft" sieht
    /// strukturell genauso aus.
    private static func jsonAusschnitte(_ text: String) -> [String] {
        let zeichen = Array(text)
        var gefunden: [String] = []
        for start in zeichen.indices where zeichen[start] == "{" || zeichen[start] == "[" {
            guard let ende = auslaufendeKlammer(zeichen, ab: start) else { continue }
            let von = text.index(text.startIndex, offsetBy: start)
            let bis = text.index(text.startIndex, offsetBy: ende)
            gefunden.append(String(text[von...bis]))
        }
        return gefunden
    }

    /// Index der Klammer, die zu `ab` gehört.
    ///
    /// Arbeitset mit einem Stapel statt mit einer Zähler-Tiefe, und prüft **jede**
    /// Klammerart. Zwei Gründe: Ein `}` in einer Fehlermeldung („kein Login }")
    /// darf den Zähler nicht aus dem Tritt bringen, und – wichtiger – eine Log-
    /// Zeile wie „[i] Ermittlung läuft" darf nicht als Anfang des JSON gelten.
    /// Bei reiner Tiefenzählung würde der erste `[` dieser Zeile den echten
    /// Wert einschließen und mit einem `}` geschlossen aussehen; die Typprüfung
    /// verwirft den Versuch, und der Aufrufer probiert den nächsten Anfang.
    private static func auslaufendeKlammer(_ zeichen: [Character], ab: Int) -> Int? {
        var stapel: [Character] = []
        var imString = false
        var maskiert = false
        for i in ab..<zeichen.count {
            let c = zeichen[i]
            if imString {
                if maskiert { maskiert = false }
                else if c == "\\" { maskiert = true }
                else if c == "\"" { imString = false }
                continue
            }
            switch c {
            case "\"": imString = true
            case "{", "[":
                stapel.append(c)
            case "}", "]":
                guard let offen = stapel.popLast() else { return nil }
                if (c == "}" && offen != "{") || (c == "]" && offen != "[") {
                    return nil  // passt nicht zusammen: hier beginnt kein JSON
                }
                if stapel.isEmpty { return i }
            default: break
            }
        }
        return nil
    }

    /// Listet die Einträge eines Kurses.
    ///
    /// `details: true` holt zusätzlich die Dateiliste je Eintrag – dafür fragt
    /// die KlaDaBa pro Eintrag eine Detailseite ab (der Server lässt bewusst
    /// nur 0,4 s Abstand zu). Deshalb nicht per Voreinstellung, sondern
    /// bewusst angefordert.
    ///
    /// Mit `cache: true` läuft der Engine im Hintergrundmodus: Er gibt den
    /// gespeicherten Stand sofort aus und prüft danach erst die Seite 1. Auf
    /// stdout landen deshalb bis zu zwei einzeilige JSON-Objekte. Jedes wird
    /// über `onAntwort` gemeldet, in der Reihenfolge des Eintreffens – der
    /// Aufrufer malt das erste Ergebnis sofort und ersetzt es durch das
    /// zweite. `cache` und `details` zusammen ergeben keinen Sinn, dann zählt
    /// nur der frische, vollständige Durchlauf.
    func holeAltklausuren(
        kurs: String,
        prof: String? = nil,
        details: Bool = false,
        cache: Bool = false,
        onAntwort: ((KlaDaBaAntwort) -> Void)? = nil
    ) async throws -> KlaDaBaAntwort? {
        var args = ["altklausuren", "list", "--course", kurs, "--json"]
        if let prof, !prof.isEmpty {
            args += ["--prof", prof]
        }
        if details {
            args += ["--details"]
        }

        let mitCache = cache && !details
        if mitCache {
            args += ["--cache"]
        }

        let decoder = JSONDecoder()
        var letzte: KlaDaBaAntwort?
        if mitCache {
            // Zeilenweise dekodieren statt den Block auszuschneiden: mit
            // `--cache` sind es zwei eigenständige Objekte, und der erste soll
            // ankommen, ohne auf den zweiten zu warten.
            try await runAsync(args) { zeile in
                let text = zeile.trimmingCharacters(in: .whitespaces)
                guard text.hasPrefix("{"),
                      let daten = text.data(using: .utf8),
                      let antwort = try? decoder.decode(KlaDaBaAntwort.self, from: daten)
                else { return }
                letzte = antwort
                onAntwort?(antwort)
            }
            return letzte
        }

        var gesamt = ""
        try await runAsync(args) { zeile in
            gesamt += zeile + "\n"
        }
        guard let daten = jsonAuszug(aus: gesamt) else { return nil }
        return try? decoder.decode(KlaDaBaAntwort.self, from: daten)
    }

    /// Lädt genau die angegebenen Einträge herunter und meldet jeden
    /// Fortschritt als strukturiertes Ereignis.
    ///
    /// Der Engine läuft mit `--progress-json`: Auf stdout steht dann nur noch
    /// NDJSON, eine Zeile je Ereignis. Die klassische Textausgabe landet in
    /// stderr und wird – falls überhaupt – als `text` durchgereicht. Deshalb
    /// muss hier keine Zeile geraten werden.
    func downloadAltklausuren(
        kurs: String,
        submissionIds: [Int],
        dest: String? = nil,
        stdinText: String? = nil,
        onEreignis: @escaping (AltklausurEreignis) -> Void
    ) async throws {
        var args = ["altklausuren", "download", "--course", kurs,
                    "--progress-json", "--auto-login"]
        for id in submissionIds {
            args += ["--submission", String(id)]
        }
        if let dest, !dest.isEmpty {
            args += ["--dest", dest]
        }

        let decoder = JSONDecoder()
        try await runAsync(args, stdinText: stdinText) { zeile in
            let text = zeile.trimmingCharacters(in: .whitespaces)
            guard text.hasPrefix("{") else { return }
            guard let daten = text.data(using: .utf8),
                  let ereignis = try? decoder.decode(AltklausurEreignis.self, from: daten)
            else { return }
            onEreignis(ereignis)
        }
    }

    /// Schneidet aus einer gemischten Ausgabe den JSON-Teil heraus. Logzeilen
    /// (z. B. Warnungen der Engine) stehen davor oder danach und würden ein
    /// Decodieren der ganzen Zeichenkette verhindern.
    private func jsonAuszug(aus ausgabe: String) -> Data? {
        guard let von = ausgabe.firstIndex(of: "{"),
              let bis = ausgabe.lastIndex(of: "}") else { return nil }
        return String(ausgabe[von...bis]).data(using: .utf8)
    }


    // MARK: - ILIAS Abgaben

    /// Liest die Abgabe-Informationen direkt synchron aus ilias_abgaben_cache.json (< 1 ms).
    /// Keinerlei Prozess-Start, keine Verzögerung beim Öffnen des Fachs!
    /// Zuletzt gelesener Abgabe-Cache, gültig solange sich die Datei nicht
    /// ändert. Die Datei wird beim Öffnen eines Fachs mehrfach abgefragt –
    /// jedes Mal ein Read plus Decode umsonst.
    private static var abgabenCache: (pfad: String, mtime: Date?, alle: [String: IliasCourseAbgabeResponse])?
    private static let abgabenCacheLock = NSLock()

    func gecachteIliasAbgabenDirekt(kursId: Int, gruppeId: Int? = nil) -> IliasCourseAbgabeResponse? {
        let abgabenFile = projectDir.appendingPathComponent("ilias_abgaben_cache.json")
        let mtime = (try? FileManager.default.attributesOfItem(atPath: abgabenFile.path))?[.modificationDate] as? Date

        EngineClient.abgabenCacheLock.lock()
        let zwischengespeichert = EngineClient.abgabenCache
        EngineClient.abgabenCacheLock.unlock()

        var alle: [String: IliasCourseAbgabeResponse]
        if let alt = zwischengespeichert, alt.pfad == abgabenFile.path, alt.mtime == mtime {
            alle = alt.alle
        } else {
            guard let data = try? Data(contentsOf: abgabenFile),
                  let gelesen = try? JSONDecoder().decode([String: IliasCourseAbgabeResponse].self, from: data) else {
                return nil
            }
            alle = gelesen
            EngineClient.abgabenCacheLock.lock()
            EngineClient.abgabenCache = (abgabenFile.path, mtime, alle)
            EngineClient.abgabenCacheLock.unlock()
        }
        guard var kursInfo = alle[String(kursId)] else {
            return nil
        }
        // Falls eine bestimmte Gruppe gewählt werden soll
        if let gruppeId, !kursInfo.groups.isEmpty {
            if let ziel = kursInfo.groups.first(where: { $0.refId == gruppeId }) {
                kursInfo = IliasCourseAbgabeResponse(
                    courseId: kursInfo.courseId,
                    courseName: kursInfo.courseName,
                    groups: kursInfo.groups,
                    selectedGroup: ziel,
                    exerciseRefId: kursInfo.exerciseRefId,
                    exerciseTitle: kursInfo.exerciseTitle,
                    assignments: kursInfo.assignments,
                    cachedAt: kursInfo.cachedAt,
                    ageSeconds: kursInfo.ageSeconds
                )
            }
        }
        return kursInfo
    }

    /// Prüft, ob der lokale Cache für diesen Kurs älter als das konfigurierte Intervall ist.
    func istIliasAbgabeCacheStale(kursId: Int, maxAlterStunden: Int) -> Bool {
        guard let info = gecachteIliasAbgabenDirekt(kursId: kursId),
              let cachedAt = info.cachedAt, cachedAt > 0 else {
            return true
        }
        let alterSekunden = Date().timeIntervalSince1970 - cachedAt
        // Adaptive TTL: Hat der Kurs 0 Einheiten (z. B. Semesterpause),
        // verlängern wir die Frische auf mindestens 7 Tage.
        if info.assignments.isEmpty {
            return alterSekunden > max(Double(maxAlterStunden * 3600), 7.0 * 86400.0)
        }
        return alterSekunden > Double(maxAlterStunden * 3600)
    }

    func holeIliasAbgaben(kursId: Int, gruppeId: Int? = nil, refresh: Bool = false, stdinText: String? = nil) async throws -> IliasCourseAbgabeResponse? {
        var args = ["abgabe", "list", "--course", String(kursId), "--no-browser", "--json"]
        if let gruppeId {
            args += ["--group", String(gruppeId)]
        }
        if refresh {
            args += ["--refresh"]
        } else if AppEinstellungen.abgabeCacheStunden > 0 {
            args += ["--max-age", String(AppEinstellungen.abgabeCacheStunden * 3600)]
        }
        // abgabeCacheStunden == 0 („bei jedem Sync") heißt hier: gar kein
        // --max-age. Die Oberfläche liest dann nur, was der Sync geschrieben
        // hat, und löst nie selbst einen Browser-Scan aus – genau die eine
        // Abfrage je Sync, die diese Einstellung anstrebt. Ohne Cache übernimmt
        // die CLI ohnehin den Live-Pfad.
        if stdinText != nil {
            args += ["--auto-login"]
        }
        var gesamt = ""
        try await runAsync(args, stdinText: stdinText) { zeile in
            gesamt += zeile + "\n"
        }
        // Bug 80: stdout/stderr mischen sich, Logzeilen enthalten „{" oder „}"
        // und „}”-Extraktion greift daneben. Nimm stattdessen einen korrekten
        // JSON-Ausschnitt (wie uploadIliasAbgabe schon macht).
        for ausschnitt in Self.jsonAusschnitte(gesamt) {
            if let data = ausschnitt.data(using: .utf8),
               let resp = try? JSONDecoder().decode(IliasCourseAbgabeResponse.self, from: data) {
                return resp
            }
        }
        return nil
    }

    func uploadIliasAbgabe(
        kursId: Int,
        woche: Int,
        dateiPfad: String,
        gruppeId: Int? = nil,
        dryRun: Bool = false,
        stdinText: String? = nil,
        onLine: @escaping (String) -> Void
    ) async throws -> IliasUploadResult? {
        var args = [
            "abgabe", "upload",
            "--course", String(kursId),
            "--week", String(woche),
            "--file", dateiPfad,
            "--no-browser",
            "--json"
        ]
        if let gruppeId {
            args += ["--group", String(gruppeId)]
        }
        if dryRun {
            args += ["--dry-run"]
        }
        if stdinText != nil {
            args += ["--auto-login"]
        }

        var jsonOutput = ""
        try await runAsync(args, stdinText: stdinText) { zeile in
            onLine(zeile)
            if zeile.trimmingCharacters(in: .whitespacesAndNewlines).hasPrefix("{") || !jsonOutput.isEmpty {
                jsonOutput += zeile + "\n"
            }
        }

        // Bug 72: nicht alles ab der ersten {-Zeile stapeln und blind dekodieren –
        // Logzeilen können nach dem JSON noch weitere Klammern enthalten. Erst
        // den JSON-Ausschnitt extrahieren, dann dekodieren.
        if let data = jsonAuszug(aus: jsonOutput),
           let res = try? JSONDecoder().decode(IliasUploadResult.self, from: data) {
            return res
        }
        return nil
    }

    // MARK: - Einstellungen & Wartungs-Hilfen

    func leseDownloadOrdner() -> URL {
        guard let data = try? Data(contentsOf: configUrl),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let dir = obj["download_dir"] as? String else {
            return projectDir.appendingPathComponent("downloads")
        }
        return URL(fileURLWithPath: dir)
    }

    func setzeDownloadOrdner(_ url: URL) throws {
        guard let data = try? Data(contentsOf: configUrl),
              var obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw NSError(domain: "de.studysync", code: 1, userInfo: [NSLocalizedDescriptionKey: "config.json konnte nicht gelesen werden."])
        }
        obj["download_dir"] = url.path
        let neu = try JSONSerialization.data(withJSONObject: obj, options: [.prettyPrinted, .sortedKeys])
        try neu.write(to: configUrl, options: .atomic)
        EngineClient.leereConfigCache()
    }

    func testeLogin(benutzer: String, passwort: String) async throws -> (erfolg: Bool, nachricht: String) {
        let stdinText = "\(benutzer)\n\(passwort)\n"
        var log = ""
        do {
            try await runAsync(["kurse", "--auto-login", "--no-browser"], stdinText: stdinText) { zeile in
                log += zeile + "\n"
            }
            return (true, "Verbindung erfolgreich! Zugangsdaten für „\(benutzer)“ sind gültig.")
        } catch {
            return (false, "Login fehlgeschlagen: Bitte prüfe Benutzername und Passwort.")
        }
    }

    func loescheCaches() -> [String] {
        var geloescht: [String] = []
        let sessionFile = projectDir.appendingPathComponent("session.json")
        let abgabenFile = projectDir.appendingPathComponent("ilias_abgaben_cache.json")
        let katalogFile = projectDir.appendingPathComponent("kladaba_katalog_cache.json")
        let kurseFile = projectDir.appendingPathComponent("kurse.json")

        for f in [sessionFile, abgabenFile, katalogFile, kurseFile] {
            if FileManager.default.fileExists(atPath: f.path) {
                if (try? FileManager.default.removeItem(at: f)) != nil {
                    geloescht.append(f.lastPathComponent)
                }
            }
        }
        return geloescht
    }
}

enum EngineError: LocalizedError {
    case nonZero(String)
    case timeout(String)
    case projektZugriff(String)
    /// config.json ist kaputt – eigener Fall, damit die App den Grund nennen
    /// und eine Handlung anbieten kann, statt „is missing“ durchzureichen.
    ///
    /// `ursache` ist der Fehler darunter (Lese- oder Decode-Fehler). Ohne ihn
    /// steht in der Meldung nur „kein gültiges JSON“ – und niemand kann
    /// entscheiden, ob er die Datei retten oder einfach neu starten muss.
    case configBeschädigt(String, ursache: String? = nil)

    var errorDescription: String? {
        switch self {
        case .nonZero(let out): return "run.py beendete mit Fehler:\n\(out)"
        case .timeout(let out): return "run.py brach nach Timeout ab (Sync zu lange ohne Rückkehr):\n\(out)"
        case .projektZugriff(let pfad):
            return "macOS verweigert StudySync den Zugriff auf die Projektdatei „\(pfad)“. "
                + "Starte StudySync nach einem App-Update vollständig neu und versuche es erneut. "
                + "Prüfe bei erneutem Fehler unter Systemeinstellungen → Datenschutz & Sicherheit "
                + "den Zugriff auf Dokumente unter Dateien und Ordner oder die Freigabe unter Festplattenvollzugriff."
        case .configBeschädigt(let grund, let ursache):
            guard let ursache, !ursache.isEmpty else { return grund }
            return "\(grund)\n\(ursache)"
        }
    }
}
