import SwiftUI

struct FachHinzufuegenView: View {
    @EnvironmentObject var model: AppModel
    @Environment(\.dismiss) private var dismiss

    @State private var gewaehlt: Kurs.ID?
    @State private var eigenerID = ""
    @State private var eigenerName = ""
    @State private var webLink = ""
    @State private var webName = ""
    @State private var modus = 0

    private var kurse: [Kurs] { model.kurse.sorted { $0.name < $1.name } }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Fach hinzufügen")
                .font(.headline)

            Picker("Quelle", selection: $modus) {
                Text("Kursliste").tag(0)
                Text("Manuell").tag(1)
                Text("Von anderer Website").tag(2)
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
                } else if modus == 1 {
                    VStack(alignment: .leading, spacing: 8) {
                        TextField("Kurs-ID (aus run.py list)", text: $eigenerID)
                        TextField("Name", text: $eigenerName)
                    }
                } else {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("Name")
                        TextField("z.B. Technische Informatik SoSe 2026", text: $webName)
                        Text("Link zur Website mit PDF-Dateien (z.B. Nextcloud-Share oder Wiki-Seite)")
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
                Spacer()
                Button("Abbrechen", role: .cancel) { dismiss() }
                Button("Hinzufügen") {
                    if modus == 0, let id = gewaehlt, let kurs = kurse.first(where: { $0.id == id }) {
                        model.runFach(["fach", "add", "--id", "\(kurs.id)", "--name", kurs.name])
                    } else if modus == 1, let id = Int(eigenerID), !eigenerName.isEmpty {
                        model.runFach(["fach", "add", "--id", "\(id)", "--name", eigenerName])
                    } else if modus == 2, !webName.isEmpty, !webLink.isEmpty {
                        model.addFachWeb(name: webName, link: webLink)
                    }
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
                .disabled(modus == 0 ? gewaehlt == nil
                         : modus == 1 ? eigenerID.isEmpty || eigenerName.isEmpty
                         : webName.isEmpty || webLink.isEmpty)
            }
        }
        .padding(20)
        .frame(width: 560, height: 460)
    }
}