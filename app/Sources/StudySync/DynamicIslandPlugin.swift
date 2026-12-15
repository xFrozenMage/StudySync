import SwiftUI

/// Ein Baustein der dynamischen Insel.
///
/// Die Insel selbst kennt keine Inhalte – sie hat nur einen Kopf mit einem
/// Knopf je Plugin und zeigt darunter den Inhalt des gewählten Plugins. Ein
/// neues Plugin besteht deshalb aus: diesem Protokoll erfüllen und in
/// `DynamicIslandController` in die Liste hängen. Am Fenster, an ⌥D und am
/// Design muss dafür nichts geändert werden.
@MainActor
protocol DynamicIslandPlugin: Identifiable {
    /// Stabile Kennung – sie merkt sich, welches Plugin zuletzt offen war.
    var id: String { get }
    var titel: String { get }
    var symbol: String { get }
    /// Höhe des Inhalts in Punkten (ohne Notch-Streifen, Kopfzeile und Rand).
    /// Die Insel ist nur so hoch wie das gewählte Plugin – die Ablage braucht
    /// deutlich weniger Platz als die Dateiliste.
    var inhaltHoehe: CGFloat { get }
    /// Gewünschte Fensterbreite. Die Ablage kommt mit einer schmalen Fläche
    /// aus; nur die Dateien-Ansicht braucht Platz für Spalten und Filter.
    var breite: CGFloat { get }
    func inhalt() -> AnyView
}

/// Beschreibung eines Plugins für die Einstellungen.
///
/// Bewusst statisch und ohne Store-Abhängigkeiten: Die Einstellungen müssen
/// die Liste zeigen können, ohne die Plugins (und damit Dateiscans) zu bauen.
/// Die IDs müssen zu den `id`-Werten der Plugins passen.
struct DynamicIslandPluginInfo: Identifiable {
    let id: String
    let titel: String
    let beschreibung: String
    let symbol: String
    let hilfe: String
}

enum DynamicIslandPluginKatalog {
    static let alle: [DynamicIslandPluginInfo] = [
        DynamicIslandPluginInfo(
            id: "ablage",
            titel: "Ablage",
            beschreibung: "Dateien kurz ablegen und später wiederfinden.",
            symbol: "tray.full.fill",
            hilfe: "Zeigt die Ablage als Reihe von Vorschaukarten. Ausgeschaltet verschwindet auch „Zu Island hinzufügen“ aus dem Teilen-Menü von macOS."
        ),
        DynamicIslandPluginInfo(
            id: "dateien",
            titel: "Dateien",
            beschreibung: "Alle Fächerdateien durchsuchen und neue Dateien einsortieren.",
            symbol: "folder.fill",
            hilfe: "Zeigt die kompakte Suche über alle heruntergeladenen Fächerdateien – ohne das Hauptfenster zu öffnen. Ziehe eine Datei auf die Insel, um sie einem Fach und einer Kategorie zuzuordnen."
        ),
    ]
}

/// Plugin 1: die kurzfristige Datei-Ablage.
struct AblagePlugin: DynamicIslandPlugin {
    let id = "ablage"
    let titel = "Ablage"
    let symbol = "tray.full.fill"
    let inhaltHoehe: CGFloat = 112
    let breite: CGFloat = 400

    let store: AblageStore

    func inhalt() -> AnyView {
        AnyView(AblageInselView(store: store))
    }
}

/// Plugin 2: die vereinfachte Dateien-Ansicht aller Fächer.
struct DateienPlugin: DynamicIslandPlugin {
    let id = "dateien"
    let titel = "Dateien"
    let symbol = "folder.fill"
    let inhaltHoehe: CGFloat = 260
    let breite: CGFloat = 880

    let model: AppModel
    let index: DateienIndexStore
    let einlagerung: DropFlowModel

    func inhalt() -> AnyView {
        AnyView(DateienInselView(model: model, index: index,
                                 einlagerung: einlagerung))
    }
}
