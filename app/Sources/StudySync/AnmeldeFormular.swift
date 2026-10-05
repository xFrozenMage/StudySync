import SwiftUI

/// Eingabe der Anmeldedaten einer Quelle – dieselbe Ansicht für die
/// Einstellungen und für die Dialoge zum Hinzufügen.
///
/// Warum eine eigene Ansicht und nicht zwei: Anmelden ist ein unangenehmes
/// Thema, und wer es zweimal baut, baut es zweimal halb. Beide Stellen müssen
/// dasselbe können: denselben Schlüsselbund-Schlüssel benutzen, denselben
/// Benutzernamen ablegen, denselben Verbindungstest anbieten und nach dem
/// Speichern zuverlässig den Zustand neu anzeigen.
///
/// Der Zustand liegt hier, nicht im Aufrufer: Der Dialog zeigt das Formular nur
/// kurz, die Einstellungen dauerhaft. Wäre er beim Aufrufer, müsste der Dialog
/// Felder und Status beim Chip-Wechsel mitnehmen.
struct AnmeldeFormular: View {
    let quelle: QuellenEintrag
    var engine: EngineClient

    /// Kompakte Fassung für die Dialoge: knapperer Text, gleiche Funktion.
    /// Die Einstellungen dürfen ausführlicher erklären, dort hat der Nutzer
    /// Platz und Zeit.
    var kompakt: Bool = false

    /// Wird nach dem Speichern aufgerufen – in den Einstellungen, damit dort
    /// die Statusanzeige der Karte stimmt, im Dialog, um weiterzuarbeiten.
    var onGespeichert: (() -> Void)?

    /// Der gemeinsame Anmeldezustand. Beobachtet, damit das Formular und der
    /// Dialog, in dem es steht, nach dem Speichern neu gezeichnet werden.
    @ObservedObject private var speicher = AnmeldeSpeicher.shared

    @State private var benutzer: String = ""
    @State private var passwort: String = ""
    @State private var testLaeuft = false
    @State private var ergebnis: (erfolg: Bool, nachricht: String)?
    @State private var fehler: String?

    /// Das Passwort, das gerade getippt ist – sonst das im Schlüsselbund.
    /// Der Verbindungstest prüft die Eingabe, nicht irgendein altes Passwort:
    /// Sonst würde „Verbindung testen" grün werden, während man das neue,
    /// falsche Passwort noch gar nicht gespeichert hat.
    private var wirksamesPasswort: String {
        passwort.isEmpty ? (Schluesselbund.holePasswort(
            fuer: quelle.quelle, benutzer: gespeicherterBenutzer) ?? "") : passwort
    }

    /// Der gespeicherte, nicht der getippte Benutzername: Der Schlüsselbund
    /// ist nach ihm benannt, und beim Tippen im Feld existiert das Konto noch
    /// gar nicht.
    private var gespeicherterBenutzer: String {
        speicher.benutzer(quelle.quelle)
    }

    private var gespeichert: Bool { speicher.hatAnmeldung(quelle) }

    private var ausfuellbar: Bool {
        !benutzer.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && !passwort.isEmpty
    }

