import SwiftUI

/// Eingabe der Anmeldedaten einer Quelle – dieselbe Ansicht für die
/// Einstellungen und für die Dialoge zum Hinzufügen.
///
/// Warum eine eigene Ansicht und nicht zwei: Wer Anmelden zweimal baut, baut
/// es zweimal halb. Beide Stellen müssen dasselbe können: denselben
/// Schlüsselbund-Schlüssel benutzen, denselben Benutzername ablegen, denselben
/// Verbindungstest anbieten und nach dem Speichern zuverlässig den Zustand neu
/// anzeigen.
///
/// Der Zustand liegt hier, nicht im Aufrufer: Der Dialog zeigt das Formular nur
/// kurz, die Einstellungen dauerhaft. Wäre er beim Aufrufer, müsste der Dialog
/// Felder und Status beim Chip-Wechsel mitnehmen.
struct AnmeldeFormular: View {
    let quelle: QuellenEintrag
    var engine: EngineClient

    /// Kompakte Fassung für die Dialoge: knapperer Text, gleiche Funktion.
    var kompakt: Bool = false

    /// Wird nach dem Speichern aufgerufen – in den Einstellungen, damit dort
    /// die Statusanzeige der Karte stimmt, im Dialog, um weiterzuarbeiten.
    var onGespeichert: (() -> Void)?

    /// Der gemeinsame Anmeldezustand. Beobachtet, damit das Formular und der
    /// Dialog, in dem es steht, nach dem Speichern neu gezeichnet werden.
    @ObservedObject private var speicher = AnmeldeSpeicher.shared

    @State private var benutzer = ""
    /// Der Benutzername, der zuletzt geladen oder gespeichert wurde – die
    /// Vergleichsbasis für „hat sich etwas geändert“. Ohne sie würde schon das
    /// Laden des gespeicherten Namens beim Erscheinen der Ansicht als Änderung
    /// gelten und den Speichern-Knopf zeigen, obwohl nichts offen ist.
    @State private var benutzerBasis = ""
    @State private var passwort = ""
    @State private var passwortSichtbar = false
    @State private var testLaeuft = false
    @State private var ergebnis: (erfolg: Bool, nachricht: String)?
    @State private var fehler: String?
    @State private var zeigtLoeschDialog = false
    @State private var zuletztGeprueft: Date?

    /// Fokus der beiden Eingabefelder. Der Fokusring wird am Feld selbst
    /// gezeichnet: Der Systemring liegt auf macOS nur um die Textzeile, während
    /// die Fläche 40 px hoch ist – der Ring muss die Fläche umschließen, die
    /// auch beim Tabpen sichtbar ansteuert.
    @FocusState private var feldFokus: AnmeldeFeld?

    private enum AnmeldeFeld: Hashable {
        case benutzername
        case passwort
    }

    // MARK: - Schrift & Maß

    /// Einheitliche Feldhöhe: 40 px, einheitlicher Radius: 8.
    fileprivate static let feldHoehe: CGFloat = 40
    fileprivate static let feldRadius: CGFloat = 8
    private let labelSchrift = Font.system(size: 12, weight: .semibold, design: .rounded)
    private let feldSchrift = Font.system(size: 13, design: .rounded)
    private let hilfeSchrift = Font.system(size: 11, design: .rounded)

    // MARK: - Ableitungen

    /// Das Passwort, das gerade getippt ist – sonst das im Schlüsselbund.
    /// Der Verbindungstest prüft die Eingabe, nicht irgendein altes Passwort:
    /// sonst würde „Verbindung testen“ grün, während das neue Passwort noch
    /// falsch ist.
    private var wirksamesPasswort: String {
        if gespeichert {
            return Schluesselbund.holePasswort(
                fuer: quelle.quelle, benutzer: gespeicherterBenutzer) ?? ""
        }
        return passwort
    }

    /// Der gespeicherte, nicht der getippte Benutzername: Der Schlüsselbund
    /// ist nach ihm benannt, und beim Tippen existiert das Konto noch gar nicht.
    private var gespeicherterBenutzer: String {
        speicher.benutzer(quelle.quelle)
    }

    private var gespeichert: Bool { speicher.hatAnmeldung(quelle) }

