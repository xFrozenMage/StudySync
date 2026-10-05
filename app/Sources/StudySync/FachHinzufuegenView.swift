import SwiftUI
import AppKit

/// „Fach hinzufügen“ – der Dialog baut sich aus der Quellen-Registry.
///
/// Es gibt hier keine Kennung mehr, die auf eine Quelle zeigt: Welche Quellen
/// es gibt, welche Felder sie brauchen und ob eine Kursliste kommt, liefert
/// `run.py quellen list --json`. Eine neue Quelle erscheint in diesem Dialog
/// automatisch, ohne dass die App neu gebaut wird.
struct FachHinzufuegenView: View {
    @EnvironmentObject var model: AppModel
    @Environment(\.dismiss) private var dismiss

    @State private var gewaehlteQuelle: String = ""
    @State private var gewaehlterKurs: Kurs.ID?
    /// Werte je Feld-Typ: "name", "link", … (bei kursliste zählt der Kurs).
    @State private var werte: [String: String] = [:]
    @State private var vorlageAnwenden = false
    /// Nach „Hinzufügen“ bei Kurslisten-Quellen: Name ist vorbelegt, aber frei.
    @State private var bestaetigterKurs: Kurs?
    @State private var bestaetigterName: String = ""
    /// Suchbegriff im Kurs-Dropdown. Die Kurse liegen bereits im Speicher
    /// (`model.kurse`), deshalb wird hier nur gefiltert – kein Engine-Aufruf
    /// und damit auch kein Warten auf die ILIAS.
    @State private var kursSuche: String = ""
    /// Selbst gewählter Zielordner. `nil` = Standard aus den Einstellungen.
    @State private var gewaehlterPfad: String?

    /// Der Nutzer hat für diese Quelle bewusst auf „Später" geklickt.
    ///
    /// Der Anmeldeblock ist die Voreinstellung, nicht die Bremse: Wer nur
    /// öffentliche Dateien braucht, soll das Fach auch ohne Konto anlegen
    /// können (Daphne bietet genau das an). Deshalb bleibt der Ausweg da –
    /// er kostet einen Klick und ist danach weg, beim nächsten Anlegen fragt
    /// die Quelle wieder.
    @State private var anmeldeUebersprungen = false

    /// Der gemeinsame Anmeldezustand. Beobachtet, damit der Knopf
    /// „Hinzufügen" nach dem Speichern der Zugangsdaten frei wird.
    @ObservedObject private var anmelden = AnmeldeSpeicher.shared

    private var quellen: [QuellenEintrag] { model.quellen }

/// Wie hoch der Dialog auf diesem Bildschirm werden darf.
    ///
    /// Feste 620 pt passen auf einen großen Bildschirm und schneiden auf einem
    /// kleinen ab; der sichtbare Bereich minus etwas Luft ist in beiden Fällen
    /// richtig. Der Boden ist die Untergrenze, unter der das Formular selbst
    /// unbrauchbar wird.
    private var hoeheImFenster: CGFloat {
        let sichtbar = NSScreen.main?.visibleFrame.height ?? 900
        return max(470, sichtbar - 140)
    }

    private var quelle: QuellenEintrag? {
        quellen.first { $0.quelle == gewaehlteQuelle } ?? quellen.first
    }

    private var kurse: [Kurs] { model.kurse.sorted { $0.name < $1.name } }

    /// Die auf den Suchbegriff passenden Kurse.
    ///
    /// Groß-/Kleinschreibung und Umlaute sind egal, weil ILIAS-Kursnamen
    /// maschinell sind („Technische Informatik | SoSe 26“) und der Nutzer
    /// „informatik“ tippt. Die Liste ist bei mehreren hundert Kursen lang –
    /// deshalb werden nur die ersten 60 gezeigt, sonst wäre das Dropdown
    /// unbedienbar.
    private var treffer: [Kurs] {
        let suchbegriff = kursSuche
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .folding(options: [.caseInsensitive, .diacriticInsensitive], locale: .current)
        let passend = suchbegriff.isEmpty
            ? kurse
            : kurse.filter {
                $0.name.folding(options: [.caseInsensitive, .diacriticInsensitive],
                                locale: .current).contains(suchbegriff)
            }
        return Array(passend.prefix(60))
    }

