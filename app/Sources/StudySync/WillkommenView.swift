import AppKit
import SwiftUI

/// Moderner, interaktiver Einrichtungs- und Feature-Assistent für StudySync.
/// Kann beim Erststart automatisch oder jederzeit über das Menü „Einführung & Tutorial ansehen…“ geöffnet werden.
struct WillkommenView: View {
    let beiBestaetigung: () -> Void
    var beiErstesFachHinzufuegen: (() -> Void)? = nil

    private let engine = EngineClient(projectDir: EngineClient.defaultProjectDir)

    @State private var aktuellerSchritt = 1
    private let gesamtSchritte = 5

    // State für Schritt 2 (Uni-Account)
    @State private var benutzer = AppEinstellungen.autoLoginBenutzer
    @State private var passwort = ""
    @State private var schluesselbundAktualisierung = 0
    @State private var testLaeuft = false
    @State private var testFeedback: (erfolg: Bool, text: String)?

    private var istPasswortImSchluesselbund: Bool {
        _ = schluesselbundAktualisierung
        let b = benutzer.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !b.isEmpty else { return false }
        return Schluesselbund.holePassword(fuer: b) != nil
    }

    var body: some View {
        VStack(spacing: 0) {
            // Kopfzeile mit Schritt-Pille & Schließen
            kopfzeile

            Divider()

            // Inhaltsbereich je nach Schritt mit sanfter Animation
            ZStack {
                switch aktuellerSchritt {
                case 1: schritt1Uebersicht
                case 2: schritt2Account
                case 3: schritt3Features
                case 4: schritt4Hintergrund
                case 5: schritt5Fertig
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
                .foregroundStyle(.secondary)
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
                    .foregroundStyle(.secondary)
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

    // MARK: - Schritt 2: Uni-Account (myLogin / Shibboleth & Janus)

    private var schritt2Account: some View {
        VStack(spacing: 16) {
            Image(systemName: "person.badge.key.fill")
                .font(.system(size: 34))
                .foregroundStyle(Color.blue)

            VStack(spacing: 4) {
                Text("Uni-Account verbinden")
                    .font(.system(size: 20, weight: .bold, design: .rounded))
                Text("Dient für automatischen Re-Login in ILIAS und für geschützte Fachschafts-Altklausuren.")
                    .font(.system(size: 12, design: .rounded))
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
            }

            VStack(alignment: .leading, spacing: 10) {
                TextField("Rechenzentrum-Benutzername (z. B. df209)", text: $benutzer)
                    .textFieldStyle(.roundedBorder)
                    .onChange(of: benutzer) { _, _ in
                        testFeedback = nil
                    }

                if istPasswortImSchluesselbund {
                    HStack(spacing: 8) {
                        Image(systemName: "checkmark.seal.fill")
                            .font(.system(size: 15))
                            .foregroundStyle(.green)
                        VStack(alignment: .leading, spacing: 1) {
                            Text("Passwort im Schlüsselbund hinterlegt")
                                .font(.system(size: 12, weight: .semibold, design: .rounded))
                                .foregroundStyle(.primary)
                            Text("Für „\(benutzer.trimmingCharacters(in: .whitespacesAndNewlines))“ ist bereits ein Passwort sicher im Schlüsselbund gespeichert.")
                                .font(.system(size: 11, design: .rounded))
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        Button("Entfernen") {
                            let b = benutzer.trimmingCharacters(in: .whitespacesAndNewlines)
                            Schluesselbund.loesche(benutzer: b)
                            passwort = ""
                            testFeedback = nil
                            schluesselbundAktualisierung += 1
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                    }
                    .padding(9)
                    .background(Color.green.opacity(0.08), in: RoundedRectangle(cornerRadius: 8))
                    .overlay(
                        RoundedRectangle(cornerRadius: 8)
                            .stroke(Color.green.opacity(0.2), lineWidth: 0.8)
                    )
                }

                SecureField(istPasswortImSchluesselbund ? "Neues Passwort (optional zum Ändern)" : "Passwort (wird im Apple Schlüsselbund gespeichert)", text: $passwort)
                    .textFieldStyle(.roundedBorder)

                HStack(spacing: 10) {
                    Button {
                        speichereUndTesteAccount()
                    } label: {
                        if testLaeuft {
                            HStack(spacing: 6) {
                                ProgressView().controlSize(.mini)
                                Text("Verbindung wird geprüft …")
                            }
                        } else {
                            HStack(spacing: 6) {
                                Image(systemName: "bolt.badge.checkmark.fill")
                                Text(passwort.isEmpty && istPasswortImSchluesselbund ? "Verbindung testen" : "Speichern & Verbindung testen")
                            }
                        }
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(benutzer.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || (passwort.isEmpty && !istPasswortImSchluesselbund) || testLaeuft)

                    if let fb = testFeedback {
                        HStack(spacing: 4) {
                            Image(systemName: fb.erfolg ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                                .foregroundStyle(fb.erfolg ? Color.green : Color.red)
                            Text(fb.text)
                                .font(.system(size: 11, design: .rounded))
                                .foregroundStyle(fb.erfolg ? Color.green : Color.red)
                        }
                    }
                }
            }
            .padding(14)
            .background(Color.primary.opacity(0.03), in: RoundedRectangle(cornerRadius: 10))
            .overlay(RoundedRectangle(cornerRadius: 10).stroke(Color.primary.opacity(0.08), lineWidth: 0.5))

            HStack(spacing: 6) {
                Image(systemName: "lock.shield.fill")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                Text("Sicherheit garantiert: Dein Passwort wird niemals im Klartext gespeichert, sondern exklusiv im geschützten macOS Schlüsselbund verwahrt.")
                    .font(.system(size: 10, design: .rounded))
                    .foregroundStyle(.secondary)
            }

            if !istPasswortImSchluesselbund {
                Text("(Du kannst diesen Schritt auch überspringen und Zugangsdaten später in den Einstellungen eintragen.)")
                    .font(.system(size: 11, design: .rounded))
                    .foregroundStyle(.secondary.opacity(0.7))
            }
        }
    }

    // MARK: - Schritt 3: Kern-Features im Detail

    private var schritt3Features: some View {
        VStack(spacing: 14) {
            VStack(spacing: 4) {
                Text("Alle Features auf einen Blick")
                    .font(.system(size: 20, weight: .bold, design: .rounded))
                Text("So nimmt dir StudySync während des Semesters die Arbeit ab:")
                    .font(.system(size: 12, design: .rounded))
                    .foregroundStyle(.secondary)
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

    // MARK: - Schritt 4: Menüleiste & Hintergrund-Sync

    private var schritt4Hintergrund: some View {
        VStack(spacing: 16) {
            Image(systemName: "menubar.rectangle")
                .font(.system(size: 34))
                .foregroundStyle(Color.blue)

            VStack(spacing: 4) {
                Text("Immer griffbereit in der Menüleiste")
                    .font(.system(size: 20, weight: .bold, design: .rounded))
                Text("StudySync läuft leise im Hintergrund und hält deine Daten aktuell.")
                    .font(.system(size: 12, design: .rounded))
                    .foregroundStyle(.secondary)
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
                    .foregroundStyle(.secondary)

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

    // MARK: - Schritt 5: Startklar!

    private var schritt5Fertig: some View {
        VStack(spacing: 20) {
            Image(systemName: "checkmark.seal.fill")
                .font(.system(size: 54))
                .foregroundStyle(Color.green)

            VStack(spacing: 6) {
                Text("Du bist startklar!")
                    .font(.system(size: 24, weight: .bold, design: .rounded))
                Text("Füge jetzt dein erstes Fach hinzu – entweder per ILIAS-Kurssuche oder über einen direkten Vorlesungslink.")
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
                .foregroundStyle(.secondary)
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
                        Text(aktuellerSchritt == 2 && passwort.isEmpty && !istPasswortImSchluesselbund ? "Überspringen" : "Weiter")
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
                .foregroundStyle(.secondary)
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
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.primary.opacity(0.025), in: RoundedRectangle(cornerRadius: 8))
    }

    private func speichereUndTesteAccount() {
        let b = benutzer.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !b.isEmpty else { return }

        let pw: String
        if !passwort.isEmpty {
            pw = passwort
            _ = Schluesselbund.speichere(password: pw, fuer: b)
            schluesselbundAktualisierung += 1
        } else if let vorhanden = Schluesselbund.holePassword(fuer: b), !vorhanden.isEmpty {
            pw = vorhanden
        } else {
            return
        }

        AppEinstellungen.autoLoginBenutzer = b
        AppEinstellungen.autoLoginAktiv = true
        testLaeuft = true
        testFeedback = nil

        Task {
            do {
                let res = try await engine.testeLogin(benutzer: b, passwort: pw)
                await MainActor.run {
                    self.testFeedback = (res.erfolg, res.nachricht)
                    self.testLaeuft = false
                }
            } catch {
                await MainActor.run {
                    self.testFeedback = (false, error.localizedDescription)
                    self.testLaeuft = false
                }
            }
        }
    }
}