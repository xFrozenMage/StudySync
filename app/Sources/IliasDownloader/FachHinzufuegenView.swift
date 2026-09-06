import SwiftUI

struct FachHinzufuegenView: View {
    @EnvironmentObject var model: AppModel
    @Environment(\.dismiss) private var dismiss

    @State private var gewaehlt: Kurs.ID?
    @State private var eigenerID = ""
    @State private var eigenerName = ""
    @State private var modus = 0

    private var kurse: [Kurs] { model.kurse.sorted { $0.name < $1.name } }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Fach hinzufügen")
                .font(.headline)

            Picker("Quelle", selection: $modus) {
                Text("Aus gespeicherter Kursliste").tag(0)
                Text("Manuell (ID + Name)").tag(1)
            }
            .pickerStyle(.segmented)

            if modus == 0 {
                if kurse.isEmpty {
                    Text("Noch keine Kursliste gespeichert. Klicke unten auf \"Kurse aktualisieren\".")
                        .foregroundStyle(.secondary)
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
                TextField("Kurs-ID (aus run.py list)", text: $eigenerID)
                TextField("Name", text: $eigenerName)
            }

            HStack {
                Button("Kurse aktualisieren …") {
                    model.runFach(["kurse"])
                }
                Spacer()
                Button("Abbrechen", role: .cancel) { dismiss() }
                Button("Hinzufügen") {
                    if modus == 0, let id = gewaehlt, let kurs = kurse.first(where: { $0.id == id }) {
                        model.runFach(["fach", "add", "--id", "\(kurs.id)", "--name", kurs.name])
                    } else if modus == 1, let id = Int(eigenerID), !eigenerName.isEmpty {
                        model.runFach(["fach", "add", "--id", "\(id)", "--name", eigenerName])
                    }
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
                .disabled(modus == 0 ? gewaehlt == nil : eigenerID.isEmpty || eigenerName.isEmpty)
            }
        }
        .padding(20)
        .frame(width: 460)
    }
}