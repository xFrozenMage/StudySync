import CoreFoundation
import Foundation
import SQLite3

/// Liest – wenn der Browser sie mitführt – die erwartete Gesamtgröße eines
/// laufenden Downloads aus dessen lokalen Metadaten.
///
/// Die Teil-Datei selbst verrät nur, wie viel schon da ist. Für einen sich
/// füllenden Ring braucht man zusätzlich das Ziel:
/// - Safari legt die Metadaten in `Info.plist` seines `.download`-Pakets ab.
/// - Chrome & Chromium-Verwandte führen laufende Downloads in `History` (SQLite).
/// - Firefox führt sie in `places.sqlite` (Annotation `downloads/metaData`).
///
/// Fehlt die Angabe (oder sperrt der Browser seine Datenbank), bleibt die
/// Gesamtgröße unbekannt und der Ring dreht wie bisher. Es wird ausschließlich
/// lesend gearbeitet; die Dateien der App bleiben unberührt.
enum DynamicIslandDownloadMetadaten {
    static func gesamtgroesse(teil: URL, anzeigeName: String) -> Int64? {
        let dateiname = teil.lastPathComponent.lowercased()
        if dateiname.hasSuffix(".download") {
            return safariGesamtgroesse(bundle: teil, anzeigeName: anzeigeName)
        }
        if dateiname.hasSuffix(".crdownload") || dateiname.hasSuffix(".opdownload") {
            for history in chromiumHistoryDateien() {
                if let groesse = chromiumGesamtgroesse(history: history, anzeigeName: anzeigeName) {
                    return groesse
                }
            }
            return nil
        }
        if dateiname.hasSuffix(".part") {
            for profil in firefoxProfilOrdner() {
                let places = profil.appendingPathComponent("places.sqlite")
                if let groesse = firefoxGesamtgroesse(places: places, anzeigeName: anzeigeName) {
                    return groesse
                }
            }
            return nil
        }
        return nil
    }

    // MARK: - Safari

    private static func safariGesamtgroesse(bundle: URL, anzeigeName: String) -> Int64? {
        let fm = FileManager.default
        var plistKandidaten = [bundle.appendingPathComponent("Info.plist")]
        let inhalt = bundle.appendingPathComponent("Contents/Info.plist")
        if fm.fileExists(atPath: inhalt.path) { plistKandidaten.append(inhalt) }
        for plist in plistKandidaten {
            guard let daten = try? Data(contentsOf: plist),
                  let objekt = try? PropertyListSerialization.propertyList(
                    from: daten, options: [], format: nil) else { continue }
            if let groesse = gesamtgroesseAusPlist(objekt, anzeigeName: anzeigeName) {
                return groesse
            }
        }
        return nil
    }

    /// Sucht in einem Safari-Plist-Baum den Eintrag mit dem erwarteten
    /// Gesamtumfang. Rein, damit sich die Auswertung ohne echten Download testen
    /// lässt.
    static func gesamtgroesseAusPlist(_ objekt: Any, anzeigeName: String? = nil) -> Int64? {
        if let anzeigeName,
           let eintrag = passenderPlistEintrag(objekt, anzeigeName: anzeigeName),
           let wert = groessterGroessenWert(in: eintrag) {
            return wert
        }
        return groessterGroessenWert(in: objekt)
    }

    private static func passenderPlistEintrag(_ objekt: Any, anzeigeName: String) -> Any? {
        let gesucht = anzeigeName.lowercased()
        if let dict = objekt as? [String: Any] {
            for wert in dict.values {
                if let text = wert as? String {
                    let name = (text as NSString).lastPathComponent.lowercased()
                    if name == gesucht { return dict }
                }
            }
            for wert in dict.values {
                if let treffer = passenderPlistEintrag(wert, anzeigeName: anzeigeName) {
                    return treffer
                }
            }
        } else if let array = objekt as? [Any] {
            for wert in array {
                if let treffer = passenderPlistEintrag(wert, anzeigeName: anzeigeName) {
                    return treffer
                }
            }
        }
        return nil
    }

