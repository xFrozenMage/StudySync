import ServiceManagement
import SwiftUI
import UserNotifications

/// Status des im Schlüsselbund hinterlegten Auto-Login-Passworts.
enum PasswortStatus: Equatable {
    case unbekannt
    case gespeichert(benutzer: String)
    case nichtGespeichert
    case fehler
}

/// Einstellungen-Fenster (erreichbar über „IliasDownloader → Einstellungen…“).
struct EinstellungenView: View {
    @State private var abgabenVorschlaege = AppEinstellungen.abgabenVorschlaege
    @State private var benachrichtigungsTon = AppEinstellungen.benachrichtigungsTon
    @State private var autoSyncAktiv = AppEinstellungen.autoSyncAktiv
    @State private var beimAnmeldenStarten = AppEinstellungen.beimAnmeldenStarten
    @State private var autoLoginAktiv = AppEinstellungen.autoLoginAktiv
    @State private var benutzer = AppEinstellungen.autoLoginBenutzer
    @State private var passwort = ""
    @State private var hinweisStil: String = "…"
    @State private var stilBanner = true
    @State private var passwortStatus: PasswortStatus = .unbekannt
    @State private var zeigeBeendenWarnung = false

    var body: some View {
        Form {
            Section {
                Toggle("Abgabetermine vorschlagen", isOn: $abgabenVorschlaege)
                    .onChange(of: abgabenVorschlaege) { AppEinstellungen.abgabenVorschlaege = $0 }
                Toggle("Ton abspielen", isOn: $benachrichtigungsTon)
                    .onChange(of: benachrichtigungsTon) { AppEinstellungen.benachrichtigungsTon = $0 }
                Toggle("Automatischer Sync (Vortags-Plan)", isOn: $autoSyncAktiv)
                    .onChange(of: autoSyncAktiv) { AppEinstellungen.autoSyncAktiv = $0 }
            } header: {
                Text("Allgemein")
            } footer: {
                Text("Vorschläge erscheinen nur für Abgaben, die du noch nicht erledigt hast.")
            }

            Section {
                Toggle("Beim Anmelden im Hintergrund starten", isOn: $beimAnmeldenStarten)
                    .onChange(of: beimAnmeldenStarten) { AppEinstellungen.beimAnmeldenStarten = $0 }
                if beimAnmeldenStarten && SMAppService.mainApp.status == .requiresApproval {
                    Button("Systemeinstellungen öffnen") {
                        AppEinstellungen.oeffneAnmeldeobjekteEinstellungen()
                    }
                }
            } header: {
                Text("Hintergrund")
            } footer: {
                Text(loginItemFooterText)
            }

            Section {
                Toggle("Auto-Login bei abgelaufener Session", isOn: $autoLoginAktiv)
                    .onChange(of: autoLoginAktiv) {
                        AppEinstellungen.autoLoginAktiv = $0
                        if !$0 {
                            Schluesselbund.loesche(benutzer: benutzer)
                            passwort = ""
                            passwortStatus = .nichtGespeichert
                        } else {
                            pruefePasswortStatus()
                        }
                    }
                if autoLoginAktiv {
                    TextField("Benutzername", text: $benutzer)
                        .onChange(of: benutzer) {
                            AppEinstellungen.autoLoginBenutzer = $0
                            passwortStatus = .unbekannt
                        }
                        .onSubmit { pruefePasswortStatus() }
                    SecureField("Passwort (Apple Schlüsselbund)", text: $passwort)
                    HStack(spacing: 8) {
                        Button("Passwort speichern") {
                            AppEinstellungen.autoLoginBenutzer = benutzer.trimmingCharacters(in: .whitespacesAndNewlines)
                            if Schluesselbund.speichere(password: passwort, fuer: benutzer.trimmingCharacters(in: .whitespacesAndNewlines)) {
                                passwort = ""
                                passwortStatus = .gespeichert(benutzer: benutzer.trimmingCharacters(in: .whitespacesAndNewlines))
                            } else {
                                passwortStatus = .fehler
                            }
                        }
                        .disabled(passwort.isEmpty || benutzer.isEmpty)
                        if let belegt = belegterBenutzer, belegt.isEmpty == false {
                            Button("Entfernen") {
                                Schluesselbund.loesche(benutzer: belegt)
                                passwort = ""
                                passwortStatus = .nichtGespeichert
                            }
                        }
                    }
                    statusAnzeige
                }
            } header: {
                Text("Auto-Login")
            } footer: {
                Text("Wenn die Session im ILIAS abläuft, meldet sich die App automatisch mit deinen gespeicherten Zugangsdaten an – ohne Browser zu öffnen. Das Passwort liegt nur im Apple Schlüsselbund und wird beim Reparieren nie im Klartext geloggt.")
            }

            Section {
                LabeledContent("Hinweisstil", value: hinweisStil)
                Button("Systemeinstellungen öffnen (Hinweisstil)") {
                    oeffneHinweisStilEinstellungen()
                }
            } header: {
                Text("Benachrichtigungen")
            } footer: {
                Text("„Dauerhaft“ hält den Vorschlag stehen, bis du reagierst – wie beim Wecker. Das lässt sich nur in den macOS-Systemeinstellungen umstellen; unsere app nimmt den Rest automatisch vor.")
            }

            Section {
                Button {
                    NotificationCenter.default.post(name: .statistikFensterOeffnen, object: nil)
                } label: {
                    Label("Statistik…", systemImage: "chart.bar")
                }
            } header: {
                Text("Statistik")
            } footer: {
                Text("Zeigt die bisherigen Download- und Sync-Zahlen in einem eigenen Fenster.")
            }

            Section {
                Button(role: .destructive) {
                    zeigeBeendenWarnung = true
                } label: {
                    Label("App beenden", systemImage: "power")
                }
                .buttonStyle(.borderedProminent)
                .alert("App wirklich beenden?", isPresented: $zeigeBeendenWarnung) {
                    Button("Beenden", role: .destructive) {
                        AppQuit.erlaubt = true
                        NSApp.terminate(nil)
                    }
                    Button("Abbrechen", role: .cancel) {}
                } message: {
                    Text("Die App wird vollständig beendet – danach funktioniert sie nicht mehr: kein Auto-Sync, keine automatischen Aktualisierungen, keine Abgabe-Erinnerungen. Um sie wieder zu nutzen, musst du sie manuell öffnen.")
                }
            } header: {
                Text("Beenden")
            } footer: {
                Text("Die App ist als Hintergrund-Dienst gedacht (auch ⌘Q wird abgefangen). Mit diesem Knopf kannst du sie bewusst beenden – etwa vor einer Neuinstallation. Anschließend erscheint kein Menüleisten-Symbol mehr.")
            }
        }
        .formStyle(.grouped)
        .frame(width: 460, height: 470)
        .onAppear {
            aktualisiereStil()
            if autoLoginAktiv {
                pruefePasswortStatus()
            }
        }
    }

