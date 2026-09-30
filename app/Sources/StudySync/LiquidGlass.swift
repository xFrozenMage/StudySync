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
                                colors: [
                                    Color.white.opacity(0.18),
                                    Color.primary.opacity(0.06)
                                ],
                                startPoint: .topLeading,
                                endPoint: .bottomTrailing
                            ),
                            lineWidth: 0.8
                        )
                )
                .shadow(color: Color.black.opacity(0.04), radius: 6, y: 2)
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
struct KartenKopf: View {
    let systemImage: String
    let tint: Color
    let titel: String

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: systemImage)
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(tint)
            Text(titel)
                .font(.system(size: 14, weight: .semibold, design: .rounded))
            Spacer()
        }
    }
}