    var body: some View {
        VStack(alignment: .leading, spacing: kompakt ? 10 : 14) {
            QuellenFeld(titel: "Benutzername", platzhalter: "z. B. ab123456",
                        text: $benutzer)
                .onSubmit { speichere() }

            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 6) {
                    Text("Passwort")
                        .font(.system(size: 12, weight: .semibold, design: .rounded))
                        .foregroundStyle(D.text2)
                    if gespeichert {
                        LiquidGlassPill(text: "Gespeichert", tint: .green, aktiv: false)
                    }
                }
                SecureField(kompakt ? "Passwort" : "", text: $passwort)
                    .textFieldStyle(.plain)
                    .font(.system(size: 13, design: .rounded))
                    .foregroundStyle(D.text)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 7)
                    .background(D.flaecheListe,
                                in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .strokeBorder(D.randKarte, lineWidth: 1))
                    .onSubmit { speichere() }
            }

            HStack(spacing: 10) {
                Button("Passwort speichern") { speichere() }
                    .disabled(!ausfuellbar)
                    .help("Speichert das Passwort verschlüsselt im Apple Schlüsselbund. "
                          + "Es wird nie in config.json oder einer anderen Datei abgelegt.")

                if gespeichert {
                    Button("Entfernen", role: .destructive) { entferne() }
                        .help("Löscht das Passwort dieser Quelle aus dem Schlüsselbund.")
                }

                Spacer(minLength: 0)

                Button {
                    testeLogin()
                } label: {
                    if testLaeuft {
                        ProgressView().controlSize(.mini)
                    } else {
                        Label("Verbindung testen", systemImage: "bolt.badge.checkmark.fill")
                            .labelStyle(.titleAndIcon)
                    }
                }
                .disabled(testLaeuft || !ausfuellbar)
                .help("Prüft live gegen \(quelle.label), ob Benutzername und Passwort stimmen.")
            }
            .buttonStyle(.bordered)
            .controlSize(.small)

            if let fehler {
                statusZeile(erfolg: false, text: fehler)
            } else if let ergebnis {
                statusZeile(erfolg: ergebnis.erfolg, text: ergebnis.nachricht)
            } else if kompakt {
                statusZeile(erfolg: gespeichert,
                            text: gespeichert
                            ? "Passwort im Schlüsselbund gespeichert."
                            : "Wird im Apple Schlüsselbund gespeichert, nicht in Dateien.")
            }

            if !kompakt {
                Text("Diese Anmeldung gilt für alle Fächer aus \(quelle.label). "
                     + "Verwalten kannst du sie jederzeit unter Einstellungen → Anmeldungen.")
                    .font(.system(size: 11, design: .rounded))
                    .foregroundStyle(D.text2)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .onAppear {
            benutzer = gespeicherterBenutzer
        }
        // Quellenwechsel: Felder leeren und nichts von der vorigen Quelle
        // anzeigen. Sonst stünde beim Chipwechsel der ILIAS-Benutzername im
        // Feld, während der Dialog für Nextcloud offen ist.
        .onChange(of: quelle.quelle) { _, _ in
            passwort = ""
            ergebnis = nil
            fehler = nil
            benutzer = gespeicherterBenutzer
        }
    }

    private func statusZeile(erfolg: Bool, text: String) -> some View {
        HStack(spacing: 6) {
            Image(systemName: erfolg ? "checkmark.seal.fill" : "exclamationmark.circle")
                .foregroundStyle(erfolg ? D.statusGruen : D.akzent)
            Text(text)
                .font(.system(size: 11, design: .rounded))
                .foregroundStyle(D.text2)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
    }

    private func speichere() {
        ergebnis = nil
        guard ausfuellbar else { return }
        if speicher.speichern(quelle: quelle.quelle,
                              benutzer: benutzer,
                              passwort: passwort) {
            passwort = ""
            fehler = nil
            onGespeichert?()
        } else {
            // Sonst glaubt der Nutzer, er sei angemeldet, und wundert sich
            // später über ein Fach, das nichts lädt.
            fehler = "Das Passwort konnte nicht in den Schlüsselbund geschrieben werden. "
                + "Bitte in den Einstellungen unter „Anmeldungen“ nachsehen."
        }
    }

    private func entferne() {
        speicher.entfernen(quelle: quelle.quelle)
        passwort = ""
        ergebnis = nil
        fehler = nil
        onGespeichert?()
    }

    private func testeLogin() {
        ergebnis = nil
        fehler = nil
        testLaeuft = true
        let b = benutzer.trimmingCharacters(in: .whitespacesAndNewlines)
        let p = wirksamesPasswort
        guard !b.isEmpty, !p.isEmpty else { return }
        Task {
            let res = await engine.testeQuellenLogin(quelle: quelle.quelle,
                                                     benutzer: b, passwort: p)
            guard !Task.isCancelled else { return }
            ergebnis = (erfolg: res.ok, nachricht: res.meldung)
            testLaeuft = false
        }
    }
}
