import SwiftUI

/// Farb- und Maßvorgaben der Variante D: dunkel, ruhig, flach.
///
/// Der ganze Look hängt an genau zwei Dingen – dunkler Grund und weiße
/// Halbtransparenz-Flächen. Deshalb stehen die Werte hier zentral statt
/// verteilt in den Views: eine Fläche, die an einer Stelle 5 % Weiß hat und an
/// anderer 8 %, fällt auf dunklem Grund sofort auf, ohne dass man sie
/// benennen kann.
///
/// Es gibt bewusst nur EINEN Akzent (Blau) und EINEN Farbwert für Erfolg
/// (Grün, ausschließlich der Statuspunkt). Türkis, Magenta und Lila sind
/// keine Akzente mehr, sondern Quelleneigenschaften – die sieht man nur noch,
/// wo eine Quelle genannt wird.
enum D {
    // MARK: - Fenster

    static let fensterOben = Color(hex: 0x1b1d23)
    static let fensterUnten = Color(hex: 0x121316)

    // MARK: - Text

    static let text = Color(hex: 0xf5f5f7)
    static let text2 = Color(hex: 0xa1a1a6)
    static let textPfad = Color(hex: 0xc7c7cc)

    // MARK: - Akzent & Status

    /// Text, Icons, Links, Tab-Linie.
    static let akzent = Color(hex: 0x4da3ff)
    /// Nur die Füllung des Sync-Buttons, weiße Schrift darauf.
    static let akzentFuellung = Color(hex: 0x0071e3)

    static let statusGruen = Color(hex: 0x32d74b)
    static let statusRot = Color(hex: 0xff453a)

    // MARK: - Flächen

    static let flaecheSidebar = Color.white.opacity(0.04)
    static let flaecheKarte = Color.white.opacity(0.05)
    static let flaecheAuswahl = Color.white.opacity(0.10)
    static let flaecheSuche = Color.white.opacity(0.07)
    /// Container der drei Zeilen in der Sync-Karte. Erzeugt die Trennlinien
    /// zwischen den Zeilen mit, zusammen mit dem 1px-Abstand zwischen ihnen.
    static let flaecheListe = Color.white.opacity(0.08)
    static let zeile = Color(hex: 0x202227)
    static let pfadBox = Color.black.opacity(0.28)

    // MARK: - Linien

    static let randKarte = Color.white.opacity(0.08)
    static let trennSidebar = Color.white.opacity(0.06)
    static let trennTabs = Color.white.opacity(0.08)

    // MARK: - Maße

    static let sidebarBreite: CGFloat = 232
    /// Seitlicher Innenabstand des Hauptbereichs (Kopf, Tabs, Karten).
    static let inhaltRand: CGFloat = 36
    /// Abstand zwischen den Tab-Beschriftungen.
    static let tabAbstand: CGFloat = 26
    /// Abstand zwischen der Tab-Linie und dem Kartenraster.
    static let rasterRand: CGFloat = 36
    static let kartenRadius: CGFloat = 20
    static let zeilenRadius: CGFloat = 12
    static let pfadRadius: CGFloat = 10
    static let zeilenHoehe: CGFloat = 44
    static let sidebarZeilenHoehe: CGFloat = 32
    static let zeilenRadiusSidebar: CGFloat = 10
    /// Höhe der Kopfzeile des Hauptbereichs. Der Wert ist bewusst größer als
    /// die Zeile selbst: Titel, Suchfeld, Menü und Sync stehen auf gleicher
    /// Höhe, und darüber muss bis zum Fensterrand Luft bleiben – sonst klebt
    /// die Überschrift direkt an der Titelleiste. 124 pt ergibt eine
    /// Oberkante der Überschrift bei rund 69 pt und eine Kontrollzeilen-Mitte
    /// bei 92 pt.
    static let kopfHoehe: CGFloat = 124
    /// Abstand vom oberen Fensterrand bis zum Kopfblock. Steht fest statt
    /// mittig, damit eine kleinere Überschrift den Luftraum nicht wieder
    /// schrumpft: 26pt Titel plus 13pt Zeile ergeben mit 64pt weiterhin
    /// eine Oberkante der Überschrift bei rund 69pt.
    static let kopfAbstandOben: CGFloat = 64
    /// Innenabstand einer Karte. Der Wert der Übersichtskarten gilt für
    /// alle Reiter, sonst springt es beim Wechsel zwischen den Reitern.
    static let kartenInnenrand: CGFloat = 16
    static let inhaltHoehe: CGFloat = 30
    /// Unterhalb dieser Breite des Hauptbereichs stapeln sich die Karten.
    static let einspaltBreite: CGFloat = 760
}

