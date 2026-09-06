import SwiftUI

struct FachListeView: View {
    @EnvironmentObject var model: AppModel
    @State private var selection: Fach.ID?
    @State private var showHinzufuegen = false

    private var ausgewaehlt: Fach? {
        faecher.first { $0.id == selection }
    }

    private var faecher: [Fach] { model.faecher.sorted { $0.name < $1.name } }

    var body: some View {
        NavigationSplitView {
            VStack(spacing: 0) {
                List(selection: $selection) {
                    Section("Fächer") {
                        ForEach(faecher) { fach in
                            Label(fach.name, systemImage: "book.closed")
                                .tag(fach.id)
                        }
                        if faecher.isEmpty {
                            Text("Noch keine Fächer")
                                .foregroundStyle(.secondary)
                        }
                    }
                }
                .listStyle(.sidebar)

                Divider()
                HStack {
                    Button {
                        showHinzufuegen = true
                    } label: {
                        Label("Hinzufügen", systemImage: "plus")
                    }
                    Button {
                        model.runFach(["kurse"])
                    } label: {
                        Label("Kurse aktualisieren", systemImage: "arrow.clockwise")
                    }
                    .help("Holt die Kursliste von der Website (Login nötig)")
                    Spacer()
                }
                .padding(8)
            }
        } detail: {
            if let fach = ausgewaehlt {
                FachDetailView(fach: fach)
            } else {
                ContentUnavailableView(
                    "Kein Fach ausgewählt",
                    systemImage: "book.closed",
                    description: Text("Wähle links ein Fach aus oder füge eines hinzu.")
                )
            }
        }
        .navigationTitle("ILIAS Downloader")
        .sheet(isPresented: $showHinzufuegen) {
            FachHinzufuegenView()
        }
        .alert("Fehler", isPresented: Binding(
            get: { model.errorMessage != nil },
            set: { if !$0 { model.errorMessage = nil } }
        )) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(model.errorMessage ?? "")
        }
    }
}