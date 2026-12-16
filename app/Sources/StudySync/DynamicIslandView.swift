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
    @ObservedObject var download: DynamicIslandDownloadInfo
    var schliessen: () -> Void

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

                // Nur das aktive Plugin liegt in der Ansicht. Ausgeblendete
                // Plugin-Views würden sonst weiterhin Drop-Ziele anbieten –
                // ein Drop im Dateien-Plugin landete in der Ablage, weil deren
                // Fläche die ganze Insel ausfüllt. Der Datei-Index wird nur
                // gebaut, wenn die Dateien-Ansicht tatsächlich gewählt ist.
                ZStack {
                    if let plugin = plugins.first(where: { $0.id == aktiveId }) {
                        plugin.inhalt()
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

            if sync.zustand != nil {
                kopfSyncAnzeige
                    .padding(.leading, 2)
                    .help(sync.beschreibung)
            } else if download.laeuft {
                DynamicIslandSyncRing(groesse: 12, fortschritt: download.fortschritt)
                    .padding(.leading, 2)
                    .help("Download läuft: \(download.beschreibung)")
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

    @ViewBuilder
    private var kopfSyncAnzeige: some View {
        switch sync.zustand {
        case .laeuft:
            DynamicIslandSyncRing(groesse: 12, fortschritt: sync.fortschritt)
        case .wartet:
            HStack(spacing: 4) {
                Image(systemName: "pause.circle.fill")
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(Color.white.opacity(0.78))
                Text(sync.kurzText)
                    .font(.system(size: 10.5, weight: .medium, design: .rounded))
                    .foregroundStyle(Color.white.opacity(0.72))
                    .lineLimit(1)
            }
        case .fehlgeschlagen:
            HStack(spacing: 4) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(Color(red: 1.0, green: 0.42, blue: 0.36))
                Text(sync.kurzText)
                    .font(.system(size: 10.5, weight: .semibold, design: .rounded))
                    .foregroundStyle(Color(red: 1.0, green: 0.5, blue: 0.44))
                    .lineLimit(1)
            }
        case .dateien:
            HStack(spacing: 4) {
                Image(systemName: "arrow.down.doc.fill")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(Color(red: 0.48, green: 0.9, blue: 0.65))
                Text(sync.kurzText)
                    .font(.system(size: 10.5, weight: .medium, design: .rounded))
                    .foregroundStyle(Color(red: 0.58, green: 0.92, blue: 0.72))
                    .lineLimit(1)
            }
        case nil:
            EmptyView()
        }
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