    private var benutzerSauber: String {
        benutzer.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Beide Teile vorhanden – Voraussetzung für Speichern und Test.
    private var datenVorhanden: Bool {
        !benutzerSauber.isEmpty && !wirksamesPasswort.isEmpty
    }

    /// Hat sich gegenüber dem gespeicherten Zustand etwas geändert?
    ///
    /// Bewusst berechnet statt als Flag gespeichert: Ein Flag müsste an jeder
    /// Stelle zurückgesetzt werden, an der sich der Zustand ändert – und
    /// würde beim Laden, beim Speichern und beim Abbrechen jeweils vergessen.
    private var hatAenderung: Bool {
        benutzerSauber != benutzerBasis
            || (!gespeichert && !passwort.isEmpty)
    }

    private enum StatusZustand {
        case nichtEingerichtet
        case wirdGeprueft
        case verbunden
        case fehlgeschlagen
    }

    private var statusZustand: StatusZustand {
        if testLaeuft { return .wirdGeprueft }
        if let ergebnis { return ergebnis.erfolg ? .verbunden : .fehlgeschlagen }
        // Noch kein Test in dieser Sitzung: Die Zeile beschreibt dann den
        // gespeicherten Zustand. Ein graues „Nicht eingerichtet“ neben dem
        // Badge „Gespeichert“ wäre ein Widerspruch – und derselbe grüne Punkt
        // wie überall sonst, wo eine Quelle eine hinterlegte Anmeldung hat
        // (siehe `quellenZeile`). Die Zeile „Zuletzt geprüft“ fehlt in diesem
        // Fall, weil tatsächlich keiner gelaufen ist.
        return gespeichert ? .verbunden : .nichtEingerichtet
    }

    /// Die Meldung, die direkt unter dem Passwortfeld steht – immer konkret,
    /// nie als allgemeiner Hinweis irgendwo im Formular.
    private var meldungUnterFeld: String? {
        if let fehler { return fehler }
        if let ergebnis, !ergebnis.erfolg { return ergebnis.nachricht }
        return nil
    }

    // MARK: - Hinweis

    /// Der Hinweis über den Feldern – hier in den Dialogen, mit klickbarem
    /// Link, weil man dort nicht schon im richtigen Einstellungs-Reiter steht.
    ///
    /// In den Einstellungen fehlt er: Dort steht derselbe Satz direkt unter
    /// der Beschreibung der Quelle, und der Satz „Verwalten kannst du … unter
    /// Einstellungen → Anmeldungen“ wäre ein Weg zu genau dem Ort, an dem man
    /// gerade schon ist (siehe `EinstellungenView.anmeldungFelder`).
    private var hinweisAlleFaecher: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("Diese Anmeldung gilt für alle Fächer aus \(quelle.label).")
            HStack(spacing: 4) {
                Text("Verwalten kannst du sie jederzeit unter")
                Button("Einstellungen → Anmeldungen") {
                    EinstellungenOeffnen.oeffnen(reiter: .anmeldungen)
                }
                .buttonStyle(.plain)
                .font(hilfeSchrift.weight(.medium))
                .foregroundStyle(D.akzent)
                .help("Öffnet die Einstellungen im Reiter „Anmeldungen“")
                .accessibilityLabel("Einstellungen, Reiter Anmeldungen öffnen")
            }
        }
        .font(hilfeSchrift)
        .foregroundStyle(D.text2)
        .fixedSize(horizontal: false, vertical: true)
    }

    // MARK: - Körper

    var body: some View {
        VStack(alignment: .leading, spacing: kompakt ? 8 : 16) {
            if kompakt {
                hinweisAlleFaecher
            }

            HStack(alignment: .top, spacing: 8) {
                Spacer(minLength: 0)
                statusSpalte
            }

            benutzernameFeld

            passwortBereich

            HStack(spacing: 8) {
                if hatAenderung {
                    Button("Passwort speichern") { speichere() }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)
                        .disabled(!datenVorhanden)
                        .accessibilityLabel("Passwort speichern")
                }

                verbindungTestenKnopf

                Spacer(minLength: 0)

                if gespeichert {
                    entfernenKnopf
                }
            }

            if !kompakt {
                Text("Das Passwort wird verschlüsselt im Schlüsselbund gespeichert.")
                    .font(hilfeSchrift)
                    .foregroundStyle(D.text2)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .onAppear { ladeZustand() }
        .onChange(of: quelle.quelle) { _, _ in ladeZustand() }
        .alert("Anmeldung für \(quelle.label) entfernen?", isPresented: $zeigtLoeschDialog) {
            Button("Abbrechen", role: .cancel) {}
            Button("Entfernen", role: .destructive) { entferne() }
        } message: {
            Text("Benutzername und Passwort werden gelöscht. Heruntergeladene Dateien bleiben erhalten.")
        }
    }

    // MARK: - Status oben rechts

    private var statusSpalte: some View {
        VStack(alignment: .trailing, spacing: 4) {
            HStack(spacing: 6) {
                switch statusZustand {
                case .nichtEingerichtet:
                    Circle().fill(D.text2).frame(width: 8, height: 8)
                    Text("Nicht eingerichtet").foregroundStyle(D.text2)
                case .wirdGeprueft:
                    ProgressView().controlSize(.mini)
                    Text("Wird geprüft …").foregroundStyle(D.text2)
                case .verbunden:
                    Circle().fill(D.statusGruen).frame(width: 8, height: 8)
                    Text("Verbunden").foregroundStyle(D.statusGruen)
                case .fehlgeschlagen:
                    Circle().fill(D.statusRot).frame(width: 8, height: 8)
                    Text("Anmeldung fehlgeschlagen").foregroundStyle(D.statusRot)
                }
            }
            .font(hilfeSchrift)

            if let zuletztGeprueft {
                Text("Zuletzt geprüft: \(formatiereRelativ(zuletztGeprueft))")
                    .font(hilfeSchrift)
                    .foregroundStyle(D.text2)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(statusTextAccessibility)
        .accessibilityAddTraits(.updatesFrequently)
    }

    private var statusTextAccessibility: String {
        var text: String
        switch statusZustand {
        case .nichtEingerichtet: text = "Status: Nicht eingerichtet"
        case .wirdGeprueft: text = "Status: Wird geprüft"
        case .verbunden: text = "Status: Verbunden"
        case .fehlgeschlagen: text = "Status: Anmeldung fehlgeschlagen"
        }
        if let zuletztGeprueft {
            text += ". Zuletzt geprüft: \(formatiereRelativ(zuletztGeprueft))"
        }
        return text
    }

    private func formatiereRelativ(_ datum: Date) -> String {
        let formatter = DateFormatter()
        formatter.timeStyle = .short
        formatter.dateStyle = .short
        formatter.doesRelativeDateFormatting = true
        return formatter.string(from: datum)
    }

    // MARK: - Benutzername

    private var benutzernameFeld: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Benutzername")
                .font(labelSchrift)
                .foregroundStyle(D.text2)
            // Der Platzhalter steckt im TextField selbst: er erscheint nur,
            // solang das Feld leer ist, verschwindet beim Tippen und lässt
            // sich deshalb nie gleichzeitig mit dem Wert sehen.
            // In den Einstellungen fehlt er: Dort steht der Name ohnehin schon
            // und ein Beispielwert liest sich dort wie ein zweiter Wert.
            TextField(kompakt ? "z. B. ab123456" : "", text: $benutzer)
                .textFieldStyle(.plain)
                .font(feldSchrift)
                .foregroundStyle(D.text)
                .multilineTextAlignment(.leading)
                // Ohne dieses Signal behandelt macOS ein TextField in einem
                // Formular als „Zeile mit Label“: das Feld rückt in die rechte
                // Spalte und richtet seinen Text mittig aus – in den
                // Einstellungen läge der Name dadurch rechts. Mit
                // labelsHidden nimmt es die volle Breite und den Text links.
                .labelsHidden()
                .padding(.leading, 12)
                .padding(.trailing, 12)
                .onSubmit { speichere() }
                .accessibilityLabel("Benutzername")
                .accessibilityValue(benutzer)
                .focused($feldFokus, equals: .benutzername)
                .focusEffectDisabled()
                .modifier(EingabeFeldRahmen(fokussiert: feldFokus == .benutzername))
        }
    }

    // MARK: - Passwort

    private var passwortBereich: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Text("Passwort")
                    .font(labelSchrift)
                    .foregroundStyle(D.text2)
                // Das Badge steht nur neben einem gefüllten Feld – es gehört
                // zu „ist gespeichert“, nicht zum Bearbeitungsmodus.
                if gespeichert {
                    LiquidGlassPill(text: "Gespeichert", tint: .green, aktiv: false)
                }
            }

            if gespeichert {
                gespeichertesPasswortFeld
            } else {
                passwortEingabeFeld
            }

            if let meldung = meldungUnterFeld {
                Text(meldung)
                    .font(hilfeSchrift)
                    .foregroundStyle(D.statusRot)
                    .fixedSize(horizontal: false, vertical: true)
                    .transition(.opacity)
                    .accessibilityLabel("Fehler: \(meldung)")
            }
        }
    }

    /// Gespeichertes Passwort: maskiert und schreibgeschützt, ohne Knopf im
    /// Feld – nie ein leeres Feld neben dem Badge „Gespeichert“. Wer das
    /// Passwort ändern will, nimmt „Anmeldung entfernen“ und trägt es neu ein;
    /// ein zweiter Speichern-Knopf im Feld hätte dieselbe Bedeutung wie der
    /// Haupt-Knopf der Karte und stünde ihm im Weg.
    private var gespeichertesPasswortFeld: some View {
        Text(String(repeating: "•", count: 10))
            .font(feldSchrift)
            .foregroundStyle(D.text)
            .multilineTextAlignment(.leading)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.leading, 12)
            .padding(.trailing, 12)
            .accessibilityLabel("Gespeichertes Passwort, maskiert")
            .modifier(EingabeFeldRahmen(inaktiv: true))
    }

    private var passwortEingabeFeld: some View {
        Group {
            if passwortSichtbar {
                TextField("Passwort eingeben", text: $passwort)
            } else {
                SecureField("Passwort eingeben", text: $passwort)
            }
        }
        .textFieldStyle(.plain)
        .font(feldSchrift)
        .foregroundStyle(D.text)
        .multilineTextAlignment(.leading)
        // Siehe `benutzernameFeld`: sonst rutscht das Feld im Einstellungs-
        // Formular in die rechte Spalte und wird mittig ausgerichtet.
        .labelsHidden()
        .padding(.leading, 12)
        .padding(.trailing, 44)
        .onSubmit { speichere() }
        .accessibilityLabel("Passwort")
        .accessibilityValue(passwortSichtbar ? passwort : (passwort.isEmpty ? "" : "maskiert"))
        .focused($feldFokus, equals: .passwort)
        .focusEffectDisabled()
        .modifier(EingabeFeldRahmen(fokussiert: feldFokus == .passwort))
        .overlay(alignment: .trailing) { augeKnopf.padding(.trailing, 8) }
    }

    private var augeKnopf: some View {
        Button {
            passwortSichtbar.toggle()
        } label: {
            Image(systemName: passwortSichtbar ? "eye" : "eye.slash")
                .font(.system(size: 14))
                .frame(width: 28, height: 28)
        }
        .buttonStyle(.borderless)
        .foregroundStyle(passwortSichtbar ? D.akzent : D.text2)
        .help(passwortSichtbar ? "Passwort verbergen" : "Passwort anzeigen")
        .accessibilityLabel(passwortSichtbar ? "Passwort verbergen" : "Passwort anzeigen")
    }

    // MARK: - Knöpfe

    private var verbindungTestenKnopf: some View {
        Button { testeLogin() } label: {
            if testLaeuft {
                ProgressView().controlSize(.mini)
            } else {
                Label("Verbindung testen", systemImage: "bolt.badge.checkmark.fill")
                    .labelStyle(.titleAndIcon)
            }
        }
        .buttonStyle(.bordered)
        .controlSize(.small)
        .disabled(testLaeuft || !datenVorhanden)
        .help(datenVorhanden
              ? "Prüft live gegen \(quelle.label), ob Benutzername und Passwort stimmen."
              : "Zuerst Benutzername und Passwort eingeben")
        .accessibilityLabel("Verbindung testen")
        .accessibilityValue(testLaeuft ? "wird geprüft" : "")
        .accessibilityHint(datenVorhanden ? "" : "Zuerst Benutzername und Passwort eingeben")
    }

    private var entfernenKnopf: some View {
        Button("Anmeldung entfernen", role: .destructive) {
            zeigtLoeschDialog = true
        }
        .buttonStyle(.plain)
        .font(.system(size: 12, weight: .medium, design: .rounded))
        .foregroundStyle(D.statusRot)
        .controlSize(.small)
        .help("Benutzername und Passwort werden gelöscht. Heruntergeladene Dateien bleiben erhalten.")
        .accessibilityLabel("Anmeldung entfernen")
        .accessibilityHint("Öffnet einen Bestätigungsdialog")
    }

    // MARK: - Aktionen

    /// Lädt den gespeicherten Zustand – beim Erscheinen und beim Wechsel der
    /// Quelle. Beides Male ist der alte Zustand wertlos.
    private func ladeZustand() {
        benutzer = gespeicherterBenutzer
        benutzerBasis = benutzerSauber
        passwort = ""
        passwortSichtbar = false
        testLaeuft = false
        ergebnis = nil
        fehler = nil
        zuletztGeprueft = nil
        feldFokus = nil
    }

    private func speichere() {
        // Enter auf einem Feld darf nichts tun, solange sich nichts geändert
        // hat – sonst stünde ein frisch geprüfter Status wieder auf Anfang.
        guard datenVorhanden, hatAenderung else { return }
        let p = wirksamesPasswort
        if speicher.speichern(quelle: quelle.quelle, benutzer: benutzerSauber, passwort: p) {
            benutzer = benutzerSauber
            benutzerBasis = benutzerSauber
            passwort = ""
            passwortSichtbar = false
            ergebnis = nil
            fehler = nil
            zuletztGeprueft = nil
            feldFokus = nil
            onGespeichert?()
        } else {
            // Sonst glaubt der Nutzer, er sei angemeldet, und wundert sich
            // später über ein Fach, das nichts lädt.
            fehler = speicher.letzterFehler ?? "Das Passwort konnte nicht im Schlüsselbund gespeichert werden."
        }
    }

    private func entferne() {
        guard speicher.entfernen(quelle: quelle.quelle) else {
            fehler = "Das Passwort konnte nicht aus dem Schlüsselbund entfernt werden."
            return
        }
        benutzer = ""
        benutzerBasis = ""
        passwort = ""
        passwortSichtbar = false
        testLaeuft = false
        ergebnis = nil
        fehler = nil
        zuletztGeprueft = nil
        onGespeichert?()
    }

    private func testeLogin() {
        guard datenVorhanden else { return }
        ergebnis = nil
        fehler = nil
        testLaeuft = true
        let b = benutzerSauber
        let p = wirksamesPasswort
        Task {
            let res = await engine.testeQuellenLogin(quelle: quelle.quelle,
                                                     benutzer: b, passwort: p)
            guard !Task.isCancelled else { return }
            ergebnis = (erfolg: res.ok, nachricht: res.meldung)
            zuletztGeprueft = Date()
            testLaeuft = false
        }
    }
}