    /// Erklärtext zum Login-Item – orientiert sich am SCHALTER-Zustand, damit
    /// der Text nie dem Toggle widerspricht (z. B. nach fehlgeschlagenem
    /// Unregister meldet das System sonst noch "Aktiv", während der Schalter aus ist).
    private var loginItemFooterText: String {
        if !beimAnmeldenStarten {
            return "Aus – die App startet beim Anmelden nicht automatisch."
        }
        switch SMAppService.mainApp.status {
        case .requiresApproval:
            return "Erlaubnis nötig: Systemeinstellungen → Allgemein → Anmeldeobjekte → IliasDownloader aktivieren."
        case .notRegistered, .notFound:
            return "Wird beim nächsten App-Start automatisch registriert."
        default:
            return "Aktiv – die App startet automatisch mit macOS und läuft im Hintergrund."
        }
    }

    /// Benutzer, für den aktuell ein Passwort im Schlüsselbund liegt (falls einer).
    private var belegterBenutzer: String? {
        guard autoLoginAktiv, !benutzer.isEmpty,
              Schluesselbund.holePassword(fuer: benutzer) != nil else { return nil }
        return benutzer
    }

    /// Anzeige des Auto-Login-Status (gespeichert / nicht gespeichert / Fehler).
    @ViewBuilder
    private var statusAnzeige: some View {
        switch passwortStatus {
        case .unbekannt:
            EmptyView()
        case .gespeichert(let b):
            HStack(spacing: 6) {
                Image(systemName: "checkmark.circle.fill")
                    .foregroundStyle(.green)
                Text("Zugangsdaten für „\(b)“ sind im Schlüsselbund gespeichert.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        case .nichtGespeichert:
            HStack(spacing: 6) {
                Image(systemName: "exclamationmark.circle")
                    .foregroundStyle(.orange)
                Text("Noch keine Zugangsdaten gespeichert.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        case .fehler:
            HStack(spacing: 6) {
                Image(systemName: "xmark.circle")
                    .foregroundStyle(.red)
                Text("Speichern fehlgeschlagen. Bitte erneut versuchen.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }

    /// Prüft beim Öffnen / Benutzerwechsel, ob ein Passwort hinterlegt ist.
    private func pruefePasswortStatus() {
        let b = benutzer.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !b.isEmpty else {
            passwortStatus = .nichtGespeichert
            return
        }
        if Schluesselbund.holePassword(fuer: b) != nil {
            passwortStatus = .gespeichert(benutzer: b)
        } else {
            passwortStatus = .nichtGespeichert
        }
    }

    private func aktualisiereStil() {
        UNUserNotificationCenter.current().getNotificationSettings { settings in
            let banner = settings.alertStyle == .banner
            stilBanner = banner
            hinweisStil = banner ? "Vorübergehend (Banner) – verschwindet" : "Dauerhaft – bleibt stehen"
        }
    }

    private func oeffneHinweisStilEinstellungen() {
        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.Notifications-Settings.extension")!)
    }
}