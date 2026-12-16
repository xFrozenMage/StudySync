import Foundation

/// Einstellungen der dynamischen Insel.
///
/// Bewusst getrennt von `AppEinstellungen`: Die Insel ist ein abgeschlossener
/// Bereich mit eigener Lebensdauer. Alle Werte liegen in `UserDefaults`, damit
/// sie einen Neustart überleben; Standard ist überall „an“.
enum DynamicIslandEinstellungen {
    private static let defaults = UserDefaults.standard
    private static let aktivKey = "dynamicIsland.aktiv"
    private static let pluginPrefix = "dynamicIsland.plugin."

    /// Meldet, dass der Hauptschalter oder ein Plugin umgestellt wurde. Der
    /// Controller baut daraufhin Hotkey, Plugin-Liste und Sync-Anzeige neu auf.
    static let geaendert = Notification.Name("de.studysync.dynamicIslandEinstellungGeaendert")

    /// Hauptschalter. Aus = kein ⌥D, keine Insel, kein Sync-Ring an der Notch.
    static var aktiv: Bool {
        get { defaults.object(forKey: aktivKey) == nil ? true : defaults.bool(forKey: aktivKey) }
        set { defaults.set(newValue, forKey: aktivKey) }
    }

    /// Zeigt laufende Browser-Downloads als kleinen Ring an der Notch.
    static var downloadAnzeigeAktiv: Bool {
        get { defaults.object(forKey: "dynamicIsland.downloadAnzeige") == nil ? true : defaults.bool(forKey: "dynamicIsland.downloadAnzeige") }
        set { defaults.set(newValue, forKey: "dynamicIsland.downloadAnzeige") }
    }

    /// Ist ein einzelnes Plugin freigeschaltet? Unbekannte IDs gelten als an,
    /// damit ein später ergänztes Plugin nicht versehentlich fehlt.
    static func pluginAktiv(_ id: String) -> Bool {
        let key = pluginPrefix + id
        guard defaults.object(forKey: key) != nil else { return true }
        return defaults.bool(forKey: key)
    }

    static func setzePlugin(_ id: String, aktiv: Bool) {
        defaults.set(aktiv, forKey: pluginPrefix + id)
    }

    static func meldeAenderung() {
        NotificationCenter.default.post(name: geaendert, object: nil)
    }
}

/// Steuert die Teilen-Erweiterung „Zu Island hinzufügen“.
///
/// macOS blendet den Eintrag im Teilen-Menü nicht über eine API der App aus,
/// sondern über den Plug-in-Status von `pluginkit`. Ist die Ablage – oder die
/// ganze Insel – aus, wird die Erweiterung auf `ignore` gesetzt; beim
/// Einschalten wieder auf `use`. So verschwindet der Menüpunkt wirklich und
/// nicht nur optisch innerhalb von StudySync.
enum DynamicIslandTeilen {
    static let kennung = "de.studysync.ablage-share"
    private static let queue = DispatchQueue(label: "de.studysync.teilen-erweiterung")

    /// Der Menüpunkt gehört zur Ablage und zur Insel – beides muss an sein.
    static var verfuegbar: Bool {
        DynamicIslandEinstellungen.aktiv && DynamicIslandEinstellungen.pluginAktiv("ablage")
    }

    /// Reine Argumentliste, damit die Zuordnung ohne Prozess testbar ist.
    static func argumente(aktiv: Bool) -> [String] {
        ["-e", aktiv ? "use" : "ignore", "-i", kennung]
    }

    /// Wendet den aktuellen Zustand an. Läuft im Hintergrund, weil ein
    /// Prozessstart beim Öffnen der Einstellungen nicht bremsen soll.
    static func aktualisiere() {
        let aktiv = verfuegbar
        queue.async {
            let prozess = Process()
            prozess.executableURL = URL(fileURLWithPath: "/usr/bin/pluginkit")
            prozess.arguments = argumente(aktiv: aktiv)
            prozess.standardOutput = FileHandle.nullDevice
            prozess.standardError = FileHandle.nullDevice
            do {
                try prozess.run()
                prozess.waitUntilExit()
                if prozess.terminationStatus != 0 {
                    print("Teilen-Erweiterung: pluginkit endete mit \(prozess.terminationStatus)")
                }
            } catch {
                print("Teilen-Erweiterung konnte nicht umgestellt werden: \(error.localizedDescription)")
            }
        }
    }
}
