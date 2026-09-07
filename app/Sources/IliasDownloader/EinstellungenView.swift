import SwiftUI
import UserNotifications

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
                if beimAnmeldenStarten && AppEinstellungen.loginItemHinweis.contains("Erlaubnis") {
                    Button("Systemeinstellungen öffnen") {
                        AppEinstellungen.oeffneAnmeldeobjekteEinstellungen()
                    }
                }
            } header: {
                Text("Hintergrund")
            } footer: {
                Text(AppEinstellungen.loginItemHinweis)
            }

            Section {
                Toggle("Auto-Login bei abgelaufener Session", isOn: $autoLoginAktiv)
                    .onChange(of: autoLoginAktiv) {
                        AppEinstellungen.autoLoginAktiv = $0
                        if !$0 {
                            Schluesselbund.loesche(benutzer: benutzer)
                            passwort = ""
                        }
                    }
                if autoLoginAktiv {
                    TextField("Benutzername", text: $benutzer)
                        .onChange(of: benutzer) { AppEinstellungen.autoLoginBenutzer = $0 }
                    SecureField("Passwort (Apple Schlüsselbund)", text: $passwort)
                    if !passwort.isEmpty && !benutzer.isEmpty {
                        Button("Passwort speichern") {
                            AppEinstellungen.autoLoginBenutzer = benutzer
                            if Schluesselbund.speichere(password: passwort, fuer: benutzer) {
                                passwort = ""
                            }
                        }
                    }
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
                Button("Empfohlene Einstellungen anwenden") {
                    empfohleneAnwenden()
                }
            } header: {
                Text("Benachrichtigungen")
            } footer: {
                Text("„Dauerhaft“ hält den Vorschlag stehen, bis du reagierst – wie beim Wecker. Das lässt sich nur in den macOS-Systemeinstellungen umstellen; unsere app nimmt den Rest automatisch vor.")
            }
        }
        .formStyle(.grouped)
        .frame(width: 460, height: 360)
        .onAppear { aktualisiereStil() }
    }

    private func aktualisiereStil() {
        UNUserNotificationCenter.current().getNotificationSettings { settings in
            let banner = settings.alertStyle == .banner
            stilBanner = banner
            hinweisStil = banner ? "Vorübergehend (Banner) – verschwindet" : "Dauerhaft – bleibt stehen"
        }
    }

    private func empfohleneAnwenden() {
        abgabenVorschlaege = true
        benachrichtigungsTon = true
        autoSyncAktiv = true
        AppEinstellungen.evidenzielleDefaultsAnwenden()
        Benachrichtigung.logg("Empfohlene Einstellungen angewendet")
        oeffneHinweisStilEinstellungen()
    }

    private func oeffneHinweisStilEinstellungen() {
        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.Notifications-Settings.extension")!)
    }
}