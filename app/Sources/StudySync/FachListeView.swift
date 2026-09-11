import SwiftUI

struct FachListeView: View {
    @EnvironmentObject var model: AppModel
    @State private var selection: String?
    @State private var showHinzufuegen = false
    @State private var fachContextMenu: Fach?
    @State private var zeigeEntfernenDialog = false
    @State private var vorlageFeedback: String?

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
                            .contextMenu {
                                Button {
                                    model.runFach(["fach", "set-vorlage", "--id", "\(fach.id)"])
                                    withAnimation { vorlageFeedback = fach.name }
                                    Task { @MainActor in
                                        try? await Task.sleep(nanoseconds: 2_000_000_000)
                                        withAnimation { if vorlageFeedback == fach.name { vorlageFeedback = nil } }
                                    }
                                } label: {
                                    Label("Als Vorlage speichern", systemImage: "square.and.arrow.down")
                                }
                                Divider()
                                Button(role: .destructive) {
                                    fachContextMenu = fach
                                    zeigeEntfernenDialog = true
                                } label: {
                                    Label("Fach entfernen", systemImage: "trash")
                                }
                            }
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
            .toolbarBackground(.hidden, for: .windowToolbar)
        .sheet(isPresented: $showHinzufuegen) {
            FachHinzufuegenView()
        }
        .confirmationDialog(
            "\u{201E}\(fachContextMenu?.name ?? "")\u{201C} wirklich entfernen?",
            isPresented: $zeigeEntfernenDialog,
            titleVisibility: .visible
        ) {
            Button("Entfernen", role: .destructive) {
                if let fach = fachContextMenu {
                    model.runFach(["fach", "remove", "--id", "\(fach.id)"])
                }
                fachContextMenu = nil
            }
            Button("Abbrechen", role: .cancel) { fachContextMenu = nil }
        } message: {
            Text("Nur der Eintrag wird aus der App entfernt. Die heruntergeladenen Dateien im Zielordner bleiben erhalten.")
        }
        .overlay(alignment: .top) {
            if let name = vorlageFeedback {
                Text("\u{201E}\(name)\u{201C} als Vorlage gespeichert.")
                    .font(.callout)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 8)
                    .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 8))
                    .shadow(color: .black.opacity(0.12), radius: 4, y: 2)
                    .padding(.top, 8)
                    .transition(.move(edge: .top).combined(with: .opacity))
            }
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