import AppKit
import QuickLookThumbnailing
import SwiftUI

/// Plugin „Ablage“: ein einziges Feld, das zugleich Ablagefläche und Liste ist.
///
/// Die Dateien liegen als waagerechte Reihe kleiner Vorschaukarten nebeneinander
/// – wie in einem Tablett. Das hält die Insel flach und macht PDFs, Folien und
/// Videos schon am Bild erkennbar, ohne die Datei zu öffnen.
struct AblageInselView: View {
    @ObservedObject var store: AblageStore

    @State private var zielAktiv = false

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            kopfzeile

            if store.eintraege.isEmpty {
                leerZustand
            } else {
                ScrollView(.horizontal, showsIndicators: false) {
                    LazyHStack(spacing: 6) {
                        ForEach(store.eintraege) { eintrag in
                            karte(eintrag)
                        }
                    }
                    .padding(.vertical, 1)
                }
            }

            if let meldung = store.meldung {
                Text(meldung)
                    .font(.system(size: 9.5, design: .rounded))
                    .foregroundStyle(Color.orange)
                    .lineLimit(1)
            }
        }
        .padding(9)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .fill(Color.white.opacity(zielAktiv ? 0.075 : 0.04))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .strokeBorder(
                    zielAktiv ? D.akzent.opacity(0.9) : Color.white.opacity(0.16),
                    style: StrokeStyle(lineWidth: 1.5, dash: [6, 5])
                )
        )
        .dropDestination(for: URL.self) { urls, _ in
            guard !urls.isEmpty else { return false }
            store.hinzufuegen(urls)
            return true
        } isTargeted: { aktiv in
            zielAktiv = aktiv
        }
        .animation(.easeOut(duration: 0.15), value: zielAktiv)
    }

    // MARK: - Kopf

    private var kopfzeile: some View {
        HStack(spacing: 6) {
            Image(systemName: "tray.full")
                .font(.system(size: 10.5, weight: .medium))
                .foregroundStyle(Color.white.opacity(0.55))

            Text("Ablage")
                .font(.system(size: 12.5, weight: .semibold, design: .rounded))
                .foregroundStyle(Color.white)

            Text("\(store.eintraege.count)")
                .font(.system(size: 9.5, weight: .semibold, design: .rounded))
                .foregroundStyle(Color.white.opacity(0.55))
                .padding(.horizontal, 6)
                .padding(.vertical, 1)
                .background(Capsule().fill(Color.white.opacity(0.08)))

            Spacer(minLength: 4)

            if !store.eintraege.isEmpty {
                Button {
                    store.oeffneOrdnerImFinder()
                } label: {
                    Label("Im Finder", systemImage: "folder")
                        .font(.system(size: 9.5, weight: .medium, design: .rounded))
                        .foregroundStyle(D.akzent)
                }
                .buttonStyle(.plain)
                .help("Ablage-Ordner im Finder öffnen")
            }
        }
    }

    // MARK: - Inhalt

    private var leerZustand: some View {
        VStack(spacing: 2) {
            Spacer(minLength: 0)
            HStack(spacing: 9) {
                Image(systemName: zielAktiv ? "arrow.down.circle.fill" : "tray.and.arrow.down.fill")
                    .font(.system(size: 19, weight: .medium))
                    .foregroundStyle(zielAktiv ? D.akzent : Color.white.opacity(0.75))
                VStack(alignment: .leading, spacing: 1) {
                    Text(zielAktiv ? "Loslassen" : "Dateien hier ablegen")
                        .font(.system(size: 12.5, weight: .semibold, design: .rounded))
                        .foregroundStyle(Color.white)
                    Text("Ziehen, loslassen, später wiederfinden.")
                        .font(.system(size: 9.5, design: .rounded))
                        .foregroundStyle(Color.white.opacity(0.40))
                        .lineLimit(1)
                }
            }
            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity)
    }

    /// Eine Karte: Vorschau oben, Dateiname darunter. Beim Überfahren legt sich
    /// eine kleine Knopfleiste über den unteren Rand der Vorschau; die Karte
    /// selbst bleibt ruhig und zeigt keine dauerhaften Knöpfe.
    private func karte(_ eintrag: AblageEintrag) -> some View {
        AblageKarte(store: store, eintrag: eintrag)
    }
}

/// Eine einzelne Dateikarte mit Quick-Look-Vorschau.
///
/// Die Vorschau wird erst geladen, wenn die Karte sichtbar wird (`task`), und
/// bleibt danach im State. So kostet eine lange Ablage nur für die Dateien
/// Rechenzeit, die tatsächlich im Blick sind.
private struct AblageKarte: View {
    @ObservedObject var store: AblageStore
    let eintrag: AblageEintrag

    @State private var vorschau: NSImage?
    @State private var schwebt = false

    private let kartenBreite: CGFloat = 64
    private let vorschauHoehe: CGFloat = 48

