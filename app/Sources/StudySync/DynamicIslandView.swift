import SwiftUI

/// Maße, die nur das echte Display kennt: wie hoch die Menüleiste und wie
/// breit die Notch ist. Das Fenster setzt sie beim Öffnen; die View hält den
/// oberen Streifen darin frei, damit nichts unter der Notch verschwindet.
@MainActor
final class DynamicIslandGeometrie: ObservableObject {
    @Published var notchBreite: CGFloat = 0
    @Published var notchHoehe: CGFloat = 0
}

/// Welches Plugin gerade offen ist – geteilt zwischen Fenster und Inhalt.
///
/// Die Auswahl liegt bewusst hier und nicht als `@AppStorage` in der View: Das
/// Fenster muss beim Wechsel seine Höhe ändern und kann einen Wert, der nur in
/// der SwiftUI-View lebt, nicht beobachten. Der letzte Stand bleibt über
/// `UserDefaults` erhalten.
@MainActor
final class DynamicIslandAuswahl: ObservableObject {
    static let schluessel = "dynamicIsland.aktivesPlugin"

    @Published var aktivesPlugin: String {
        didSet { UserDefaults.standard.set(aktivesPlugin, forKey: Self.schluessel) }
    }

    init(fallback: String) {
        aktivesPlugin = UserDefaults.standard.string(forKey: Self.schluessel) ?? fallback
    }
}

/// Die schwarze Fläche um die Notch: Kopf mit Plugin-Knöpfen, darunter der
/// Inhalt des gewählten Plugins.
struct DynamicIslandView: View {
    let plugins: [any DynamicIslandPlugin]
    @ObservedObject var geometrie: DynamicIslandGeometrie
    @ObservedObject var auswahl: DynamicIslandAuswahl
    @ObservedObject var sync: DynamicIslandSyncInfo
    var schliessen: () -> Void

    /// Plugins werden erst gebaut, wenn sie einmal gewählt wurden. Sonst würde
    /// der Datei-Scan aller Fächer schon beim ersten Öffnen der Ablage laufen,
    /// obwohl niemand die Dateien-Ansicht sehen will.
    @State private var geladenePlugins: Set<String> = []

    private var aktiveId: String {
        plugins.contains { $0.id == auswahl.aktivesPlugin }
            ? auswahl.aktivesPlugin
            : (plugins.first?.id ?? "")
    }

    private var aktiverTitel: String {
        plugins.first { $0.id == aktiveId }?.titel ?? ""
    }

    var body: some View {
        ZStack(alignment: .top) {
            hintergrund

            VStack(spacing: 0) {
                // Die Notch selbst. Hier darf nichts stehen – sie ist schwarz,
                // das Fenster ist schwarz, der Streifen bleibt einfach leer.
                Color.clear
                    .frame(height: geometrie.notchHoehe)

                kopf

                ZStack {
                    ForEach(plugins, id: \.id) { plugin in
                        if geladenePlugins.contains(plugin.id) {
                            plugin.inhalt()
                                .opacity(plugin.id == aktiveId ? 1 : 0)
                                .allowsHitTesting(plugin.id == aktiveId)
                        }
                    }
                }
                .padding(.horizontal, 12)
                .padding(.bottom, 10)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .clipShape(inselForm)
        .overlay(
            inselForm.strokeBorder(Color.white.opacity(0.10), lineWidth: 1)
        )
        .onAppear {
            geladenePlugins.insert(aktiveId)
        }
        .onChange(of: auswahl.aktivesPlugin) { _, _ in
            geladenePlugins.insert(aktiveId)
        }
    }

    // MARK: - Aufbau

    private var hintergrund: some View {
        // Oben reines Schwarz: nur so verschmilzt die Fläche mit der Notch und
        // dem Gehäuserand. Der Verlauf setzt erst darunter ganz dezent ein.
        LinearGradient(
            stops: [
                .init(color: .black, location: 0),
                .init(color: .black, location: 0.18),
                .init(color: Color(hex: 0x0a0a0c), location: 1)
            ],
            startPoint: .top,
            endPoint: .bottom
        )
    }

    private var kopf: some View {
        HStack(spacing: 8) {
            ForEach(plugins, id: \.id) { plugin in
                pluginKnopf(plugin)
            }

            Text(aktiverTitel)
                .font(.system(size: 11.5, weight: .medium, design: .rounded))
                .foregroundStyle(Color.white.opacity(0.42))
                .padding(.leading, 3)

            if sync.laeuft {
                DynamicIslandSyncRing(groesse: 12)
                    .padding(.leading, 2)
                    .help("Sync läuft: \(sync.titel)")
            }

            Spacer(minLength: 10)

            Text(plugins.count > 1 ? "1–\(plugins.count) · ⌥D" : "⌥D")
                .font(.system(size: 10, weight: .medium, design: .rounded))
                .foregroundStyle(Color.white.opacity(0.32))
                .padding(.horizontal, 7)
                .padding(.vertical, 3)
                .background(Capsule().fill(Color.white.opacity(0.06)))
                .help(plugins.count > 1
                      ? "Mit 1–\(plugins.count) das Plugin wechseln · ⌥D schließt"
                      : "⌥D schließt")

            Button(action: schliessen) {
                Image(systemName: "xmark")
                    .font(.system(size: 10.5, weight: .bold))
                    .foregroundStyle(Color.white.opacity(0.7))
                    .frame(width: 26, height: 26)
                    .background(Circle().fill(Color.white.opacity(0.08)))
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .help("Schließen (⌥D oder Esc)")
        }
        .padding(.horizontal, 14)
        .frame(height: 40)
    }

    private func pluginKnopf(_ plugin: any DynamicIslandPlugin) -> some View {
        let aktiv = plugin.id == aktiveId
        let nummer = (plugins.firstIndex { $0.id == plugin.id } ?? 0) + 1
        return Button {
            auswahl.aktivesPlugin = plugin.id
        } label: {
            Image(systemName: plugin.symbol)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(aktiv ? Color.black : Color.white.opacity(0.9))
                .frame(width: 28, height: 28)
                .background(
                    Circle().fill(aktiv ? Color.white : Color.white.opacity(0.09))
                )
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .help("\(plugin.titel) (Taste \(nummer))")
    }

    private var inselForm: UnevenRoundedRectangle {
        UnevenRoundedRectangle(
            topLeadingRadius: 0,
            bottomLeadingRadius: 34,
            bottomTrailingRadius: 34,
            topTrailingRadius: 0,
            style: .continuous
        )
    }
}
