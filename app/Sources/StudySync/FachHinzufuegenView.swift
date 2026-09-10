import SwiftUI

struct FachHinzufuegenView: View {
    @EnvironmentObject var model: AppModel
    @Environment(\.dismiss) private var dismiss

    @State private var gewaehlt: Kurs.ID?
    @State private var webLink = ""
    @State private var webName = ""
    @State private var modus = 0
    @State private var vorlageAnwenden = false

    private var kurse: [Kurs] { model.kurse.sorted { $0.name < $1.name } }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Fach hinzufügen")
                .font(.headline)

            Picker("Quelle", selection: $modus) {
                Text("Kursliste").tag(0)
                Text("Von anderer Website").tag(1)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .frame(maxWidth: .infinity)

            ZStack(alignment: .top) {
                if modus == 0 {
                    if kurse.isEmpty {
                        Text("Noch keine Kursliste gespeichert. Klicke unten auf \"Kurse aktualisieren\".")
                            .foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    } else {
                        List(selection: $gewaehlt) {
                            ForEach(kurse) { kurs in
                                Text(kurs.name)
                                    .tag(kurs.id)
                            }
                        }
                        .frame(height: 220)
                    }
                } else {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("Name")
                        TextField("Name des Kurses", text: $webName)
                        Text("Link zur Website mit PDF-Dateien")
                        TextField("https://…", text: $webLink)
                            .textFieldStyle(.roundedBorder)
                        Text("Nur PDFs werden geladen – kein Login nötig. Fächer, Regeln & Sync funktionieren wie bei ILIAS.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)

            HStack {
                Button {
                    model.runFach(["kurse"])
                } label: {
                    if model.kurseLaeuft {
                        ProgressView().controlSize(.small)
                    } else {
                        Text("Kurse aktualisieren …")
                    }
                }
                .disabled(model.kurseLaeuft)
                if model.vorlageVorhanden {
                    Toggle("Gespeicherte Vorlage übernehmen (Regeln, Stichworte, Plan)", isOn: $vorlageAnwenden)
                        .toggleStyle(.checkbox)
                        .font(.caption)
                        .help("Übernimmt Regeln, Abgabe-Stichworte und Sync-Zeitplan der gespeicherten Vorlage auf das neue Fach")
                }
                Spacer()
                Button("Abbrechen", role: .cancel) { dismiss() }
                Button("Hinzufügen") {
                    if modus == 0, let id = gewaehlt, let kurs = kurse.first(where: { $0.id == id }) {
                        model.runFach(["fach", "add", "--id", "\(kurs.id)", "--name", kurs.name])
                        if vorlageAnwenden {
                            model.runFach(["fach", "vorlage-anwenden", "--name", kurs.name])
                        }
                    } else {
                        model.addFachWeb(name: webName, link: webLink)
                        if vorlageAnwenden {
                            model.runFach(["fach", "vorlage-anwenden", "--name", webName])
                        }
                    }
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
                .disabled(modus == 0 ? gewaehlt == nil : webName.isEmpty || webLink.isEmpty)
            }
        }
        .padding(20)
        .frame(width: 520, height: 420)
    }
}