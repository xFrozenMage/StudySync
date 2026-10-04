import SwiftUI

/// Karten-Optik der Variante D – bewusst ohne Material.
///
/// `glassEffect` und `ultraThinMaterial` bringen auf macOS 26 Reflexionskanten,
/// Unschärfe und Schatten mit. Auf dem dunklen Verlauf entstehen dadurch
/// zusätzliche Helligkeitsstufen, die es sonst nirgends gibt. Deshalb ist die
/// Karte hier nur noch: weiße Fläche 5 %, 1px-Rand Weiß 8 %, Radius 20.
///
/// Der Name bleibt, weil er an ~30 Aufrufstellen unverändert weitergeht – was
/// die Karte malt, hat nichts mit „Liquid Glass" zu tun.
struct LiquidGlassCardModifier: ViewModifier {
    var padding: CGFloat = 22

    func body(content: Content) -> some View {
        content
            .padding(padding)
            .background(
                D.flaecheKarte,
                in: RoundedRectangle(cornerRadius: D.kartenRadius, style: .continuous)
            )
            .overlay(
                RoundedRectangle(cornerRadius: D.kartenRadius, style: .continuous)
                    .strokeBorder(D.randKarte, lineWidth: 1)
            )
    }
}

extension View {
    func liquidGlassCard(padding: CGFloat = D.kartenInnenrand) -> some View {
        modifier(LiquidGlassCardModifier(padding: padding))
    }
}

/// Dezente Innenebene innerhalb einer Karte, um verwandte Zeilen zu gruppieren.
/// Weiß 8 %, Radius 12, kein eigener Rand – die 1px-Abstände zwischen den
/// Zeilen erzeugen die Trennlinien mit.
struct LiquidGlassGruppeModifier: ViewModifier {
    var cornerRadius: CGFloat = D.zeilenRadius
    var padding: CGFloat = 4

    func body(content: Content) -> some View {
        content
            .padding(padding)
            .background(
                D.flaecheListe,
                in: RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
            )
    }
}

extension View {
    func liquidGlassGruppe(cornerRadius: CGFloat = D.zeilenRadius, padding: CGFloat = 4) -> some View {
        modifier(LiquidGlassGruppeModifier(cornerRadius: cornerRadius, padding: padding))
    }
}

/// Kleine, flache Pill für Zähler und Zustände (z. B. „12 Stichworte").
///
/// Bewusst ohne Eigenfarbe: eine Pill, die ihre Farbe aus dem Aufrufer bekommt,
/// wäre in Variante D eine zweite Farbfläche im Kopf. Aktiv hebt sie sich nur
/// über den Akzent im Text ab.
struct LiquidGlassPill: View {
    var text: String
    var systemImage: String?
    /// Nur noch als Akzent für den Text, wenn `aktiv` ist – kein eigener Farbton.
    var tint: Color = D.akzent
    var aktiv: Bool = false

    var body: some View {
        HStack(spacing: 5) {
            if let systemImage {
                Image(systemName: systemImage)
                    .font(.system(size: 10, weight: .medium))
            }
            Text(text)
                .font(.system(size: 11, weight: .medium, design: .rounded))
                // Ein Umbruch würde die Pill in zwei Zeilen heben und damit
                // die Höhe der umgebenden Karte verändern.
                .lineLimit(1)
                .fixedSize()
        }
        .foregroundStyle(aktiv ? tint : D.text2)
        .padding(.horizontal, 9)
        .padding(.vertical, 5)
        .background(
            Capsule()
                .fill(aktiv ? D.flaecheAuswahl : D.flaecheListe)
        )
    }
}

/// Beschrifteter Abschnittskopf für die Karten: Icon und Titel in der
/// Hausschrift. Ersetzt die überall kopierte Icon-HStack-Text-Zeile.
///
/// `aktion` hängt die Bedienelemente des Abschnitts in dieselbe Zeile wie sein
/// Titel. Das ist der ganze Punkt: ein „+ Quelle hinzufügen", das eine Zeile
/// über seiner Liste steht, gilt optisch für alles darüber und darunter. Liegt
/// es im Kopf der Karte, die es betrifft, kann die Zuordnung nicht mehr
/// falsch gelesen werden.
struct KartenKopf<AKtion: View>: View {
    let systemImage: String
    let titel: String
    /// Ein Satz, der sagt, wofür der Abschnitt steht. Bei Listen, die man
    /// leicht für Filter hält, ist das der Unterschied zwischen beiden.
    var Untertitel: String?
    @ViewBuilder var aktion: AKtion

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: systemImage)
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(D.akzent)
            VStack(alignment: .leading, spacing: 2) {
                Text(titel)
                    .font(.system(size: 14, weight: .semibold, design: .rounded))
                    .foregroundStyle(D.text)
                if let Untertitel {
                    Text(Untertitel)
                        .font(.system(size: 10, design: .rounded))
                        .foregroundStyle(D.text2)
                }
            }
            Spacer(minLength: 8)
            aktion
        }
    }
}

extension KartenKopf where AKtion == EmptyView {
    init(systemImage: String, titel: String, Untertitel: String? = nil) {
        self.init(systemImage: systemImage, titel: titel,
                  Untertitel: Untertitel, aktion: { EmptyView() })
    }
}