    var body: some View {
        VStack(spacing: 3) {
            ZStack(alignment: .bottom) {
                vorschauFlaeche

                if schwebt {
                    aktionsLeiste
                        .padding(.bottom, 3)
                        .transition(.opacity)
                }
            }
            .frame(width: kartenBreite - 8, height: vorschauHoehe)

            Text(eintrag.name)
                .font(.system(size: 9, weight: .medium, design: .rounded))
                .foregroundStyle(Color.white.opacity(0.9))
                .lineLimit(1)
                .truncationMode(.middle)
                .frame(width: kartenBreite - 4)
        }
        .padding(.vertical, 4)
        .padding(.horizontal, 2)
        .frame(width: kartenBreite)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(Color.white.opacity(schwebt ? 0.08 : 0.035))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(Color.white.opacity(schwebt ? 0.16 : 0.06), lineWidth: 1)
        )
        .contentShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        .onHover { innen in
            schwebt = innen
        }
        .onTapGesture(count: 2) {
            store.oeffnen(eintrag)
        }
        .onDrag {
            NSItemProvider(contentsOf: store.url(fuer: eintrag)) ?? NSItemProvider()
        }
        .contextMenu {
            Button("Öffnen") { store.oeffnen(eintrag) }
            Button("Im Finder zeigen") { store.zeigeImFinder(eintrag) }
            Divider()
            Button("Aus der Ablage entfernen", role: .destructive) { store.entferne(eintrag) }
        }
        .help("\(eintrag.name) · \(groesse(eintrag.groesse)) · \(datum(eintrag.hinzugefuegt))")
        .animation(.easeOut(duration: 0.12), value: schwebt)
        .task(id: eintrag.id) {
            await ladeVorschau()
        }
    }

    // MARK: - Vorschau

    private var vorschauFlaeche: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .fill(Color.white.opacity(0.06))

            if let vorschau {
                Image(nsImage: vorschau)
                    .resizable()
                    .aspectRatio(contentMode: .fit)
                    .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
            } else {
                Image(systemName: symbol(fuer: eintrag.name))
                    .font(.system(size: 19, weight: .regular))
                    .foregroundStyle(Color.white.opacity(0.55))
            }
        }
        .overlay(
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .strokeBorder(Color.white.opacity(0.07), lineWidth: 1)
        )
    }

    private var aktionsLeiste: some View {
        HStack(spacing: 0) {
            aktionsKnopf("arrow.up.forward.app", hilfe: "Öffnen") {
                store.oeffnen(eintrag)
            }
            aktionsKnopf("folder", hilfe: "Im Finder zeigen") {
                store.zeigeImFinder(eintrag)
            }
            aktionsKnopf("trash", hilfe: "Aus der Ablage entfernen") {
                store.entferne(eintrag)
            }
        }
        .padding(.horizontal, 2)
        .background(
            Capsule().fill(Color.black.opacity(0.68))
        )
    }

    private func aktionsKnopf(_ symbol: String, hilfe: String,
                              aktion: @escaping () -> Void) -> some View {
        Button(action: aktion) {
            Image(systemName: symbol)
                .font(.system(size: 9, weight: .semibold))
                .foregroundStyle(Color.white.opacity(0.92))
                .frame(width: 18, height: 17)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(hilfe)
    }

    @MainActor
    private func ladeVorschau() async {
        vorschau = nil
        let url = store.url(fuer: eintrag)
        guard FileManager.default.fileExists(atPath: url.path) else { return }
        let anfrage = QLThumbnailGenerator.Request(
            fileAt: url,
            size: CGSize(width: 128, height: 96),
            scale: 2,
            representationTypes: .thumbnail
        )
        guard let darstellung = try? await QLThumbnailGenerator.shared
            .generateBestRepresentation(for: anfrage) else { return }
        vorschau = NSImage(
            cgImage: darstellung.cgImage,
            size: NSSize(width: darstellung.cgImage.width, height: darstellung.cgImage.height)
        )
    }

    // MARK: - Darstellung

    private func symbol(fuer name: String) -> String {
        switch (name as NSString).pathExtension.lowercased() {
        case "pdf": return "doc.richtext"
        case "png", "jpg", "jpeg", "heic", "gif", "tiff", "webp": return "photo"
        case "mp4", "mov", "m4v", "avi", "mkv": return "film"
        case "mp3", "m4a", "wav", "aiff": return "waveform"
        case "zip", "rar", "7z", "tar", "gz": return "archivebox"
        case "doc", "docx", "odt", "rtf": return "doc.text"
        case "xls", "xlsx", "csv", "numbers": return "tablecells"
        case "ppt", "pptx", "key": return "rectangle.on.rectangle"
        case "swift", "py", "js", "ts", "html", "css", "json", "sh": return "chevron.left.forwardslash.chevron.right"
        default: return "doc"
        }
    }

    private func groesse(_ bytes: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }

    private func datum(_ datum: Date) -> String {
        Self.relativ.localizedString(for: datum, relativeTo: Date())
    }

    private static let relativ: RelativeDateTimeFormatter = {
        let formatter = RelativeDateTimeFormatter()
        formatter.locale = Locale(identifier: "de_DE")
        formatter.unitsStyle = .short
        return formatter
    }()
}
