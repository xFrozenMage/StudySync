import SwiftUI

struct PlanEditor: View {
    @Binding var plan: [String: String]
    var onAenderung: (() -> Void)? = nil

    private let tage = [
        ("montag", "Montag"), ("dienstag", "Dienstag"), ("mittwoch", "Mittwoch"),
        ("donnerstag", "Donnerstag"), ("freitag", "Freitag"),
        ("samstag", "Samstag"), ("sonntag", "Sonntag"),
    ]

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            ForEach(tage, id: \.0) { tag, label in
                let an = !(plan[tag] ?? "").isEmpty
                HStack(spacing: 8) {
                    // Toggle nur über das Icon (sonst verschluckt die Zeile Klicks
                    // auf den eingebetteten DatePicker).
                    Button {
                        if an {
                            plan.removeValue(forKey: tag)
                        } else {
                            plan[tag] = "07:00"
                        }
                        onAenderung?()
                    } label: {
                        Image(systemName: an ? "checkmark.square.fill" : "square")
                            .foregroundStyle(an ? Color.accentColor : Color.secondary)
                    }
                    .buttonStyle(.plain)
                    Text(label)
                    if an {
                        DatePicker(
                            "",
                            selection: dateBinding(tag),
                            displayedComponents: .hourAndMinute
                        )
                        .labelsHidden()
                        .frame(width: 110)
                        .help("Uhrzeit für den automatischen Sync")
                    }
                    Spacer()
                }
            }
            Text("Ausgewählte Tage werden jeden Termin automatisch zur eingestellten Uhrzeit gesynct (App läuft oder per LaunchAgent).")
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
    }

    private func dateBinding(_ tag: String) -> Binding<Date> {
        Binding(
            get: {
                let zeit = plan[tag] ?? "07:00"
                let parts = zeit.split(separator: ":")
                let h = Int(parts.first ?? "7") ?? 7
                let m = Int(parts.count > 1 ? parts[1] : "0") ?? 0
                return Calendar.current.date(bySettingHour: h, minute: m, second: 0, of: Date()) ?? Date()
            },
            set: { date in
                let comps = Calendar.current.dateComponents([.hour, .minute], from: date)
                plan[tag] = String(format: "%02d:%02d", comps.hour ?? 0, comps.minute ?? 0)
                onAenderung?()
            }
        )
    }
}