// MARK: - Feldoptik

/// Gemeinsame Hülle aller Eingabefelder: 40 px hoch, Radius 8, 1px-Rand.
///
/// `inaktiv` setzt das Feld optisch ab – für den schreibgeschützten Zustand
/// des gespeicherten Passworts. Die Hülle liegt außerhalb des Felds, damit
/// der Fokusring die gesamte Fläche umschließt und nicht nur die Zeile.
private struct EingabeFeldRahmen: ViewModifier {
    var inaktiv = false
    var fokussiert = false

    func body(content: Content) -> some View {
        content
            .frame(height: AnmeldeFormular.feldHoehe)
            // Rand und Fläche liegen im Hintergrund, nicht als Overlay: Ein
            // Overlay-Rand läge über Textfeld und Knöpfen im Feld und würde
            // deren Klicks abfangen.
            .background {
                ZStack {
                    RoundedRectangle(cornerRadius: AnmeldeFormular.feldRadius,
                                      style: .continuous)
                        .fill(inaktiv ? D.flaecheKarte : D.flaecheListe)
                    RoundedRectangle(cornerRadius: AnmeldeFormular.feldRadius,
                                      style: .continuous)
                        .strokeBorder(fokussiert ? D.akzent : D.randKarte,
                                      lineWidth: fokussiert ? 2 : 1)
                }
            }
            .animation(.easeOut(duration: 0.1), value: fokussiert)
    }
}