    private var gewaehlterKursEintrag: Kurs? {
        guard let id = gewaehlterKurs else { return nil }
        return kurse.first { $0.id == id }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header

            // Der mittlere Teil scrollt. Vor „Quellen und Abgabe-Ort“ stand hier
            // eine feste Höhe, die genau für den alten Inhalt passte – mit einem
            // Abschnitt mehr passte er nicht mehr, und der Knopf „Hinzufügen"
            // war vom Bildschirm gerutscht. Scrollen löst das für jeden
            // kommenden Abschnitt mit.
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    QuellenChipAuswahl(quellen: quellen, auswahl: $gewaehlteQuelle)
                    DTrennlinie()
                    // Ganz oben, direkt über den Eingabefeldern: Die
                    // Anmeldung ist die Voraussetzung für alles Weitere, und
                    // sie soll nicht unter einem Formular stehen, das man
                    // schon ausfüllt. Wer den ILIAS-Chip nimmt, sieht
                    // zuerst die Frage nach den Zugangsdaten und erst danach
                    // das Feld, in das der Kurs gehört.
                    if brauchtAnmeldung {
                        anmeldeBlock
                        DTrennlinie()
                    }
                    formular
                    speicherOrtWahl
                }
                .padding(.vertical, 16)
            }
            .scrollBounceBehavior(.basedOnSize)

            DTrennlinie()
            aktionsZeile
                .padding(.top, 14)
        }
        .padding(20)
        // Höhe passt sich dem Inhalt an, aber nur bis zur Bildschirmhöhe –
        // sonst würde der Dialog auf einem kleinen Bildschirm unten abgeschnitten.
        .frame(width: 540, height: min(750, hoeheImFenster))
        .background {
            DVerlauf()
        }
        // Variante D ist ein Dunkel-Design mit festen Werten. Der Dialog hängt
        // als Sheet am Hauptfenster und erbt das Schema zwar – ohne die
        // eigene Vorgabe lägen die halbtransparenten Weiß-Flächen bei hellem
        // System auf Weiß statt auf Schwarz.
        .preferredColorScheme(.dark)
        // Systemknöpfe, Checkbox und Fokusringe der Ablaufsteuerung.
        .tint(D.akzentFuellung)
