import AppKit
import SwiftUI

/// Einmaliges Willkommensfenster beim allerersten App-Start: erklärt, was der
/// Nutzer einmalig von Hand einstellen muss (Benachrichtigungsstil „Dauerhaft“,
/// das kann die App nicht selbst) und was optional ist (Auto-Login).
struct WillkommenView: View {
    let beiBestaetigung: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack(spacing: 10) {
                Image(systemName: "tray.and.arrow.down.fill")
                    .font(.system(size: 28))
                    .foregroundStyle(.tint)
                Text("Willkommen bei StudySync")
                    .font(.title2.bold())
            }

            VStack(alignment: .leading, spacing: 16) {
                abschnitt(
                    icon: "bell.badge",
                    titel: "Benachrichtigungen dauerhaft anzeigen",
                    text: "Damit Abgabevorschläge stehen bleiben – wie ein Wecker – stelle den Benachrichtigungsstil einmalig auf „Dauerhaft“. Die App kann das nicht selbst übernehmen:"
                ) {
                    Button {
                        oeffneBenachrichtigungsSystemeinstellungen()
                    } label: {
                        Label("Systemeinstellungen öffnen", systemImage: "gearshape")
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                }

                abschnitt(
                    icon: "person.badge.key",
                    titel: "Auto-Login (optional)",
                    text: "Läuft deine ILIAS-Session ab, meldet sich die App mit deinen gespeicherten Zugangsdaten automatisch neu an – ohne Browser. Das Passwort liegt nur im Apple-Schlüsselbund."
                ) {
                    SettingsLink {
                        Label("In den Einstellungen einrichten", systemImage: "gearshape")
                    }
                    .controlSize(.small)
                }

                abschnitt(
                    icon: "paperclip",
                    titel: "Drag & Drop aufs Menüleisten-Icon",
                    text: "Ziehe eine heruntergeladene Datei (z.B. „Blatt 3.pdf“) direkt auf das StudySync-Icon oben rechts – ein kleines Fenster fragt dich, welchem Fach und welcher Woche du die Datei zuordnen willst. So landen Dateien sofort sortiert im richtigen Ordner, ohne dass sie durch die ganzen Fächer wandern."
                ) {
                    SettingsLink {
                        Label("In den Einstellungen anpassen", systemImage: "gearshape")
                    }
                    .controlSize(.small)
                }

                abschnitt(
                    icon: "menubar.rectangle",
                    titel: "Die App läuft im Hintergrund",
                    text: "Über das Symbol in der Menüleiste erreichst du „App öffnen“, den Sync-Status und „Beenden“. Fächer und Abgabetermine fügst du im Hauptfenster hinzu."
                )
            }

            Divider()

            HStack {
                Text("Dieses Fenster erscheint nur dieses eine Mal.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                Spacer()
                Button("Alles klar", action: beiBestaetigung)
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 560)
    }

    private func abschnitt<Aktion: View>(
        icon: String, titel: String, text: String,
        @ViewBuilder aktion: () -> Aktion = { EmptyView() }
    ) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: icon)
                .font(.title3)
                .foregroundStyle(.tint)
                .frame(width: 26)
            VStack(alignment: .leading, spacing: 4) {
                Text(titel)
                    .font(.headline)
                Text(text)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                aktion()
                    .padding(.top, 4)
            }
        }
    }

    private func oeffneBenachrichtigungsSystemeinstellungen() {
        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.Notifications-Settings.extension")!)
    }
}