    private static func groessterGroessenWert(in objekt: Any) -> Int64? {
        var werte: [(prioritaet: Int, wert: Int64)] = []
        func besuche(_ wert: Any, tiefe: Int) {
            guard tiefe < 6 else { return }
            if let dict = wert as? [String: Any] {
                for (schluessel, inhalt) in dict {
                    if let zahl = ganzeZahl(inhalt), let p = prioritaet(fuer: schluessel), zahl > 0 {
                        werte.append((p, zahl))
                    } else {
                        besuche(inhalt, tiefe: tiefe + 1)
                    }
                }
            } else if let array = wert as? [Any] {
                for inhalt in array {
                    besuche(inhalt, tiefe: tiefe + 1)
                }
            }
        }
        besuche(objekt, tiefe: 0)
        return werte.min { links, rechts in
            if links.prioritaet != rechts.prioritaet {
                return links.prioritaet < rechts.prioritaet
            }
            return links.wert > rechts.wert
        }?.wert
    }

    private static func prioritaet(fuer schluessel: String) -> Int? {
        let k = schluessel.lowercased()
        let ausschluss = ["completed", "received", "downloaded", "current",
                          "elapsed", "time", "date", "count", "status", "state"]
        guard !ausschluss.contains(where: k.contains) else { return nil }
        if k.contains("total") { return 0 }
        if k.contains("expected") { return 1 }
        if k == "size" || k == "filesize" || k.contains("bytes") { return 2 }
        return nil
    }

    private static func ganzeZahl(_ wert: Any) -> Int64? {
        guard let zahl = wert as? NSNumber,
              CFGetTypeID(zahl) != CFBooleanGetTypeID() else { return nil }
        return zahl.int64Value
    }

    // MARK: - Chromium-Familie

