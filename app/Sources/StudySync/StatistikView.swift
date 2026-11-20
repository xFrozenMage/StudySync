import Combine
import SwiftUI

extension Notification.Name {
    static let statistikFensterOeffnen = Notification.Name("de.studysync.statistikFensterOeffnen")
    /// Wird nach jeder Zähler-Änderung bzw. dem Zurücksetzen gepostet,
    /// damit z. B. die Dashboard-Karte live mitziehen kann.
    static let statistikGeaendert = Notification.Name("de.studysync.statistikGeaendert")
}

/// Persistenz der Statistik-Zähler (UserDefaults, Bundle-Domain).
enum AppStatistiken {
    private static let defaults = UserDefaults.standard

    private static let kGeladen = "statistik.pdfsGeladen"
    private static let kAktualisiert = "statistik.pdfsAktualisiert"
    private static let kSyncOk = "statistik.syncsErfolgreich"
    private static let kSyncFehler = "statistik.syncsFehlgeschlagen"
    private static let kLetzterSync = "statistik.letzterSync"
    private static let kSeit = "statistik.seit"

    static var pdfsGeladen: Int { defaults.integer(forKey: kGeladen) }
    static var pdfsAktualisiert: Int { defaults.integer(forKey: kAktualisiert) }
    static var syncsErfolgreich: Int { defaults.integer(forKey: kSyncOk) }
    static var syncsFehlgeschlagen: Int { defaults.integer(forKey: kSyncFehler) }
    static var letzterSyncFehlgeschlagen: Bool {
        get { UserDefaults.standard.bool(forKey: "statistik.letzterSyncFehlgeschlagen") }
        set { UserDefaults.standard.set(newValue, forKey: "statistik.letzterSyncFehlgeschlagen") }
    }

    static var letzterSync: Date? {
        get { defaults.object(forKey: kLetzterSync) as? Date }
        set { defaults.set(newValue, forKey: kLetzterSync) }
    }
    static var seit: Date {
        get { defaults.object(forKey: kSeit) as? Date ?? Date() }
        set { defaults.set(newValue, forKey: kSeit) }
    }

    /// Legt den Startzeitpunkt der Zählung an, falls noch keiner existiert.
    static func starteZaehlung() {
        if defaults.object(forKey: kSeit) == nil {
            seit = Date()
        }
    }

    private static func inkrementiere(_ key: String) {
        defaults.set(defaults.integer(forKey: key) + 1, forKey: key)
    }

    static func pdfGeladen() {
        inkrementiere(kGeladen)
        NotificationCenter.default.post(name: .statistikGeaendert, object: nil)
    }
    static func pdfAktualisiert() {
        inkrementiere(kAktualisiert)
        NotificationCenter.default.post(name: .statistikGeaendert, object: nil)
    }
    static func syncErfolgreich() {
        inkrementiere(kSyncOk)
        letzterSync = Date()
        NotificationCenter.default.post(name: .statistikGeaendert, object: nil)
    }
    static func syncFehlgeschlagen() {
        inkrementiere(kSyncFehler)
        NotificationCenter.default.post(name: .statistikGeaendert, object: nil)
    }

    /// Setzt alle Zähler zurück und startet die Zählung von vorne.
    static func zuruecksetzen() {
        for key in [kGeladen, kAktualisiert, kSyncOk, kSyncFehler, kLetzterSync] {
            defaults.removeObject(forKey: key)
        }
        seit = Date()
        NotificationCenter.default.post(name: .statistikGeaendert, object: nil)
    }
}

/// Schnappschuss der Zähler für die Anzeige (UserDefaults sind nicht beobachtbar).
private struct StatistikSnapshot {
    let pdfsGeladen: Int
    let pdfsAktualisiert: Int
    let syncsErfolgreich: Int
    let syncsFehlgeschlagen: Int
    let seit: Date
    let letzterSync: Date?

    init() {
        pdfsGeladen = AppStatistiken.pdfsGeladen
        pdfsAktualisiert = AppStatistiken.pdfsAktualisiert
        syncsErfolgreich = AppStatistiken.syncsErfolgreich
        syncsFehlgeschlagen = AppStatistiken.syncsFehlgeschlagen
        seit = AppStatistiken.seit
        letzterSync = AppStatistiken.letzterSync
    }
}

/// Statistik-Fenster (erreichbar über „Einstellungen → Statistik…“).
struct StatistikView: View {
    @State private var zaehler = StatistikSnapshot()
    @State private var resetBestaetigung = false

    private let ticker = Timer.publish(every: 2, on: .main, in: .common).autoconnect()

    var body: some View {
        VStack(spacing: 0) {
            Form {
                Section {
                    LabeledContent("Dateien geladen", value: "\(zaehler.pdfsGeladen)")
                    LabeledContent("Dateien aktualisiert (Silent Updates)", value: "\(zaehler.pdfsAktualisiert)")
                    LabeledContent("Syncs erfolgreich", value: "\(zaehler.syncsErfolgreich)")
                    LabeledContent("Syncs fehlgeschlagen", value: "\(zaehler.syncsFehlgeschlagen)")
                } footer: {
                    if let letzter = zaehler.letzterSync {
                        Text("Letzter Sync: \(letzter.formatted(date: .abbreviated, time: .shortened))")
                    } else {
                        Text("Letzter Sync: noch keiner")
                    }
                }

                Section {
                    LabeledContent("Zählung seit", value: zaehler.seit.formatted(date: .abbreviated, time: .shortened))
                }
            }
            .formStyle(.grouped)

            // Unten links: Zurücksetzen
            HStack {
                Button("Zurücksetzen", role: .destructive) {
                    resetBestaetigung = true
                }
                Spacer()
            }
            .padding(.horizontal, 16)
            .padding(.bottom, 10)
        }
        .frame(width: 440, height: 320)
        .onAppear { zaehler = StatistikSnapshot() }
        .onReceive(ticker) { _ in zaehler = StatistikSnapshot() }
        .alert("Statistik zurücksetzen?", isPresented: $resetBestaetigung) {
            Button("Zurücksetzen", role: .destructive) {
                AppStatistiken.zuruecksetzen()
                zaehler = StatistikSnapshot()
            }
            Button("Abbrechen", role: .cancel) {}
        } message: {
            Text("Alle bisherigen Download- und Sync-Zahlen werden gelöscht. Die Zählung startet von vorne.")
        }
    }
}