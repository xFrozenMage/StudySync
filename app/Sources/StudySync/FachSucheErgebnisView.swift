import AppKit
import SwiftUI

struct FachSucheErgebnisView: View {
    let suchbegriff: String
    let treffer: [SuchTreffer]
    let ordner: URL

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Ergebnisse für „\(suchbegriff)“")
                    .font(.headline)
                Spacer()
                Text(treffer.count > SuchService.trefferLimit
                     ? "Erste \(SuchService.trefferLimit) Treffer"
                     : "\(treffer.count) Datei(en)")
                    .foregroundStyle(.secondary)
            }
            if treffer.isEmpty {
                ContentUnavailableView(
                    "Keine Treffer",
                    systemImage: "doc.text.magnifyingglass",
                    description: Text("In diesem Fach wurde kein Dokument mit dem Begriff gefunden.")
                )
            } else {
                List(treffer.prefix(SuchService.trefferLimit)) { treffer in
                    HStack(alignment: .top, spacing: 10) {
                        Image(systemName: treffer.imTitelGefunden ? "doc.text" : "doc.text.magnifyingglass")
                            .foregroundStyle(.secondary)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(treffer.dateiname)
                                .font(.body)
                                .textSelection(.enabled)
                            Text(pfadRelativ(treffer.pfad))
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            if let kontext = treffer.kontext {
                                Text("… „\(kontext)“ …")
                                    .font(.caption.monospaced())
                                    .foregroundStyle(.secondary)
                                    .lineLimit(3)
                            }
                        }
                        Spacer()
                        Button("Öffnen") {
                            NSWorkspace.shared.open(treffer.pfad)
                        }
                        Button("Im Finder zeigen") {
                            NSWorkspace.shared.activateFileViewerSelecting([treffer.pfad])
                        }
                    }
                    .padding(.vertical, 2)
                }
            }
        }
        .padding(16)
        .frame(minWidth: 520, minHeight: 380)
    }

    private func pfadRelativ(_ url: URL) -> String {
        let base = ordner.path.hasSuffix("/") ? ordner.path : ordner.path + "/"
        return url.path.replacingOccurrences(of: base, with: "")
    }
}