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
    func run(_ arguments: [String], stdinText: String? = nil, onLine: ((String) -> Void)? = nil,
             timeout: TimeInterval = 7200) throws {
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

        if abgelaufen {
            throw EngineError.timeout(gesamtAusgabe)
        }
        if proc.terminationStatus != 0 {
            throw EngineError.nonZero(gesamtAusgabe)
        }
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

    func loadConfig() throws -> Konfig {
        guard FileManager.default.fileExists(atPath: configUrl.path) else {
            return Konfig(
                selected_courses: nil,
                download_dir: projectDir.appendingPathComponent("downloads").path,
                fach: [],
                kurse: []
            )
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
                return try JSONDecoder().decode(Konfig.self, from: data)
            } catch {
                letzterFehler = error
            }
        }
        let data = (try? Data(contentsOf: configUrl)) ?? Data()
        // „is missing“ sagt nichts darüber, was fehlt. Für die Meldung in der
        // App ist aber genau das die entscheidende Frage: fehlt ein Schlüssel
        // (dann zeigt man ihn) oder ist die Datei Müll?
        if let key = fehlenderSchluessel(in: data) {
            throw EngineError.configBeschädigt(
                "In der Konfiguration fehlt der Eintrag „\(key)“.")
        }
        throw EngineError.configBeschädigt(
            "Die Datei ist kein gültiges JSON.",
            ursache: letzterFehler?.localizedDescription)
    }

    /// Findet den ersten Schlüssel, den `Konfig` erwartet, aber der nicht da ist.
    /// Bewusst simpel: der DecodingError nennt ihn zwar, aber die Meldung des
    /// Systems ist englisch und ohne Bezug zur Datei.
    private func fehlenderSchluessel(in data: Data) -> String? {
        guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return nil
        }
        let erwartet = ["download_dir", "fach", "kurse"]
        return erwartet.first { !obj.keys.contains($0) }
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
        guard let data = gesamt.data(using: .utf8) else { return [] }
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
        var gesamt = ""
        do {
            try await runAsync(["quellen"]) { zeile in
                gesamt += zeile + "\n"
            }
        } catch {
            return Quellen.offline
        }
        // Die Ausgabe kann Logzeilen enthalten – erst ab der ersten Zeile, die
        // mit "{" beginnt, ist es das JSON.
        guard let start = gesamt.indices.filter({ gesamt[$0] == "{" || gesamt[$0] == "[" }).first,
              let data = String(gesamt[start...]).data(using: .utf8) else {
            return Quellen.offline
        }
        struct Antwort: Decodable { let quellen: [QuellenEintrag] }
        do {
            let antwort = try JSONDecoder().decode(Antwort.self, from: data)
            return antwort.quellen.isEmpty ? Quellen.offline : antwort.quellen
        } catch {
            return Quellen.offline
        }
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

    /// Einen `run.py`-Aufruf, dessen Ausgabe JSON ist, mit Rückfallwert.
    ///
    /// Die Ausgabe kann Logzeilen enthalten – wie bei `holeQuellen` zählt erst
    /// die erste Zeile ab dem ersten `{`. Deshalb steht das Zusammensuchen
    /// hier einmal und nicht in jedem Aufrufer.
    private func holeJSON<D: Decodable, R>(_ args: [String],
                                          _ auswertung: @escaping (D) -> R) async -> R? {
        var gesamt = ""
        do {
            try await runAsync(args) { zeile in gesamt += zeile + "\n" }
        } catch {
            return nil
        }
        guard let start = gesamt.indices.filter({ gesamt[$0] == "{" || gesamt[$0] == "[" }).first,
              let data = String(gesamt[start...]).data(using: .utf8),
              let wert = try? JSONDecoder().decode(D.self, from: data) else {
            return nil
        }
        return auswertung(wert)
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
    func gecachteIliasAbgabenDirekt(kursId: Int, gruppeId: Int? = nil) -> IliasCourseAbgabeResponse? {
        let abgabenFile = projectDir.appendingPathComponent("ilias_abgaben_cache.json")
        guard let data = try? Data(contentsOf: abgabenFile),
              let alle = try? JSONDecoder().decode([String: IliasCourseAbgabeResponse].self, from: data),
              var kursInfo = alle[String(kursId)] else {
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
        if refresh || AppEinstellungen.abgabeCacheStunden == 0 {
            args += ["--refresh"]
        } else if AppEinstellungen.abgabeCacheStunden > 0 {
            args += ["--max-age", String(AppEinstellungen.abgabeCacheStunden * 3600)]
        }
        if stdinText != nil {
            args += ["--auto-login"]
        }
        var gesamt = ""
        try await runAsync(args, stdinText: stdinText) { zeile in
            gesamt += zeile + "\n"
        }
        guard let start = gesamt.firstIndex(of: "{"),
              let end = gesamt.lastIndex(of: "}") else { return nil }
        let jsonStr = String(gesamt[start...end])
        guard let data = jsonStr.data(using: .utf8) else { return nil }
        return try JSONDecoder().decode(IliasCourseAbgabeResponse.self, from: data)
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

        if let data = jsonOutput.data(using: .utf8),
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
        case .configBeschädigt(let grund, let ursache):
            guard let ursache, !ursache.isEmpty else { return grund }
            return "\(grund)\n\(ursache)"
        }
    }
}
