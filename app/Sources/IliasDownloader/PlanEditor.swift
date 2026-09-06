import SwiftUI

struct PlanEditor: View {
    @Binding var plan: [String: String]

    private let tage = [
        ("montag", "Montag"), ("dienstag", "Dienstag"), ("mittwoch", "Mittwoch"),
        ("donnerstag", "Donnerstag"), ("freitag", "Freitag"),
        ("samstag", "Samstag"), ("sonntag", "Sonntag"),
    ]

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            ForEach(tage, id: \.0) { tag, label in
                HStack {
                    Text(label).frame(width: 90, alignment: .leading)
                    Toggle("", isOn: toggleBinding(tag))
                        .labelsHidden()
                    if let zeit = plan[tag], !zeit.isEmpty {
                        DatePicker(
                            "",
                            selection: dateBinding(tag, zeit),
                            displayedComponents: .hourAndMinute
                        )
                        .labelsHidden()
                        .frame(width: 120)
                    }
                }
            }
            Text("Zeiten sind Vorschläge für den späteren automatischen Sync (noch nicht aktiv).")
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
    }

    private func toggleBinding(_ tag: String) -> Binding<Bool> {
        Binding(
            get: { (plan[tag] ?? "").isEmpty == false },
            set: { on in
                if on {
                    plan[tag] = plan[tag] ?? "07:00"
                } else {
                    plan[tag] = ""
                }
            }
        )
    }

    private func dateBinding(_ tag: String, _ zeit: String) -> Binding<Date> {
        Binding(
            get: {
                let parts = zeit.split(separator: ":")
                let h = Int(parts.first ?? "7") ?? 7
                let m = Int(parts.count > 1 ? parts[1] : "0") ?? 0
                var cal = Calendar.current
                cal.timeZone = .current
                return cal.date(bySettingHour: h, minute: m, second: 0, of: Date()) ?? Date()
            },
            set: { date in
                let comps = Calendar.current.dateComponents([.hour, .minute], from: date)
                plan[tag] = String(format: "%02d:%02d", comps.hour ?? 0, comps.minute ?? 0)
            }
        )
    }
}