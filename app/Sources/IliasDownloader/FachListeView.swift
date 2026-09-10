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
                            HStack {
                                Label(fach.name, systemImage: "book.closed")
                                if model.leereFaecher.contains(fach.id) {
                                    Spacer()
                                    Text("(leer)")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                            }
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
                    Spacer()
                }
                .padding(8)
            }
            .navigationSplitViewColumnWidth(min: 160, ideal: AppEinstellungen.seitenleistenBreite, max: 400)
            .toolbar(removing: .sidebarToggle)
        } detail: {
            if let fach = ausgewaehlt {
                FachDetailView(fach: fach)
                    .id(fach.id)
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