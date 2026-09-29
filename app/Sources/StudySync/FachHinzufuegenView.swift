import SwiftUI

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

    private var quellen: [QuellenEintrag] { model.quellen }

    private var quelle: QuellenEintrag? {
        quellen.first { $0.quelle == gewaehlteQuelle } ?? quellen.first
    }

    private var kurse: [Kurs] { model.kurse.sorted { $0.name < $1.name } }

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            header

            if !quellen.isEmpty {
                quellenWahl
                Divider().opacity(0.35)
                formular
            }

            Divider().opacity(0.4)
            aktionsZeile
        }
        .padding(20)
        .frame(width: 540, height: 470)
        .onAppear {
            if gewaehlteQuelle.isEmpty {
                gewaehlteQuelle = quellen.first?.quelle ?? ""
            }
        }
        .onChange(of: gewaehlteQuelle) { _, _ in
            // Werte gehören zur Quelle – nicht mitnehmen in die nächste.
            werte = [:]
            gewaehlterKurs = nil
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
    private var quellenWahl: some View {
        VStack(alignment: .leading, spacing: 7) {
            Text("Quelle")
                .font(.system(size: 12, weight: .semibold, design: .rounded))
                .foregroundStyle(.secondary)
            FlowLayout {
                ForEach(quellen) { eintrag in
                    quellenChip(eintrag)
                }
            }
        }
    }

    private func quellenChip(_ eintrag: QuellenEintrag) -> some View {
        let gewaehlt = eintrag.quelle == gewaehlteQuelle
        return Button {
            gewaehlteQuelle = eintrag.quelle
        } label: {
            HStack(spacing: 5) {
                Image(systemName: eintrag.symbol)
                    .font(.system(size: 10, weight: .semibold))
                Text(eintrag.label)
                    .font(.system(size: 12, weight: gewaehlt ? .semibold : .regular, design: .rounded))
            }
            .padding(.horizontal, 11)
            .padding(.vertical, 6)
            .background {
                Capsule().fill(gewaehlt
                    ? Quellen.farbe(eintrag.farbe).opacity(0.18)
                    : Color.primary.opacity(0.05))
            }
            .overlay {
                Capsule().stroke(gewaehlt
                    ? Quellen.farbe(eintrag.farbe).opacity(0.55)
                    : Color.primary.opacity(0.08), lineWidth: 1)
            }
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .help(eintrag.label)
    }

    @ViewBuilder
    private var formular: some View {
        if let quelle {
            if quelle.hatKursliste {
                kursListe(quelle)
            } else {
                VStack(alignment: .leading, spacing: 11) {
                    ForEach(quelle.optionaleFelder) { feld in
                        textFeld(quelle: quelle, feld: feld)
                    }
                    hinweis(quelle)
                }
                .frame(height: 230, alignment: .top)
            }
        }
    }

    private func kursListe(_ quelle: QuellenEintrag) -> some View {
        Group {
            if kurse.isEmpty {
                VStack(spacing: 12) {
                    Image(systemName: "tray")
                        .font(.system(size: 32))
                        .foregroundStyle(.secondary)
                    Text("Noch keine Kursliste gespeichert.\nKlicke unten auf „Kurse aktualisieren“.")
                        .font(.system(size: 13, design: .rounded))
                        .multilineTextAlignment(.center)
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: 230)
            } else {
                List(selection: $gewaehlterKurs) {
                    ForEach(kurse) { kurs in
                        HStack(spacing: 8) {
                            ZStack {
                                RoundedRectangle(cornerRadius: 6, style: .continuous)
                                    .fill(Color.primary.opacity(0.06))
                                    .frame(width: 22, height: 20)
                                    .overlay(
                                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                                            .stroke(Color.primary.opacity(0.08), lineWidth: 0.5)
                                    )
                                Image(systemName: "book.closed")
                                    .font(.system(size: 10, weight: .medium))
                                    .foregroundStyle(.secondary)
                            }
                            Text(kurs.name)
                                .font(.system(size: 13, design: .rounded))
                        }
                        .tag(kurs.id)
                        .padding(.vertical, 2)
                    }
                }
                .frame(height: 230)
                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            }
        }
    }

    private func textFeld(quelle: QuellenEintrag, feld: QuellenEintrag.Feld) -> some View {
        let bind = Binding(
            get: { werte[feld.typ.rawValue] ?? "" },
            set: { werte[feld.typ.rawValue] = $0 }
        )
        return VStack(alignment: .leading, spacing: 5) {
            Text(titelFuer(feld, quelle: quelle))
                .font(.system(size: 12, weight: .semibold, design: .rounded))
                .foregroundStyle(.secondary)
            TextField(feld.platzhalter ?? titelFuer(feld, quelle: quelle), text: bind)
                .textFieldStyle(.plain)
                .font(.system(size: 13, design: .rounded))
                .padding(.horizontal, 10)
                .padding(.vertical, 7)
                .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .stroke(Color.primary.opacity(0.1), lineWidth: 0.8))
        }
    }

    private func titelFuer(_ feld: QuellenEintrag.Feld, quelle: QuellenEintrag) -> String {
        switch feld.typ {
        case .name: return "Name des Fachs"
        case .link: return "\(quelle.label)-Link"
        case .kursliste: return "Kurs"
        case .passwort: return "Passwort"
        }
    }

    private func hinweis(_ quelle: QuellenEintrag) -> some View {
        Text(quelle.brauchtAnmeldung
             ? "Lädt automatisch herunter. Für die Anmeldung bei \(quelle.label) wird das Passwort aus den Einstellungen (→ Anmeldungen) verwendet."
             : "Lädt automatisch herunter – kein Login nötig. Regeln, Abgabe-Erkennung & Sync funktionieren wie gewohnt.")
            .font(.system(size: 11, design: .rounded))
            .foregroundStyle(.secondary)
            .padding(.top, 2)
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
        model.addFach(quelle: quelle, name: name, link: nil, kursId: kurs.id)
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
        let name = (werte[QuellenEintrag.Feld.Typ.name.rawValue] ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let link = (werte[QuellenEintrag.Feld.Typ.link.rawValue] ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        model.addFach(quelle: quelle, name: name, link: link.isEmpty ? nil : link)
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
