import SwiftUI

/// Segmentierte Auswahl im Stil von Variante D.
///
/// Bewusst kein `Picker` mit `.pickerStyle(.segmented)`: das Systemcontrol
/// malt auf macOS 26 Liquid-Glas in die Leiste – eine Optik, die im Rest des
/// Fensters nirgends mehr vorkommt.-track, Auswahl und Zähler kommen
/// deshalb aus `D`, wie bei allen anderen Auswahl-Flächen.
///
/// Verhalten bleibt wie beim Systemcontrol: Klick wählt, die Pfeiltasten
/// wandern segmentweise (darum `.focusable()`), das aktive Segment meldet
/// `isSelected` an VoiceOver.
struct LiquidGlassCapsuleSlider<T: Hashable>: View {
    let items: [T]
    @Binding var selection: T
    let title: (T) -> String
    var icon: ((T) -> String)? = nil
    var badge: ((T) -> Int)? = nil
    var segmentInnenrand: CGFloat = 10

    var body: some View {
        HStack(spacing: 2) {
            ForEach(Array(items.enumerated()), id: \.offset) { _, item in
                segment(item)
            }
        }
        .padding(2)
        .background(D.flaecheListe, in: Capsule())
        .overlay(Capsule().strokeBorder(D.randKarte, lineWidth: 1))
        .focusable()
        // Tastaturfokus bleibt für die Pfeiltasten erhalten, aber ohne Ring:
        // sonst legt macOS beim Klick auf ein Segment einen blauen Kasten um
        // die ganze Leiste. Die übrigen Auswahl-Flächen zeigen keinen Ring.
        .focusEffectDisabled()
        .onMoveCommand { richtung in
            switch richtung {
            case .left: waehleNachbar(-1)
            case .right: waehleNachbar(1)
            default: break
            }
        }
    }

    private var auswahlIndex: Int? {
        items.firstIndex { $0 == selection }
    }

    /// Springt klammerweise zum Nachbarn, am Rand bleibt die Auswahl stehen –
    /// so wie es das Systemcontrol macht.
    private func waehleNachbar(_ richtung: Int) {
        guard let index = auswahlIndex else { return }
        let ziel = min(max(index + richtung, 0), items.count - 1)
        guard ziel != index, !items.isEmpty else { return }
        selection = items[ziel]
    }

    private func segment(_ item: T) -> some View {
        let aktiv = item == selection
        return Button {
            selection = item
        } label: {
            HStack(spacing: 4) {
                if let icon = icon?(item) {
                    Image(systemName: icon)
                        .font(.system(size: 10, weight: .semibold))
                }
                Text(title(item))
                    .font(.system(size: 12, weight: aktiv ? .semibold : .regular,
                                  design: .rounded))
                    .lineLimit(1)
                if let b = badge?(item), b > 0 {
                    Text("\(b)")
                        .font(.system(size: 9, weight: .bold, design: .rounded))
                        .foregroundStyle(aktiv ? D.akzentFuellung : D.text2)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 1)
                        .background(aktiv ? AnyShapeStyle(Color.white.opacity(0.22))
                                           : AnyShapeStyle(D.akzentFuellung),
                                    in: Capsule())
                }
            }
            .foregroundStyle(aktiv ? Color.white : D.text2)
            .padding(.horizontal, segmentInnenrand)
            .frame(height: 24)
            .background {
                if aktiv {
                    Capsule().fill(D.akzentFuellung)
                }
            }
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(aktiv ? .isSelected : [])
    }
}
