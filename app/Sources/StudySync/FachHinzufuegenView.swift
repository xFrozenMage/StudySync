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
    @State private var zeigeOrdnerPicker = false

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
                    if !quellen.isEmpty {
                        QuellenChipAuswahl(quellen: quellen, auswahl: $gewaehlteQuelle)
                        Divider().opacity(0.35)
                        formular
                        Divider().opacity(0.35)
                        speicherOrtWahl
                    }
                }
                .padding(.vertical, 16)
            }
            .scrollBounceBehavior(.basedOnSize)

            Divider().opacity(0.4)
            aktionsZeile
                .padding(.top, 14)
        }
        .padding(20)
        // Höhe passt sich dem Inhalt an, aber nur bis zur Bildschirmhöhe –
        // sonst würde der Dialog auf einem kleinen Bildschirm unten abgeschnitten.
        .frame(width: 540, height: min(620, hoeheImFenster))
        .background(Color(nsColor: .windowBackgroundColor))
        .onAppear {
            if gewaehlteQuelle.isEmpty {
                gewaehlteQuelle = quellen.first?.quelle ?? ""
            }
        }
        .onChange(of: gewaehlteQuelle) { _, _ in
            // Werte gehören zur Quelle – nicht mitnehmen in die nächste.
            werte = [:]
            gewaehlterKurs = nil
            kursSuche = ""
        }
        .fileImporter(isPresented: $zeigeOrdnerPicker,
                      allowedContentTypes: [.folder],
                      allowsMultipleSelection: false) { result in
            if case .success(let urls) = result, let url = urls.first {
                _ = url.startAccessingSecurityScopedResource()
                gewaehlterPfad = url.path
            }
        }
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
                .foregroundStyle(.secondary)
            Text("Fach hinzufügen")
                .font(.system(size: 16, weight: .bold, design: .rounded))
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
            get: { werte[feld.typ.rawValue] ?? "" },
            set: { werte[feld.typ.rawValue] = $0 }
        )
    }

    /// Zielordner-Wahl, bewusst unterhalb des Formulars und damit an
    /// derselben Stelle für **alle** Quellentypen: Wer den Chip wechselt,
    /// soll nichts verschieben sehen. Für ILIAS sitzt sie unter dem
    /// Kurs-Dropdown, bei den Link-Quellen mit Abstand unter dem
    /// Link-Kasten – beides ist derselbe Block.
    private var speicherOrtWahl: some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            VStack(alignment: .leading, spacing: 3) {
                Text("Speicherort")
                    .font(.system(size: 12, weight: .semibold, design: .rounded))
                    .foregroundStyle(.secondary)
                Text(speicherortText)
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundStyle(gewaehlterPfad == nil ? .secondary : .primary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .help(speicherortText)
            }
            Spacer(minLength: 8)
            Button("Auswählen …") { zeigeOrdnerPicker = true }
                .controlSize(.small)
                .help("Eigenen Zielordner für dieses Fach wählen")
            if gewaehlterPfad != nil {
                Button("Standard") { gewaehlterPfad = nil }
                    .controlSize(.small)
                    .help("Zielordner aus den Einstellungen verwenden")
            }
        }
        .frame(height: 46, alignment: .top)
    }

    /// Der Ordner, den der Sync für dieses Fach anlegen würde.
    ///
    /// Anzeige ist Absicht: Aus „Schreibtisch“ wird „Schreibtisch/Mathe II“,
    /// weil `course_dir` den Fachnamen immer noch anhängt. Den fertigen
    /// Pfad zu zeigen wäre eine Zusage für einen Ordner, den es so nicht
    /// gibt.
    private var speicherortText: String {
        let name = gewaehlterKursEintrag?.name
            ?? (werte[QuellenEintrag.Feld.Typ.name.rawValue] ?? "")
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
        case .name: return "Name des Fachs"
        case .link: return "\(quelle.label)-Link"
        case .kursliste: return "Kurs"
        case .passwort: return "Passwort"
        }
    }

    private var aktionsZeile: some View {
        HStack {
            if quelle?.hatKursliste == true {
                Button {
                    model.runFach(["kurse"])
                } label: {
                    if model.kurseLaeuft {
                        ProgressView().controlSize(.small)
                    } else {
                        Label("Kurse aktualisieren", systemImage: "arrow.clockwise")
                            .font(.system(size: 12, design: .rounded))
                    }
                }
                .disabled(model.kurseLaeuft)
            }

            if model.vorlageVorhanden {
                Toggle("Vorlage übernehmen", isOn: $vorlageAnwenden)
                    .toggleStyle(.checkbox)
                    .font(.system(size: 11, design: .rounded))
                    .help("Übernimmt Regeln, Abgabe-Stichworte und Sync-Zeitplan der gespeicherten Vorlage auf das neue Fach")
            }

            Spacer()

            Button("Abbrechen", role: .cancel) { dismiss() }
                .keyboardShortcut(.cancelAction)

            Button("Hinzufügen") { hinzufuegen() }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
                .disabled(!istHinzufuegenMoeglich)
        }
    }

    private func hinzufuegen() {
        guard let quelle else { return }
        if quelle.hatKursliste {
            guard let id = gewaehlterKurs, let kurs = kurse.first(where: { $0.id == id }) else { return }
            // Vor dem Anlegen kurz nachfragen: Bei ILIAS ist der Kursname ein
            // langer, maschineller String – meist will man "Mathe II" darin.
            bestaetigterKurs = kurs
            bestaetigterName = kurs.name
        } else {
            fuegeDirektHinzu(quelle: quelle)
        }
    }

    private func hinzufuegenBestaetigt() {
        guard let quelle, let kurs = bestaetigterKurs else { return }
        let name = bestaetigterName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return }
        // Die Kurs-ID wird mitgegeben, weil run.py den Kurs sonst über den Namen
        // auflöst – und der Name ist jetzt ein frei gewählter.
        model.addFach(quelle: quelle, name: name, link: nil, kursId: kurs.id,
                      pfad: gewaehlterPfad)
        dismiss()
        if vorlageAnwenden {
            model.runFach(["fach", "vorlage-anwenden", "--name", name])
        }
        aufraeumen()
    }

    private func aufraeumen() {
        bestaetigterKurs = nil
        bestaetigterName = ""
    }

    /// Quellen ohne Kursliste: der Name wird im Formular getippt, ein
    /// Bestätigungsdialog wäre nur ein Klick ohne Nutzen.
    private func fuegeDirektHinzu(quelle: QuellenEintrag) {
        let name = (werte[QuellenEintrag.Feld.Typ.name.rawValue] ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let link = (werte[QuellenEintrag.Feld.Typ.link.rawValue] ?? "")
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
        if quelle.hatKursliste {
            return gewaehlterKurs != nil
        }
        let name = (werte[QuellenEintrag.Feld.Typ.name.rawValue] ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return false }
        if quelle.hatFeldLink {
            let link = (werte[QuellenEintrag.Feld.Typ.link.rawValue] ?? "")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            return !link.isEmpty
        }
        return true
    }
}
