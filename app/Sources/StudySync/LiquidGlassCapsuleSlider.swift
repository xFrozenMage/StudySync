import SwiftUI

/// Ein nativer macOS/visionOS Liquid-Glass-Schieberegler (Capsule-Track mit gleitender Capsule-Pill).
struct LiquidGlassCapsuleSlider<T: Hashable>: View {
    let items: [T]
    @Binding var selection: T
    let title: (T) -> String
    var icon: ((T) -> String)? = nil
    var badge: ((T) -> Int)? = nil
    @Namespace private var sliderNamespace

    var body: some View {
        HStack(spacing: 2) {
            ForEach(items, id: \.self) { item in
                let aktiv = selection == item
                Button {
                    withAnimation(.spring(response: 0.28, dampingFraction: 0.78)) {
                        selection = item
                    }
                } label: {
                    HStack(spacing: 5) {
                        if let icon = icon?(item) {
                            Image(systemName: icon)
                                .font(.system(size: 11, weight: aktiv ? .semibold : .medium))
                        }
                        Text(title(item))
                            .font(.system(size: 12, weight: aktiv ? .semibold : .medium, design: .rounded))

                        if let b = badge?(item), b > 0 {
                            Text("\(b)")
                                .font(.system(size: 9, weight: .bold, design: .rounded))
                                .foregroundStyle(.white)
                                .padding(.horizontal, 5)
                                .padding(.vertical, 1)
                                .background(Color.orange, in: Capsule())
                        }
                    }
                    .foregroundStyle(aktiv ? Color.primary : Color.secondary)
                    .padding(.horizontal, 11)
                    .padding(.vertical, 5)
                    .background {
                        if aktiv {
                            Capsule()
                                .fill(Color.white.opacity(0.18))
                                .overlay(
                                    Capsule()
                                        .stroke(Color.white.opacity(0.24), lineWidth: 0.6)
                                )
                                .shadow(color: Color.black.opacity(0.16), radius: 3, y: 1)
                                .matchedGeometryEffect(id: "liquidPill", in: sliderNamespace)
                        }
                    }
                }
                .buttonStyle(.plain)
            }
        }
        .padding(3)
        .background(
            Capsule()
                .fill(.ultraThinMaterial)
                .overlay(
                    Capsule()
                        .fill(Color.white.opacity(0.06))
                )
        )
        .overlay(
            Capsule()
                .stroke(
                    LinearGradient(
                        colors: [
                            Color.white.opacity(0.24),
                            Color.white.opacity(0.08)
                        ],
                        startPoint: .top,
                        endPoint: .bottom
                    ),
                    lineWidth: 0.8
                )
        )
        .shadow(color: Color.black.opacity(0.08), radius: 5, y: 2)
    }
}
