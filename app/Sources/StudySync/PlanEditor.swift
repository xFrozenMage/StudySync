import SwiftUI

struct PlanEditor: View {
    @Binding var plan: [String: [String]]
    var onAenderung: (() -> Void)? = nil

    private let tage = [
        ("montag", "Montag"), ("dienstag", "Dienstag"), ("mittwoch", "Mittwoch"),
        ("donnerstag", "Donnerstag"), ("freitag", "Freitag"),
        ("samstag", "Samstag"), ("sonntag", "Sonntag"),
    ]

    private let maxZeitenProTag = 4

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            ForEach(tage, id: \.0) { tag, label in
                let zeiten = plan[tag] ?? []
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 8) {
                        // Toggle nur über das Icon (sonst verschluckt die Zeile Klicks
                        // auf die eingebetteten DatePicker).
                        Button {
                            if zeiten.isEmpty {
                                plan[tag] = ["07:00"]
                            } else {
                                plan.removeValue(forKey: tag)
                            }
                            onAenderung?()
                        } label: {
                            Image(systemName: zeiten.isEmpty ? "square" : "checkmark.square.fill")
                                .foregroundStyle(zeiten.isEmpty ? Color.secondary : Color.accentColor)
                        }
                        .buttonStyle(.plain)
                        Text(label)
                        ForEach(zeiten.indices, id: \.self) { i in
                            DatePicker(
                                "",
                                selection: dateBinding(tag, index: i),
                                displayedComponents: .hourAndMinute
                            )
                            .labelsHidden()
                            .frame(width: 96)
                            .help("Uhrzeit für den automatischen Sync")
                        }
                        if !zeiten.isEmpty {
                            Button {
                                var neu = zeiten
                                neu.append("07:00")
                                plan[tag] = neu
                                onAenderung?()
                            } label: {
                                Image(systemName: "plus.circle")
                            }
                            .buttonStyle(.plain)
                            .disabled(zeiten.count >= maxZeitenProTag)
                            .help("Weitere Uhrzeit hinzufügen")
                            if zeiten.count > 1 {
                                Button {
                                    var neu = zeiten
                                    neu.removeLast()
                                    if neu.isEmpty {
                                        plan.removeValue(forKey: tag)
                                    } else {
                                        plan[tag] = neu
                                    }
                                    onAenderung?()
                                } label: {
                                    Image(systemName: "minus.circle")
                                }
                                .buttonStyle(.plain)
                                .help("Letzte Uhrzeit entfernen")
                            }
                        }
                        Spacer()
                    }
                }
            }
            Text("Ausgewählte Tage werden jeden Termin automatisch zur eingestellten Uhrzeit gesynct (App läuft im Hintergrund). Mehrere Uhrzeiten pro Tag sind möglich.")
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
    }

    private func dateBinding(_ tag: String, index: Int) -> Binding<Date> {
        Binding(
            get: {
                let zeiten = plan[tag] ?? []
                let zeit = index < zeiten.count ? zeiten[index] : "07:00"
                let parts = zeit.split(separator: ":")
                let h = Int(parts.first ?? "7") ?? 7
                let m = Int(parts.count > 1 ? parts[1] : "0") ?? 0
                return Calendar.current.date(bySettingHour: h, minute: m, second: 0, of: Date()) ?? Date()
            },
            set: { date in
                let comps = Calendar.current.dateComponents([.hour, .minute], from: date)
                var zeiten = plan[tag] ?? []
                if index < zeiten.count {
                    zeiten[index] = String(format: "%02d:%02d", comps.hour ?? 0, comps.minute ?? 0)
                    plan[tag] = zeiten
                }
                onAenderung?()
            }
        )
    }
}