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
                guard let self, granted else { return }
                let er = EKReminder(eventStore: self.store)
                er.title = "\(fachName): \(hinweisDatum)"
                er.notes = "Abgabe-Quelle: \(termin.quelle)"
                if let d = termin.datum {
                    let cal = Calendar.autoupdatingCurrent
                    let comps = cal.dateComponents([.year, .month, .day, .hour, .minute], from: d)
                    er.dueDateComponents = comps
                    er.startDateComponents = comps
                }
                er.calendar = self.store.defaultCalendarForNewReminders()
                try? self.store.save(er, commit: true)
            }
        }
    }

    func oeffneErinnerungen() {
        NSWorkspace.shared.open(URL(fileURLWithPath: "/System/Applications/Reminders.app"))
    }
}