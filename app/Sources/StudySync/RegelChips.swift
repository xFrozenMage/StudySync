import SwiftUI

struct RegelChips: View {
    @Binding var woerter: [String]
    @State private var eingabe = ""

    private func hinzufuegen() {
        let w = eingabe.trimmingCharacters(in: .whitespacesAndNewlines)
        if !w.isEmpty && !woerter.contains(w) {
            withAnimation(.spring(response: 0.3, dampingFraction: 0.7)) {
                woerter.append(w)
            }
        }
        eingabe = ""
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            FlowLayout {
                ForEach(woerter, id: \.self) { wort in
                    Chip(text: wort) {
                        withAnimation(.spring(response: 0.3, dampingFraction: 0.7)) {
                            woerter.removeAll { $0 == wort }
                        }
                    }
                }
            }
            HStack(spacing: 6) {
                Image(systemName: "tag.fill")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                TextField("Wort hinzufügen …", text: $eingabe)
                    .textFieldStyle(.plain)
                    .font(.system(size: 12, design: .rounded))
                    .onSubmit { hinzufuegen() }
                if !eingabe.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    Button(action: hinzufuegen) {
                        Image(systemName: "plus.circle.fill")
                            .font(.system(size: 14))
                            .foregroundStyle(Color.accentColor)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .background(.ultraThinMaterial, in: Capsule())
            .overlay(Capsule().stroke(Color.primary.opacity(0.1), lineWidth: 0.8))
            .frame(maxWidth: 240)
        }
    }
}

struct Chip: View {
    let text: String
    let onRemove: () -> Void
    @State private var hovered = false

    var body: some View {
        HStack(spacing: 6) {
            Text(text)
                .font(.system(size: 12, weight: .medium, design: .rounded))
            Button(action: onRemove) {
                Image(systemName: "xmark")
                    .font(.system(size: 9, weight: .bold))
            }
            .buttonStyle(.plain)
            .foregroundStyle(.secondary)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 4)
        .background(
            Capsule()
                .fill(hovered ? Color.accentColor.opacity(0.18) : Color.accentColor.opacity(0.12))
        )
        .overlay(Capsule().stroke(Color.accentColor.opacity(0.25), lineWidth: 0.8))
        .onHover { hovered = $0 }
        .animation(.easeInOut(duration: 0.15), value: hovered)
    }
}

struct FlowLayout: Layout {
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? .infinity
        var x: CGFloat = 0, y: CGFloat = 0, rowHeight: CGFloat = 0
        for v in subviews {
            let s = v.sizeThatFits(.unspecified)
            if x + s.width > width, x > 0 {
                x = 0
                y += rowHeight + 6
                rowHeight = 0
            }
            x += s.width + 6
            rowHeight = max(rowHeight, s.height)
        }
        return CGSize(width: width, height: y + rowHeight)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var x = bounds.minX, y = bounds.minY, rowHeight: CGFloat = 0
        for v in subviews {
            let s = v.sizeThatFits(.unspecified)
            if x + s.width > bounds.maxX, x > bounds.minX {
                x = bounds.minX
                y += rowHeight + 6
                rowHeight = 0
            }
            v.place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(s))
            x += s.width + 6
            rowHeight = max(rowHeight, s.height)
        }
    }
}