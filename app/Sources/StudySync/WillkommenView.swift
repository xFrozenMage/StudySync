import AppKit
import SwiftUI

/// Moderner, interaktiver Einrichtungs- und Feature-Assistent für StudySync.
/// Kann beim Erststart automatisch oder jederzeit über das Menü „Einführung & Tutorial ansehen…“ geöffnet werden.
struct WillkommenView: View {
    let beiBestaetigung: () -> Void
    var beiErstesFachHinzufuegen: (() -> Void)? = nil

    @State private var aktuellerSchritt = 1
    private let gesamtSchritte = 4

    var body: some View {
        VStack(spacing: 0) {
            // Kopfzeile mit Schritt-Pille & Schließen
            kopfzeile

            Divider()

            // Inhaltsbereich je nach Schritt mit sanfter Animation
            ZStack {
                switch aktuellerSchritt {
                case 1: schritt1Uebersicht
                case 2: schritt2Features
                case 3: schritt3Hintergrund
                case 4: schritt4Fertig
                default: EmptyView()
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .padding(.horizontal, 28)
            .padding(.vertical, 20)
            .animation(.easeInOut(duration: 0.2), value: aktuellerSchritt)

            Divider()

            // Fußzeile mit Vor/Zurück und Dots
            fusszeile
        }
        .frame(width: 640, height: 530)
    }

    // MARK: - Kopfzeile

    private var kopfzeile: some View {
        HStack {
            HStack(spacing: 8) {
                Image(systemName: "tray.and.arrow.down.fill")
                    .font(.system(size: 15, weight: .bold))
                    .foregroundStyle(Color.blue)
                Text("StudySync Tour")
                    .font(.system(size: 13, weight: .bold, design: .rounded))
            }

            Spacer()

            Text("Schritt \(aktuellerSchritt) von \(gesamtSchritte)")
                .font(.system(size: 11, weight: .medium, design: .rounded))
                .foregroundStyle(Color.secondary)
                .padding(.horizontal, 8)
                .padding(.vertical, 3)
                .background(Color.primary.opacity(0.05), in: Capsule())
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 12)
        .background(Color(NSColor.windowBackgroundColor))
    }

    // MARK: - Schritt 1: Willkommen & Mission

    private var schritt1Uebersicht: some View {
        VStack(spacing: 18) {
            VStack(spacing: 6) {
                Text("Willkommen bei StudySync")
                    .font(.system(size: 24, weight: .bold, design: .rounded))
                Text("Dein gesamter Uni-Alltag vollautomatisch mit deinem Mac synchronisiert.")
                    .font(.system(size: 13, design: .rounded))
                    .foregroundStyle(Color.secondary)
                    .multilineTextAlignment(.center)
            }

            LazyVGrid(columns: [GridItem(.flexible(), spacing: 14), GridItem(.flexible(), spacing: 14)], spacing: 14) {
                featureKachel(
                    icon: "arrow.triangle.2.circlepath.circle.fill",
                    farbe: .blue,
                    titel: "Automatischer Dateisync",
                    text: "Vorlesungsfolien und Übungsblätter landen sortiert nach Fach in deinen lokalen Ordnern."
                )

                featureKachel(
                    icon: "arrow.up.doc.fill",
                    farbe: .indigo,
                    titel: "ILIAS-Abgabe direkt in der App",
                    text: "Reiche wöchentliche Übungsblätter mit einem Klick ein – ganz ohne Klick-Marathon im Browser."
                )

                featureKachel(
                    icon: "graduationcap.fill",
                    farbe: .purple,
                    titel: "Altklausuren-Datenbank",
                    text: "Durchsuche das Prüfungsarchiv der Fachschaft und sichere Klausuren inklusive Lösungen."
                )

                featureKachel(
                    icon: "bell.badge.fill",
                    farbe: .orange,
                    titel: "Fristen & Apple Erinnerungen",
                    text: "Erkennt Abgabefristen in Aufgaben-PDFs automatisch und trägt sie in deine To-Do-Liste ein."
                )
            }
            .padding(.top, 4)
        }
    }

    // MARK: - Schritt 2: Kern-Features im Detail

    private var schritt2Features: some View {
        VStack(spacing: 14) {
            VStack(spacing: 4) {
                Text("Alle Features auf einen Blick")
                    .font(.system(size: 20, weight: .bold, design: .rounded))
                Text("So nimmt dir StudySync während des Semesters die Arbeit ab:")
                    .font(.system(size: 12, design: .rounded))
                    .foregroundStyle(Color.secondary)
            }

            VStack(spacing: 10) {
                featureDetailZeile(
                    icon: "arrow.up.circle.fill",
                    farbe: .indigo,
                    titel: "Wöchentliche Übungsblatt-Abgabe",
                    text: "Wähle in deinem Fach einfach die Tutoratsgruppe aus. StudySync zeigt dir offene Aufgaben und lädt deine fertige PDF direkt in ILIAS hoch – inklusive Status-Rückmeldung."
                )

                featureDetailZeile(
                    icon: "books.vertical.fill",
                    farbe: .purple,
                    titel: "Altklausuren-Archiv der Fachschaft",
                    text: "Suchst du Prüfungsmaterial zur Klausurvorbereitung? Die App verbindet sich direkt mit der Klausurendatenbank und lädt Klausuren nach Semester und Prüfer geordnet herunter."
                )

                featureDetailZeile(
                    icon: "calendar.badge.clock",
                    farbe: .orange,
                    titel: "Smarte Fristenerkennung & To-Dos",
                    text: "Sobald ein neues Übungsblatt heruntergeladen wird, liest StudySync die Abgabefrist aus der PDF und bietet dir an, den Termin direkt in Apple Erinnerungen einzutragen."
                )
            }
        }
    }

    // MARK: - Schritt 3: Menüleiste & Hintergrund-Sync

    private var schritt3Hintergrund: some View {
        VStack(spacing: 16) {
            Image(systemName: "menubar.rectangle")
                .font(.system(size: 34))
                .foregroundStyle(Color.blue)

            VStack(spacing: 4) {
                Text("Immer griffbereit in der Menüleiste")
                    .font(.system(size: 20, weight: .bold, design: .rounded))
                Text("StudySync läuft leise im Hintergrund und hält deine Daten aktuell.")
                    .font(.system(size: 12, design: .rounded))
                    .foregroundStyle(Color.secondary)
            }

            VStack(spacing: 10) {
                featureDetailZeile(
                    icon: "clock.arrow.circlepath",
                    farbe: .blue,
                    titel: "Vollautomatischer Hintergrund-Sync",
                    text: "Stelle in deinen Fächern einfach die Vorlesungszeiten ein. StudySync synchronisiert neue Folien und Blätter automatisch am Vorabend deiner Vorlesung."
                )

                featureDetailZeile(
                    icon: "arrow.down.doc.fill",
                    farbe: .teal,
                    titel: "Drop & Ask",
                    text: "Ziehe eine beliebige PDF-Datei einfach auf das StudySync-Icon in deiner macOS-Menüleiste – ein kleines Popover fragt dich kurz und legt sie im passenden Fachordner ab."
                )
            }

            HStack {
                Text("Tipp: Aktiviere in den Systemeinstellungen „Dauerhafte Hinweise“, damit wichtige Fristerinnerungen stehen bleiben.")
                    .font(.system(size: 11, design: .rounded))
                    .foregroundStyle(Color.secondary)

                Spacer()

                Button("Systemeinstellungen öffnen") {
                    NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.Notifications-Settings.extension")!)
                }
                .controlSize(.small)
            }
            .padding(10)
            .background(Color.primary.opacity(0.03), in: RoundedRectangle(cornerRadius: 8))
        }
    }

    // MARK: - Schritt 4: Startklar!

    private var schritt4Fertig: some View {
        VStack(spacing: 20) {
            Image(systemName: "checkmark.seal.fill")
                .font(.system(size: 54))
                .foregroundStyle(Color.green)

            VStack(spacing: 6) {
                Text("Du bist startklar!")
                    .font(.system(size: 24, weight: .bold, design: .rounded))
                Text("Füge jetzt dein erstes Fach hinzu – aus ILIAS, DaphneTF, Nextcloud oder einer beliebigen Website.")
                    .font(.system(size: 13, design: .rounded))
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
            }

            VStack(spacing: 12) {
                Button {
                    AppEinstellungen.erststartErledigt = true
                    if let beiErstesFachHinzufuegen {
                        beiErstesFachHinzufuegen()
                    } else {
                        beiBestaetigung()
                    }
                } label: {
                    HStack(spacing: 8) {
                        Image(systemName: "plus.circle.fill")
                        Text("Erstes Fach hinzufügen")
                    }
                    .font(.system(size: 14, weight: .semibold, design: .rounded))
                    .frame(minWidth: 200)
                    .padding(.vertical, 4)
                }
                .buttonStyle(.borderedProminent)
                .tint(Color.blue)
                .controlSize(.large)

                Button {
                    AppEinstellungen.erststartErledigt = true
                    beiBestaetigung()
                } label: {
                    Text("Direkt zur Übersicht")
                        .font(.system(size: 12, weight: .medium, design: .rounded))
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
            }
            .padding(.top, 10)
        }
    }

    // MARK: - Fußzeile mit Vor / Zurück

    private var fusszeile: some View {
        HStack {
            if aktuellerSchritt > 1 {
                Button("← Zurück") {
                    aktuellerSchritt -= 1
                }
                .buttonStyle(.plain)
                .foregroundStyle(Color.secondary)
            } else {
                Spacer().frame(width: 60)
            }

            Spacer()

            // Schritt-Indikatoren (Dots)
            HStack(spacing: 6) {
                ForEach(1...gesamtSchritte, id: \.self) { s in
                    Capsule()
                        .fill(s == aktuellerSchritt ? Color.blue : Color.primary.opacity(0.15))
                        .frame(width: s == aktuellerSchritt ? 20 : 6, height: 6)
                        .animation(.easeInOut(duration: 0.2), value: aktuellerSchritt)
                }
            }

            Spacer()

            if aktuellerSchritt < gesamtSchritte {
                Button {
                    aktuellerSchritt += 1
                } label: {
                    HStack(spacing: 4) {
                        Text("Weiter")
                        Image(systemName: "arrow.right")
                    }
                    .font(.system(size: 12, weight: .semibold, design: .rounded))
                }
                .buttonStyle(.borderedProminent)
            } else {
                Button("Fertig") {
                    AppEinstellungen.erststartErledigt = true
                    beiBestaetigung()
                }
                .buttonStyle(.borderedProminent)
            }
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 14)
        .background(Color(NSColor.windowBackgroundColor))
    }

    // MARK: - UI-Hilfskomponenten

    private func featureKachel(icon: String, farbe: Color, titel: String, text: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Image(systemName: icon)
                    .font(.system(size: 18))
                    .foregroundStyle(farbe)
                Text(titel)
                    .font(.system(size: 13, weight: .semibold, design: .rounded))
            }
            Text(text)
                .font(.system(size: 11, design: .rounded))
                .foregroundStyle(Color.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .background(Color.primary.opacity(0.03), in: RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).stroke(Color.primary.opacity(0.08), lineWidth: 0.5))
    }

    private func featureDetailZeile(icon: String, farbe: Color, titel: String, text: String) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: icon)
                .font(.system(size: 22))
                .foregroundStyle(farbe)
                .frame(width: 28)

            VStack(alignment: .leading, spacing: 2) {
                Text(titel)
                    .font(.system(size: 13, weight: .semibold, design: .rounded))
                Text(text)
                    .font(.system(size: 11, design: .rounded))
                    .foregroundStyle(Color.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.primary.opacity(0.025), in: RoundedRectangle(cornerRadius: 8))
    }
}