    private static var anwendungsSupport: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Application Support")
    }

    private static func chromiumHistoryDateien() -> [URL] {
        let fm = FileManager.default
        let basis = anwendungsSupport
        let ordner = [
            "Google/Chrome", "Google/Chrome Beta", "Google/Chrome Canary",
            "Google/Chrome for Testing", "Chromium", "BraveSoftware/Brave-Browser",
            "Microsoft Edge", "Vivaldi", "Arc/User Data",
            "Opera Software/Opera Stable", "Opera Software/Opera GX Stable",
        ]
        var gesehen = Set<String>()
        var resultate: [URL] = []
        func nimm(_ url: URL) {
            guard fm.fileExists(atPath: url.path), gesehen.insert(url.path).inserted else { return }
            resultate.append(url)
        }
        for relativ in ordner {
            let wurzel = basis.appendingPathComponent(relativ, isDirectory: true)
            guard fm.fileExists(atPath: wurzel.path) else { continue }
            nimm(wurzel.appendingPathComponent("History"))
            guard let kinder = try? fm.contentsOfDirectory(
                at: wurzel, includingPropertiesForKeys: [.isDirectoryKey],
                options: [.skipsHiddenFiles]) else { continue }
            for kind in kinder {
                var istOrdner: ObjCBool = false
                guard fm.fileExists(atPath: kind.path, isDirectory: &istOrdner),
                      istOrdner.boolValue else { continue }
                nimm(kind.appendingPathComponent("History"))
            }
        }
        return resultate
    }

    /// Liest die offenen Download-Zeilen aus einer Chromium-`History`-Datenbank.
    /// `state == 0` ist in Chromium `IN_PROGRESS`.
    static func chromiumGesamtgroesse(history: URL, anzeigeName: String) -> Int64? {
        mitDatenbank(history) { db in
            let sql = """
            SELECT target_path, total_bytes, state
            FROM downloads
            WHERE total_bytes > 0
            ORDER BY start_time DESC
            LIMIT 100
            """
            var stmt: OpaquePointer?
            guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK,
                  let stmt else { return nil }
            defer { sqlite3_finalize(stmt) }
            while sqlite3_step(stmt) == SQLITE_ROW {
                guard let pfadZeiger = sqlite3_column_text(stmt, 0) else { continue }
                let pfad = String(cString: pfadZeiger)
                let state = sqlite3_column_int(stmt, 2)
                guard state == 0,
                      dateinamePasst(pfad, anzeigeName: anzeigeName) else { continue }
                let total = sqlite3_column_int64(stmt, 1)
                if total > 0 { return total }
            }
            return nil
        }
    }

    // MARK: - Firefox

    private static func firefoxProfilOrdner() -> [URL] {
        let fm = FileManager.default
        let basis = anwendungsSupport.appendingPathComponent("Firefox", isDirectory: true)
        var pfade: [URL] = []
        let ini = basis.appendingPathComponent("profiles.ini")
        if let text = try? String(contentsOf: ini, encoding: .utf8) {
            for roh in text.split(whereSeparator: \.isNewline) {
                let zeile = roh.trimmingCharacters(in: .whitespaces)
                guard zeile.hasPrefix("Path=") else { continue }
                let wert = String(zeile.dropFirst("Path=".count))
                    .trimmingCharacters(in: .whitespaces)
                guard !wert.isEmpty else { continue }
                let url = wert.hasPrefix("/")
                    ? URL(fileURLWithPath: wert, isDirectory: true)
                    : basis.appendingPathComponent(wert, isDirectory: true)
                pfade.append(url)
            }
        }
        let profile = basis.appendingPathComponent("Profiles", isDirectory: true)
        if let kinder = try? fm.contentsOfDirectory(
            at: profile, includingPropertiesForKeys: [.isDirectoryKey],
            options: [.skipsHiddenFiles]) {
            pfade.append(contentsOf: kinder)
        }
        var gesehen = Set<String>()
        return pfade.filter { url in
            let db = url.appendingPathComponent("places.sqlite")
            guard fm.fileExists(atPath: db.path) else { return false }
            return gesehen.insert(db.path).inserted
        }
    }

    /// Liest die offenen Downloads aus `places.sqlite` (Firefox legt den
    /// Zielpfad als `downloads/destinationFileURI` und die Metadaten als JSON
    /// unter `downloads/metaData` ab).
    static func firefoxGesamtgroesse(places: URL, anzeigeName: String) -> Int64? {
        mitDatenbank(places) { db in
            let sql = """
            SELECT dest.content, meta.content
            FROM moz_annos AS dest
            JOIN moz_anno_attributes AS ad ON ad.id = dest.anno_attribute_id
            JOIN moz_annos AS meta ON meta.place_id = dest.place_id
            JOIN moz_anno_attributes AS am ON am.id = meta.anno_attribute_id
            WHERE ad.name = 'downloads/destinationFileURI'
              AND am.name = 'downloads/metaData'
            ORDER BY dest.id DESC
            """
            var stmt: OpaquePointer?
            guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK,
                  let stmt else { return nil }
            defer { sqlite3_finalize(stmt) }
            while sqlite3_step(stmt) == SQLITE_ROW {
                guard let zielZeiger = sqlite3_column_text(stmt, 0),
                      let metaZeiger = sqlite3_column_text(stmt, 1) else { continue }
                let ziel = String(cString: zielZeiger)
                let meta = String(cString: metaZeiger)
                let name = URL(string: ziel)?.lastPathComponent
                    ?? (ziel as NSString).lastPathComponent
                guard name.lowercased() == anzeigeName.lowercased() else { continue }
                if let groesse = firefoxGesamtgroesse(ausMetaData: meta) {
                    return groesse
                }
            }
            return nil
        }
    }

    /// Wertet Firefox' JSON-Metadaten aus. Rein und ohne Datenbank testbar.
    static func firefoxGesamtgroesse(ausMetaData text: String) -> Int64? {
        guard let daten = text.data(using: .utf8),
              let json = try? JSONSerialization.jsonObject(with: daten) as? [String: Any] else {
            return nil
        }
        for schluessel in ["fileSize", "totalBytes", "expectedSize", "total", "size"] {
            if let zahl = json[schluessel] as? NSNumber {
                let wert = zahl.int64Value
                if wert > 0 { return wert }
            }
        }
        return nil
    }

    // MARK: - Hilfen

    private static func dateinamePasst(_ pfad: String, anzeigeName: String) -> Bool {
        let kurz = (pfad as NSString).lastPathComponent.lowercased()
        let gesucht = anzeigeName.lowercased()
        if kurz == gesucht { return true }
        for endung in DynamicIslandDownloads.teilEndungen where kurz.hasSuffix(endung) {
            if String(kurz.dropLast(endung.count)) == gesucht { return true }
        }
        return false
    }

    private static func mitDatenbank<T>(_ url: URL, _ body: (OpaquePointer) -> T?) -> T? {
        var db: OpaquePointer?
        let flags = SQLITE_OPEN_READONLY | SQLITE_OPEN_NOMUTEX
        guard sqlite3_open_v2(url.path, &db, flags, nil) == SQLITE_OK, let db else {
            if let db { sqlite3_close(db) }
            return nil
        }
        defer { sqlite3_close(db) }
        sqlite3_busy_timeout(db, 150)
        return body(db)
    }
}
