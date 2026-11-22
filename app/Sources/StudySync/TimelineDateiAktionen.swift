import SwiftUI
import AppKit

@MainActor
final class TimelineDateiAktionen: ObservableObject {
    struct KopierMeldung: Identifiable {
        let id = UUID()
        let titel: String
        let text: String
    }

    @Published var diffDatei: TimelineDatei?
    @Published var kopierMeldung: KopierMeldung?
    @Published private(set) var kopiert = false
    @Published private var geoeffnet: Set<String>

    private let defaults = UserDefaults.standard
    private let neuSeit: Date
    private var sichtbareVersionen: Set<String>

    init() {
        let start = defaults.object(forKey: "timeline.neuSeit") as? Date
            ?? Date.now.addingTimeInterval(-86_400)
        neuSeit = start
        defaults.set(start, forKey: "timeline.neuSeit")
        geoeffnet = Set(defaults.stringArray(forKey: "timeline.geoeffnet") ?? [])
        sichtbareVersionen = Set(defaults.stringArray(forKey: "timeline.sichtbareVersionen") ?? [])
    }

    func istNeu(_ datei: TimelineDatei) -> Bool {
        datei.datum >= neuSeit && !geoeffnet.contains(dateischluessel(datei))
    }

    func siehtVersion(_ datei: TimelineDatei) -> Bool {
        let key = "\(dateischluessel(datei))#\(datei.version)"
        guard sichtbareVersionen.insert(key).inserted else { return false }
        defaults.set(Array(sichtbareVersionen), forKey: "timeline.sichtbareVersionen")
        return true
    }

    func oeffne(_ datei: TimelineDatei) {
        guard NSWorkspace.shared.open(datei.url) else { return }
        if istNeu(datei), geoeffnet.insert(dateischluessel(datei)).inserted {
            defaults.set(Array(geoeffnet), forKey: "timeline.geoeffnet")
        }
    }

    private func dateischluessel(_ datei: TimelineDatei) -> String {
        "\(datei.url.path)#\(datei.datum.timeIntervalSince1970)"
    }

    func kopiere(_ beilagen: [TimelineBeilage]) {
        guard !kopiert, !beilagen.isEmpty else { return }
        let panel = NSOpenPanel()
        panel.title = "Zielordner für Beilagen wählen"
        panel.prompt = "Kopieren"
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        kopiert = true

        let dateien = beilagen.map(\.datei.url)
        let abgeschlossen: (NSApplication.ModalResponse) -> Void = { antwort in
            guard antwort == .OK, let ordner = panel.url else {
                self.kopiert = false
                return
            }
            Task {
                let fehler = await Task.detached(priority: .userInitiated) {
                    Self.kopiere(dateien, nach: ordner)
                }.value
                self.kopiert = false
                let kopiert = dateien.count - fehler.count
                self.kopierMeldung = KopierMeldung(
                    titel: kopiert == 1 ? "1 Beilage kopiert" : "\(kopiert) Beilagen kopiert",
                    text: fehler.isEmpty ? ordner.path : "Fehlgeschlagene Kopien:\n\(fehler.joined(separator: "\n"))"
                )
            }
        }
        if let fenster = NSApp.keyWindow {
            panel.beginSheetModal(for: fenster, completionHandler: abgeschlossen)
        } else {
            panel.begin(completionHandler: abgeschlossen)
        }
    }

    nonisolated private static func kopiere(_ dateien: [URL], nach ordner: URL) -> [String] {
        let zugriff = ordner.startAccessingSecurityScopedResource()
        defer { if zugriff { ordner.stopAccessingSecurityScopedResource() } }

        let manager = FileManager.default
        return dateien.compactMap { quelle in
            var ziel = ordner.appendingPathComponent(quelle.lastPathComponent)
            var nummer = 2
            while true {
                do {
                    try manager.copyItem(at: quelle, to: ziel)
                    return nil
                } catch CocoaError.fileWriteFileExists {
                    let name = quelle.deletingPathExtension().lastPathComponent
                    ziel = ordner.appendingPathComponent("\(name) (\(nummer))")
                    if !quelle.pathExtension.isEmpty { ziel.appendPathExtension(quelle.pathExtension) }
                    nummer += 1
                } catch {
                    return quelle.lastPathComponent + " · " + error.localizedDescription
                }
            }
        }
    }
}

extension TimelineDatei {
    var dateiSymbol: String {
        switch url.pathExtension.lowercased() {
        case "pdf": return "doc.richtext"
        case "zip", "gz", "7z", "tar": return "doc.zipper"
        case "png", "jpg", "jpeg", "gif", "heic": return "photo"
        case "sql", "py", "js", "java", "json", "ipynb": return "chevron.left.forwardslash.chevron.right"
        case "csv", "tsv", "xlsx": return "tablecells"
        default: return "doc.text"
        }
    }
}

extension View {
    @MainActor
    func timelineDateimenue(
        _ datei: TimelineDatei, aktionen: TimelineDateiAktionen, folienNachKapitel: Binding<Bool>? = nil
    ) -> some View {
        contextMenu {
            Button("Öffnen") { aktionen.oeffne(datei) }
            if datei.aktualisiert {
                Button("Änderungen anzeigen") { aktionen.diffDatei = datei }
            }
            Button("Im Finder zeigen") {
                NSWorkspace.shared.activateFileViewerSelecting([datei.url])
            }
            Button("Pfad kopieren") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(datei.url.path, forType: .string)
            }
            ShareLink(item: datei.url)
            if let folienNachKapitel {
                Divider()
                Button(folienNachKapitel.wrappedValue ? "Folien nach Wochen gruppieren" : "Folien nach Kapiteln gruppieren") {
                    folienNachKapitel.wrappedValue.toggle()
                }
            }
        }
    }
}

/// Finder erhält eine echte Datei-URL mit der Operation „Kopieren“.
struct TimelineDateiZiehen: NSViewRepresentable {
    let datei: URL
    let oeffnen: () -> Void

    func makeNSView(context: Context) -> ZiehView { ZiehView() }

    func updateNSView(_ view: ZiehView, context: Context) {
        view.datei = datei
        view.oeffnen = oeffnen
    }

    final class ZiehView: NSView, NSDraggingSource {
        var datei: URL?
        var oeffnen: (() -> Void)?
        private var start: NSPoint?
        private var gezogen = false

        override func hitTest(_ point: NSPoint) -> NSView? {
            // Rechtsklicks gehen an das SwiftUI-Kontextmenü der Zeile.
            switch NSApp.currentEvent?.type {
            case .leftMouseDown, .leftMouseUp, .leftMouseDragged: return super.hitTest(point)
            default: return nil
            }
        }

        override func mouseDown(with event: NSEvent) {
            start = event.locationInWindow
            gezogen = false
        }

        override func mouseUp(with event: NSEvent) {
            if !gezogen, event.clickCount == 2 { oeffnen?() }
            start = nil
        }

        override func mouseDragged(with event: NSEvent) {
            guard !gezogen, let start, let datei else { return }
            let punkt = event.locationInWindow
            guard hypot(punkt.x - start.x, punkt.y - start.y) >= 4 else { return }
            gezogen = true

            let hier = convert(punkt, from: nil)
            let item = NSDraggingItem(pasteboardWriter: datei as NSURL)
            item.setDraggingFrame(NSRect(x: hier.x - 16, y: hier.y - 16, width: 32, height: 32),
                                  contents: NSWorkspace.shared.icon(forFile: datei.path))
            beginDraggingSession(with: [item], event: event, source: self)
        }

        func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
            .copy
        }
    }
}
