import SwiftUI

struct RegelChips: View {
    @Binding var woerter: [String]
    @State private var eingabe = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            FlowLayout {
                ForEach(woerter, id: \.self) { wort in
                    Chip(text: wort) {
                        woerter.removeAll { $0 == wort }
                    }
                }
            }
            HStack {
                TextField("Wort hinzufügen …", text: $eingabe)
                    .onSubmit {
                        let w = eingabe.trimmingCharacters(in: .whitespacesAndNewlines)
                        if !w.isEmpty && !woerter.contains(w) {
                            woerter.append(w)
                        }
                        eingabe = ""
                    }
                    .textFieldStyle(.roundedBorder)
                    .frame(maxWidth: 240)
                Button {
                    let w = eingabe.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !w.isEmpty && !woerter.contains(w) {
                        woerter.append(w)
                    }
                    eingabe = ""
                } label: {
                    Image(systemName: "plus.circle.fill")
                }
                .disabled(eingabe.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
    }
}

struct Chip: View {
    let text: String
    let onRemove: () -> Void

    var body: some View {
        HStack(spacing: 4) {
            Text(text)
            Button(action: onRemove) {
                Image(systemName: "xmark.circle.fill")
            }
            .buttonStyle(.plain)
            .foregroundStyle(.secondary)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 4)
        .background(Capsule().fill(Color.accentColor.opacity(0.15)))
        .overlay(Capsule().stroke(Color.accentColor.opacity(0.3)))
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