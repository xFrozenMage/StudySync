import AppKit
import EventKit
import Foundation

/// Legt bestätigte Abgabetermine in der Erinnerungen-App an (EventKit).
final class ErinnerungenStore {
    static let shared = ErinnerungenStore()
    private let store = EKEventStore()

    func bestaetige(termin: Abgabetermin, fachName: String, hinweisDatum: String) {
        store.requestFullAccessToReminders { [weak self] granted, _ in
            DispatchQueue.main.async {
                guard let self else { return }
                guard granted else {
                    fputs("Erinnerungen-Zugriff verweigert\n", stderr)
                    return
                }
                let er = EKReminder(eventStore: self.store)
                er.title = "\(fachName): \(hinweisDatum)"
                er.notes = "Abgabe-Quelle: \(termin.quelle)"
                if let d = termin.datum {
                    let cal = Calendar.autoupdatingCurrent
                    let comps = cal.dateComponents([.year, .month, .day, .hour, .minute], from: d)
                    er.dueDateComponents = comps
                    er.startDateComponents = comps
                }
                if let calendar = self.store.calendars(for: .reminder)
                    .first(where: { $0.title.caseInsensitiveCompare("Uni Aufgaben") == .orderedSame }) {
                    er.calendar = calendar
                } else if let calendar = self.store.defaultCalendarForNewReminders() {
                    er.calendar = calendar
                } else {
                    er.calendar = self.store.calendars(for: .reminder).first
                }
                do {
                    try self.store.save(er, commit: true)
                } catch {
                    fputs("Erinnerung konnte nicht gespeichert werden: \(error)\n", stderr)
                }
            }
        }
    }

    func oeffneErinnerungen() {
        NSWorkspace.shared.open(URL(fileURLWithPath: "/System/Applications/Reminders.app"))
    }
}