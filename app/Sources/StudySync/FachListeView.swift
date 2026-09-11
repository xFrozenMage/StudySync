import SwiftUI

struct FachListeView: View {
    @EnvironmentObject var model: AppModel
    @State private var selection: String?
    @State private var showHinzufuegen = false

    private static let dashboardID = "__dashboard__"

    private var ausgewaehlt: Fach? {
        guard let selection, selection != Self.dashboardID, let id = Int(selection) else { return nil }
        return faecher.first { $0.id == id }
    }

    private var faecher: [Fach] { model.faecher.sorted { $0.name < $1.name } }

    var body: some View {
        NavigationSplitView {
            VStack(spacing: 0) {
                List(selection: $selection) {
                    Section {
                        Label("Übersicht", systemImage: "house.fill")
                            .tag(Self.dashboardID)
                    }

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
                            .tag(fach.id.description)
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
                DashboardView()
            }
        }
        .navigationTitle("StudySync")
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
        .onAppear {
            if selection == nil {
                selection = Self.dashboardID
            }
        }
    }
}