.onAppear {
        if gewaehlteQuelle.isEmpty {
            gewaehlteQuelle = model.quellen.first?.quelle ?? ""
        }
        // Sicherheit: falls quellen mal leer sein sollte, default auf ILIAS
        if model.quellen.isEmpty {
            model.quellen.append(Quellen.offline[0])
        }
    }
        .onChange(of: gewaehlteQuelle) { _, _ in
            // Werte gehören zur Quelle – nicht mitnehmen in die nächste.
            werte = [:]
            gewaehlterKurs = nil
            kursSuche = ""
            // Ein offener Namens-Dialog gehört zum vorherigen Fach.
            aufraeumen()
        }
        // „Kurse aktualisieren" sitzt in diesem Sheet; ohne den Alert hier
        // erschiene der Hinweis auf fehlende Anmeldung erst nach dem
        // Schließen über „Abbrechen".
        .anmeldeDialog()
        .alert(bestaetigungsTitel, isPresented: zeigeBestaetigung) {
            TextField("Name", text: $bestaetigterName)
            Button("Hinzufügen") { hinzufuegenBestaetigt() }
                .keyboardShortcut(.defaultAction)
            Button("Abbrechen", role: .cancel) { aufraeumen() }
                .keyboardShortcut(.cancelAction)
        } message: {
            // Der ILIAS-Name ist lang und maschinell ("… | SoSe 26"). Der soll
            // nicht der Name sein, mit dem man selbst arbeitet.
            Text("Der Name ist frei wählbar – er wird auch der Ordnername für die Dateien. Später änderbar über Rechtsklick in der Seitenleiste oder einen Klick auf die Überschrift oben.")
        }
    }

    private var zeigeBestaetigung: Binding<Bool> {
        Binding(
            get: { bestaetigterKurs != nil },
            set: { if !$0 { aufraeumen() } }
        )
    }


    private var bestaetigungsTitel: String {
        bestaetigterKurs.map { "\($0.name) hinzufügen?" } ?? "Hinzufügen"
    }

    private var header: some View {
        HStack(spacing: 8) {
            Image(systemName: "plus.circle")
                .symbolRenderingMode(.hierarchical)
                .font(.system(size: 18, weight: .semibold))
                .foregroundStyle(D.akzent)
            Text("Fach hinzufügen")
                .font(.system(size: 17, weight: .semibold, design: .rounded))
                .foregroundStyle(D.text)
            Spacer()
        }
    }

    /// Quellen als umbrechende Chips. Passt sich der Zahl der Quellen an –
    /// vier Quellen ergeben heute fast genau das bisherige Zwei-Zeilen-Layout.
    /// Fester Höhenrahmen für den Formularteil.
    ///
    /// Der Rahmen ist Absicht, nicht Bequemlichkeit: ILIAS zeigt ein
    /// Kurs-Dropdown, die anderen Quellen ein Link-Feld. Ohne festen Rahmen
    /// wäre der Bereich unterschiedlich hoch und der ganze Dialog spränge beim
    /// Wechsel der Quelle-Chips.
    private static let formularHoehe: CGFloat = 232

    @ViewBuilder
    private var formular: some View {
        if let quelle {
            if quelle.hatKursliste {
                KursAuswahl(kurse: kurse, auswahl: $gewaehlterKurs,
                           suche: $kursSuche, hoehe: Self.formularHoehe)
            } else {
                VStack(alignment: .leading, spacing: 11) {
                    ForEach(quelle.formularFelder) { feld in
                        QuellenFeld(titel: titelFuer(feld, quelle: quelle),
                                    platzhalter: feld.platzhalter,
                                    text: bindung(feld))
                    }
                    QuellenHinweis(quelle: quelle)
                }
                .frame(height: Self.formularHoehe, alignment: .top)
            }
        } else {
            Color.clear.frame(height: Self.formularHoehe)
        }
    }

    /// Ein Formularfeld als Binding – der Wert liegt im Wörterbuch, damit ein
    /// Quellenwechsel (`werte = [:]`) alle Felder auf einmal leert.
    private func bindung(_ feld: QuellenEintrag.Feld) -> Binding<String> {
        Binding(
            get: { werte[feld.typ] ?? "" },
            set: { werte[feld.typ] = $0 }
        )
    }

    /// Zielordner-Wahl, bewusst unterhalb des Formulars und damit an
    /// derselben Stelle für **alle** Quellentypen: Wer den Chip wechselt,
    /// soll nichts verschieben sehen. Für ILIAS sitzt sie unter dem
    /// Muss sich der Nutzer für die gewählte Quelle zuerst anmelden?
    ///
    /// Nur dann, wenn die Quelle eine Anmeldung braucht **und** noch keine
    /// hinterlegt ist. Wer schon angemeldet ist – oder eine Quelle ohne Login
    /// gewählt hat – sieht nichts zusätzlich und arbeitet wie bisher weiter.
    ///
    /// Kein Ausweg: Wer ohne Anmeldung anlegt, bekommt ein Fach, das sich
    /// grundsätzlich nicht leeren lässt. ILIAS ist ohne Sitzung dicht, und
    /// Daphne lädt ohne Konto nur die öffentlichen Dateien – beides merkt man
    /// erst Wochen später, wenn der Ordner leer bleibt.
    private var brauchtAnmeldung: Bool {
        guard let quelle, quelle.brauchtAnmeldung else { return false }
        return !anmelden.hatAnmeldung(quelle)
    }

    /// Die Anmeldung direkt im Dialog. Das ist der Grund, warum es hier steht:
    /// Wer zum ersten Mal auf den ILIAS- oder Daphne-Chip geht, weiß an dieser
    /// Stelle ohne Umweg, dass er sich erst anmelden muss – nicht erst, wenn
    /// Wochen später beim ersten Sync nichts passiert.
    private var anmeldeBlock: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Image(systemName: "key.fill")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(D.akzent)
                Text("Für \(quelle?.label ?? "diese Quelle") anmelden")
                    .font(.system(size: 13, weight: .semibold, design: .rounded))
                    .foregroundStyle(D.text)
                Spacer(minLength: 0)
            }

            if let quelle {
                AnmeldeFormular(quelle: quelle, engine: model.engine, kompakt: true)
            }

            Text("Pflicht für diese Quelle – ohne Anmeldung lässt sich das Fach "
                 + "nicht anlegen. Später änderbar unter Einstellungen → Anmeldungen.")
                .font(.system(size: 10, design: .rounded))
                .foregroundStyle(D.text2)
        }
        .padding(12)
        .background(D.flaecheKarte, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous)
            .strokeBorder(D.akzent.opacity(0.35), lineWidth: 1))
    }

    /// Kurs-Dropdown, bei den Link-Quellen mit Abstand unter dem
    /// Link-Kasten – beides ist derselbe Block.
    private var speicherOrtWahl: some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            VStack(alignment: .leading, spacing: 3) {
                Text("Speicherort")
                    .font(.system(size: 12, weight: .semibold, design: .rounded))
                    .foregroundStyle(D.text2)
                Text(speicherortText)
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundStyle(D.textPfad)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(D.pfadBox, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                    .help(speicherortText)
            }
            Spacer(minLength: 8)
            Button("Auswählen …") { waehleZielordner() }
                .dLinkKnopf()
                .help("Eigenen Zielordner für dieses Fach wählen")
            if gewaehlterPfad != nil {
                Button("Standard") { gewaehlterPfad = nil }
                    .dLinkKnopf()
                    .help("Zielordner aus den Einstellungen verwenden")
            }
        }
        .frame(height: 46, alignment: .top)
    }

    /// Zielordner für dieses Fach wählen.
    ///
    /// Bewusst `NSOpenPanel` und nicht der `fileImporter` von SwiftUI: Im
    /// Sheet dieses Dialogs wurde darüber gar kein Panel geöffnet – der Knopf
    /// blieb ohne Wirkung. Die Einstellungen und die Abgabe-Panels wählen
    /// ihre Ordner seit jeher so.
    private func waehleZielordner() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        panel.prompt = "Als Speicherort wählen"
        panel.message = "Wähle den Ordner, in dem der Sync die Dateien zu diesem Fach ablegt:"
        let start = gewaehlterPfad ?? model.downloadDir
        if !start.isEmpty {
            panel.directoryURL = URL(fileURLWithPath: start, isDirectory: true)
        }
        if panel.runModal() == .OK, let url = panel.url {
            gewaehlterPfad = url.path
        }
    }

    /// Der Ordner, den der Sync für dieses Fach anlegen würde.
    ///
    /// Anzeige ist Absicht: Aus „Schreibtisch“ wird „Schreibtisch/Mathe II“,
    /// weil `course_dir` den Fachnamen immer noch anhängt. Den fertigen
    /// Pfad zu zeigen wäre eine Zusage für einen Ordner, den es so nicht
    /// gibt.
    private var speicherortText: String {
        let name = gewaehlterKursEintrag?.name
            ?? (werte["name"] ?? "")
        let fach = Fach(id: 0, name: name.isEmpty ? "Fachname" : name,
                        plan: [:],
                        regeln: .init(folie: [], uebung: [], ausschluss: []),
                        ziel: ["uebung": "Uebungen", "folie": "Folien"],
                        extraktion: nil)
        let ordner = fach.zielordner(pfad: gewaehlterPfad, standard: model.downloadDir)
        return ordner.path
    }

    private func titelFuer(_ feld: QuellenEintrag.Feld, quelle: QuellenEintrag) -> String {
        switch feld.typ {
        case "name": return "Name des Fachs"
        case "link": return "\(quelle.label)-Link"
        case "kursliste": return "Kurs"
        case "passwort": return "Passwort"
        default: return feld.beschriftet
        }
    }

    private var aktionsZeile: some View {
        HStack {
            if quelle?.hatKursliste == true {
                Button {
                    model.runFach(["kurse"])
                } label: {
                    if model.kurseLaeuft {
                        ProgressView()
                            .controlSize(.small)
                            .tint(D.akzent)
                    } else {
                        Label(brauchtAnmeldung
                              ? "Nach Anmeldung: Kurse aktualisieren"
                              : "Kurse aktualisieren",
                              systemImage: "arrow.clockwise")
                            .font(.system(size: 12, design: .rounded))
                    }
                }
                .buttonStyle(.plain)
                .foregroundStyle(D.akzent)
                // Ohne Anmeldung liefert der Lauf nichts: Das Backend müsste
                // sich einloggen und kann es nicht. Der Knopf bleibt deshalb
                // sichtbar – mit dem Hinweis, was zuerst zu tun ist – aber tot.
                .disabled(model.kurseLaeuft || brauchtAnmeldung)
                .help(brauchtAnmeldung
                      ? "Erst oben anmelden – ohne Zugangsdaten kann StudySync die Kursliste nicht laden."
                      : "Lädt die Kursliste aus ILIAS.")
            }

            if model.vorlageVorhanden {
                Toggle("Vorlage übernehmen", isOn: $vorlageAnwenden)
                    .toggleStyle(.checkbox)
                    .font(.system(size: 11, design: .rounded))
                    .foregroundStyle(D.text2)
                    .help("Übernimmt Regeln, Abgabe-Stichworte und Sync-Zeitplan der gespeicherten Vorlage auf das neue Fach")
            }

            Spacer()

            Button("Abbrechen", role: .cancel) { dismiss() }
                .buttonStyle(.plain)
                .font(.system(size: 13, design: .rounded))
                .foregroundStyle(D.text)
                .padding(.horizontal, 12)
                .frame(height: 28)
                .background(D.flaecheKarte,
                            in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .strokeBorder(D.randKarte, lineWidth: 1))
                .keyboardShortcut(.cancelAction)

            Button("Hinzufügen") { hinzufuegen() }
                .buttonStyle(.plain)
                .font(.system(size: 13, weight: .semibold, design: .rounded))
                .foregroundStyle(.white)
                .padding(.horizontal, 16)
                .frame(height: 28)
                .background(D.akzentFuellung,
                            in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                .opacity(istHinzufuegenMoeglich ? 1 : 0.4)
                .keyboardShortcut(.defaultAction)
                .disabled(!istHinzufuegenMoeglich)
        }
    }

    /// Die Namensbestätigung als Block im Dialog, nicht als Alert darüber.
    ///
    /// Der ILIAS-Name ist lang und maschinell („Mathematik II für Studierende
    /// der Informatik - Vorlesung | SoSe 26"). Der soll nicht der Name sein,
    /// mit dem man selbst arbeitet – aber er muss auch kein Pflichtfeld zum
    /// Ändern sein. Deshalb steht hier ein fertiges Textfeld: leer ist der
    /// Rückfall auf den ILIAS-Namen, und „Hinzufügen" legt in jedem Fall an.
    private func hinzufuegen() {
        guard let quelle else { return }
        if quelle.hatKursliste {
            guard let id = gewaehlterKurs, let kurs = kurse.first(where: { $0.id == id }) else { return }
            // Nachfragen lohnt nur, wenn der Name vom ILIAS-Namen abweicht: Der
            // ILIAS-Name ist lang und maschinell („… | SoSe 26"), und meist
            // will man etwas Kürzeres – dann ist die Nachfrage nützlich, weil sie
            // sagt, dass daraus auch der Ordnername wird.
            //
            // Bleibt der Name unverändert, wird ohne Umweg angelegt. Vorher
            // führte jeder ILIAS-Kurs über den Namens-Alert, und dort war das
            // Textfeld beim Absenden leer – `guard !name.isEmpty` kehrte dann
            // kommentarlos zurück und es passierte gar nichts. Wer einfach nur
            // durchklicken wollte, sah danach nur einen geschlossenen Dialog und
            // kein Fach.
            let gewaehlt = (werte["name"] ?? "")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if gewaehlt.isEmpty || gewaehlt == kurs.name {
                legeAn(quelle: quelle, kurs: kurs, name: gewaehlt.isEmpty ? kurs.name : gewaehlt)
            } else {
                bestaetigterKurs = kurs
                bestaetigterName = gewaehlt
            }
        } else {
            fuegeDirektHinzu(quelle: quelle)
        }
    }

    private func hinzufuegenBestaetigt() {
        guard let quelle, let kurs = bestaetigterKurs else { return }
        // Leer ist kein Fehler, sondern der ausdrücklich erlaubte Fall: dann
        // gewinnt der ILIAS-Name. Ohne diesen Fallstrick hieß ein leeres Feld
        // „tun nichts und nichts sagen".
        let getippt = bestaetigterName.trimmingCharacters(in: .whitespacesAndNewlines)
        legeAn(quelle: quelle, kurs: kurs, name: getippt.isEmpty ? kurs.name : getippt)
    }

    /// Der eine Weg, auf dem ein Fach mit Kursliste tatsächlich angelegt wird –
    /// egal ob mit oder ohne Namensbestätigung.
    private func legeAn(quelle: QuellenEintrag, kurs: Kurs, name: String) {
        guard !name.isEmpty else {
            // Nur möglich, wenn ILIAS selbst keinen Namen liefert – dann gibt
            // es nichts zu benennen, was der Nutzer auch nicht sehen kann.
            aufraeumen()
            return
        }
        // Die Kurs-ID wird mitgegeben, weil run.py den Kurs sonst über den Namen
        // auflöst – und der Name ist jetzt ein frei gewählter.
        model.addFach(quelle: quelle, name: name, link: nil, kursId: kurs.id,
                      pfad: gewaehlterPfad)
        if vorlageAnwenden {
            model.runFach(["fach", "vorlage-anwenden", "--name", name])
        }
        aufraeumen()
        dismiss()
    }

    private func aufraeumen() {
        bestaetigterKurs = nil
        bestaetigterName = ""
    }

    /// Quellen ohne Kursliste: der Name wird im Formular getippt, ein
    /// Bestätigungsdialog wäre nur ein Klick ohne Nutzen.
    private func fuegeDirektHinzu(quelle: QuellenEintrag) {
        let name = (werte["name"] ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let link = (werte["link"] ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        model.addFach(quelle: quelle, name: name, link: link.isEmpty ? nil : link,
                      pfad: gewaehlterPfad)
        if vorlageAnwenden {
            model.runFach(["fach", "vorlage-anwenden", "--name", name])
        }
        dismiss()
    }

    private var istHinzufuegenMoeglich: Bool {
        guard let quelle else { return false }
        // Anmeldung zuerst: Ein Fach ohne Zugangsdaten wäre zwar angelegt, aber
        // könnte nie syncen. Der Dialog sagt das oben deutlich – hier passiert
        // es nur auch.
        if brauchtAnmeldung { return false }
        if quelle.hatKursliste {
            return gewaehlterKurs != nil
        }
        let name = (werte["name"] ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return false }
        if quelle.hatFeldLink {
            let link = (werte["link"] ?? "")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            return !link.isEmpty
        }
        return true
    }
}