extension Color {
    /// 24-Bit-RGB wie in der Spezifikation (`0x1b1d23` = `#1b1d23`).
    init(hex: UInt32) {
        self.init(
            .sRGB,
            red: Double((hex >> 16) & 0xff) / 255,
            green: Double((hex >> 8) & 0xff) / 255,
            blue: Double(hex & 0xff) / 255,
            opacity: 1
        )
    }
}

/// Der Verlauf des ganzen Fensters.
///
/// Er wird nicht hinter die NavigationSplitView gelegt, sondern in jede Spalte
/// selbst: der Split-View malt seinen eigenen, undurchsichtigen Hintergrund
/// (`windowBackgroundColor`) und würde alles überdecken, was dahinter liegt.
/// Beide Spalten sind gleich hoch, deshalb läuft der Verlauf waagerecht
/// passend ineinander.
struct DVerlauf: View {
    var body: some View {
        LinearGradient(
            colors: [D.fensterOben, D.fensterUnten],
            startPoint: UnitPoint(x: 0.33, y: 0),
            endPoint: UnitPoint(x: 0.67, y: 1)
        )
    }
}

extension Color {
    /// Für Stellen, die ein `NSColor` brauchen, z. B. der Fensterrahmen.
    var alsNSColor: NSColor { NSColor(self) }
}

extension View {
    /// Fensterhintergrund der Spalte. `weiss` legt eine weiße Fläche darüber –
    /// die Sidebar braucht Weiß 4 %, der Hauptbereich gar nichts.
    func dHintergrund(_ weiss: Double? = nil) -> some View {
        background {
            ZStack {
                DVerlauf()
                if let weiss {
                    Color.white.opacity(weiss)
                }
            }
            .ignoresSafeArea()
        }
    }
}

/// Die Karten-Optik der Variante D: weiße Fläche 5 %, 1px Rand, Radius 20,
/// kein Schatten und kein Verlauf.
///
/// Bewusst kein `glassEffect` und kein Material – beides bringt auf macOS 26
/// Reflexionskanten und Schatten mit, beides ist hier ausgeschlossen.
struct DKarteModifier: ViewModifier {
    var radius: CGFloat
    var padding: CGFloat

    func body(content: Content) -> some View {
        content
            .padding(padding)
            .background(
                D.flaecheKarte,
                in: RoundedRectangle(cornerRadius: radius, style: .continuous)
            )
            .overlay(
                RoundedRectangle(cornerRadius: radius, style: .continuous)
                    .strokeBorder(D.randKarte, lineWidth: 1)
            )
    }
}

extension View {
    /// Parameterlose Karte (Radius 20, Innenabstand 22) – der Normalfall der
    /// Übersicht. `padding` bleibt frei wählbar, weil die Sync-Karte mit 26
    /// und die Kennzahl-Karten mit 20/22 arbeiten.
    func dKarte(padding: CGFloat = 22, radius: CGFloat = D.kartenRadius) -> some View {
        modifier(DKarteModifier(radius: radius, padding: padding))
    }
}

/// Die Trennlinie der Variante D: 1px Weiß 8 %.
///
/// `Divider()` malt eine Systemlinie, die je nach Einstellung heller ist als
/// der Kartenrand – auf dem dunklen Grund fällt sie dann auf. Hier ist sie
/// darum ein Rechteck mit genau `D.trennTabs`.
struct DTrennlinie: View {
    var body: some View {
        Rectangle()
            .fill(D.trennTabs)
            .frame(height: 1)
    }
}

// MARK: - Schrift

extension View {
    /// Zeichnungsabstand – für große Zahlen und der Fachtitel.
    func dEnger() -> some View { tracking(-0.02) }

    /// Beschriftung über einem Wert (12, #a1a1a6).
    func dLabel() -> some View {
        font(.system(size: 12, design: .rounded))
            .foregroundStyle(D.text2)
    }

    /// Großer Wert in einer Karte (22, 600).
    func dKennzahl() -> some View {
        font(.system(size: 22, weight: .semibold, design: .rounded))
            .foregroundStyle(D.text)
    }

    /// Zeilen-Label links (14, #f5f5f7).
    func dZeilenLabel() -> some View {
        font(.system(size: 14, design: .rounded))
            .foregroundStyle(D.text)
    }

    /// Zeilen-Wert rechts (14, #a1a1a6).
    func dZeilenWert() -> some View {
        font(.system(size: 14, design: .rounded))
            .foregroundStyle(D.text2)
    }

    /// Linkartiger Text ohne Unterstreichung, 13, #4da3ff.
    func dLink() -> some View {
        font(.system(size: 13, design: .rounded))
            .foregroundStyle(D.akzent)
    }

    /// Nebenaktion als Knopf im Linkstil (12, medium, #4da3ff) – für
    /// „Auswählen …“ und vergleichbare Klickziele in Dialogen.
    func dLinkKnopf() -> some View {
        buttonStyle(.plain)
            .font(.system(size: 12, weight: .medium, design: .rounded))
            .foregroundStyle(D.akzent)
    }
}
