import SwiftUI

/// Segmentierte Auswahl mit echtem Systemverhalten.
///
/// Umsetzung ist bewusst ein `Picker` mit `.pickerStyle(.segmented)` und
/// nicht ein eigener Nachbau: nur so kommen Drag-Verhalten der Auswahl,
/// interaktives Glas, Hover/Pressed, Fokusring und die Darstellung bei
/// „Reduce Transparency“ bzw. Dark Mode vom System selbst. Auf macOS 26 ist
/// das Segment-Control dadurch automatisch ein echtes Liquid-Glas-Control –
/// außerhalb der Toolbar muss dafür nichts extra gesetzt werden. Ältere
/// Systeme zeigen automatisch die jeweilige Systemdarstellung, eine
/// `#available`-Verzweigung ist hier also nicht nötig.
///
/// Was das System-Control nicht kann, sind Icons und Zähler pro Segment.
/// Beides wird deshalb per Overlay darübergelegt; die Segmente selbst sind
/// exakt gleich breit, sodass die Positionen berechenbar sind.
struct LiquidGlassCapsuleSlider<T: Hashable>: View {
    let items: [T]
    @Binding var selection: T
    let title: (T) -> String
    var icon: ((T) -> String)? = nil
    var badge: ((T) -> Int)? = nil

    var body: some View {
        Picker("", selection: $selection) {
            ForEach(items, id: \.self) { item in
                if let icon = icon?(item) {
                    Label(title(item), systemImage: icon).tag(item)
                } else {
                    Text(title(item)).tag(item)
                }
            }
        }
        .pickerStyle(.segmented)
        .labelsHidden()
        // Auswahl in Akzent statt System-Orange – sonst stünde im Fenster ein
        // zweiter Akzent, den Variante D nicht kennt.
        .tint(D.akzent)
        .fixedSize()
        .overlay(alignment: .topLeading) {
            if badge != nil { badgeOverlay }
        }
    }

    /// Zähler oben rechts in das jeweilige Segment legen. Ohne
    /// `allowsHitTesting(false)` würden die Badges die Klicks des Pickers
    /// abfangen.
    @ViewBuilder
    private var badgeOverlay: some View {
        GeometryReader { geo in
            let segBreite = geo.size.width / CGFloat(max(items.count, 1))
            ForEach(Array(items.enumerated()), id: \.offset) { index, item in
                if let b = badge?(item), b > 0 {
                    Text("\(b)")
                        .font(.system(size: 9, weight: .bold, design: .rounded))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 1)
                        .background(D.akzentFuellung, in: Capsule())
                        .position(
                            x: segBreite * CGFloat(index) + segBreite - 9,
                            y: 4
                        )
                }
            }
        }
        .allowsHitTesting(false)
    }
}
