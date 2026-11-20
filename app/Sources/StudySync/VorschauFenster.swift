import AppKit
import PDFKit

/// Kleines Vorschau-Fenster für ein Übungsblatt-PDF. Erscheint auf dem
/// AKTUELLEN Schreibtisch (Space), damit der Nutzer das Blatt direkt dort
/// begutachten kann, wo er gerade arbeitet. Es gibt genau eine Instanz:
/// erneutes Klicken auf „Vorschau“ füllt dasselbe Fenster mit dem neuen Blatt.
final class VorschauFenster: NSObject, NSWindowDelegate {
    static let shared = VorschauFenster()

    private var fenster: NSWindow?
    private let pdfView = PDFView()

    private override init() {
        super.init()
    }

    func zeige(datei: URL) {
        guard let dokument = PDFDocument(url: datei) else {
            let alert = NSAlert()
            alert.messageText = "PDF-Vorschau nicht verfügbar"
            alert.informativeText = "„\(datei.lastPathComponent)“ konnte nicht geöffnet werden."
            NSApp.activate(ignoringOtherApps: true)
            alert.runModal()
            return
        }
        if fenster == nil {
            baueFenster()
        }
        guard let fenster else { return }
        pdfView.document = dokument
        fenster.title = datei.lastPathComponent
        NSApp.setActivationPolicy(.regular)
        fenster.makeKeyAndOrderFront(nil)
        NSRunningApplication.current.activate(options: [.activateAllWindows])
        NSApp.activate(ignoringOtherApps: true)
    }

    private func baueFenster() {
        let f = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 440, height: 580),
            styleMask: [.titled, .closable, .resizable],
            backing: .buffered,
            defer: false
        )
        f.center()
        f.isReleasedWhenClosed = false
        // Auf dem aktuellen Schreibtisch (Space) anzeigen – nicht auf dem
        // Space, auf dem die App sonst liegt.
        f.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary]
        if #available(macOS 11.0, *) {
            f.toolbarStyle = .unified
        }
        f.isRestorable = false
        f.delegate = self

        pdfView.autoScales = true
        pdfView.displayMode = .singlePageContinuous
        pdfView.minScaleFactor = 0.4
        pdfView.maxScaleFactor = 4.0
        f.contentView = pdfView

        fenster = f
    }

    func windowWillClose(_ notification: Notification) {
        guard let fenster = notification.object as? NSWindow, fenster === self.fenster else { return }
        self.fenster = nil
        pdfView.document = nil
        // Zurück zur ruhigen Menüleisten-App, falls kein anderes Fenster offen ist.
        if NSApp.windows.allSatisfy({ !$0.isVisible }) {
            NSApp.setActivationPolicy(.accessory)
        }
    }
}