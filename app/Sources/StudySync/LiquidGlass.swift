import SwiftUI

/// Wiederverwendbarer Karten-Style der App.
///
/// Ab macOS 26 ist das echte System-Liquid-Glas aktiv: `glassEffect` bringt
/// Material, Reflexionskante und Schatten selbst mit, deshalb wird in diesem
/// Zweig nichts zusätzlich gemalt. Ältere Systeme fallen auf die handgebaute
/// Karte aus Material, Verlaufskante und weichem Schatten zurück – so bleibt
/// das bisherige Erscheinungsbild erhalten, ohne das Deployment-Ziel anzuheben.
struct LiquidGlassCardModifier: ViewModifier {
    var cornerRadius: CGFloat = 14
    var padding: CGFloat = 16
    /// `true` bei Karten, die selbst ein Button sind – das Glas reagiert dann
    /// beim Drücken mit, statt nur statisch zu sein.
    var interaktiv: Bool = false

    @Environment(\.colorScheme) private var colorScheme

    @ViewBuilder
    func body(content: Content) -> some View {
        if #available(macOS 26.0, *) {
            if interaktiv {
                content
                    .padding(padding)
                    .glassEffect(
                        .regular.interactive(),
                        in: RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    )
            } else {
                content
                    .padding(padding)
                    .glassEffect(
                        .regular,
                        in: RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    )
            }
        } else {
            content
                .padding(padding)
                .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                        .stroke(
                            LinearGradient(
                                colors: colorScheme == .dark
                                    ? [
                                        Color.white.opacity(0.14),
                                        Color.white.opacity(0.04)
                                    ]
                                    : [
                                        Color.white.opacity(0.6),
                                        Color.primary.opacity(0.06)
                                    ],
                                startPoint: .topLeading,
                                endPoint: .bottomTrailing
                            ),
                            lineWidth: 0.8
                        )
                )
                .shadow(
                    color: Color.black.opacity(colorScheme == .dark ? 0.25 : 0.04),
                    radius: colorScheme == .dark ? 8 : 6,
                    y: 2
                )
        }
    }
}

extension View {
    func liquidGlassCard(
        cornerRadius: CGFloat = 14,
        padding: CGFloat = 16,
        interaktiv: Bool = false
    ) -> some View {
        modifier(
            LiquidGlassCardModifier(
                cornerRadius: cornerRadius,
                padding: padding,
                interaktiv: interaktiv
            )
        )
    }
}

/// Dezente Innenebene innerhalb einer Karte, um verwandte Zeilen zu gruppieren,
/// ohne Material auf Material zu stapeln.
struct LiquidGlassGruppeModifier: ViewModifier {
    var cornerRadius: CGFloat = 11
    var padding: CGFloat = 4

    func body(content: Content) -> some View {
        content
            .padding(padding)
            .background(Color.primary.opacity(0.03), in: RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .stroke(Color.primary.opacity(0.05), lineWidth: 0.6)
            )
    }
}

extension View {
    func liquidGlassGruppe(cornerRadius: CGFloat = 11, padding: CGFloat = 4) -> some View {
        modifier(LiquidGlassGruppeModifier(cornerRadius: cornerRadius, padding: padding))
    }
}

/// Kleine, halbtransparente Pill für Zähler und Zustände (z. B. „12 Stichworte").
/// Hält die Kanten, Abstände und Fontgrößen der Pillen im Kopf- und Chip-Bereich zusammen.
struct LiquidGlassPill: View {
    var text: String
    var systemImage: String?
    var tint: Color = .accentColor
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
        .foregroundStyle(aktiv ? tint : Color.secondary)
        .padding(.horizontal, 9)
        .padding(.vertical, 5)
        .background(
            Capsule()
                .fill(aktiv ? tint.opacity(0.15) : Color.primary.opacity(0.06))
        )
        .overlay(
            Capsule()
                .stroke(aktiv ? tint.opacity(0.25) : Color.primary.opacity(0.08), lineWidth: 0.6)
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
    let tint: Color
    let titel: String
    /// Ein Satz, der sagt, wofür der Abschnitt steht. Bei Listen, die man
    /// leicht für Filter hält, ist das der Unterschied zwischen beiden.
    var Untertitel: String?
    @ViewBuilder var aktion: AKtion

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: systemImage)
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(tint)
            VStack(alignment: .leading, spacing: 2) {
                Text(titel)
                    .font(.system(size: 14, weight: .semibold, design: .rounded))
                if let Untertitel {
                    Text(Untertitel)
                        .font(.system(size: 10, design: .rounded))
                        .foregroundStyle(.secondary)
                }
            }
            Spacer(minLength: 8)
            aktion
        }
    }
}

extension KartenKopf where AKtion == EmptyView {
    init(systemImage: String, tint: Color, titel: String, Untertitel: String? = nil) {
        self.init(systemImage: systemImage, tint: tint, titel: titel,
                  Untertitel: Untertitel, aktion: { EmptyView() })
    }
}
