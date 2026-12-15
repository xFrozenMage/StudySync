import AppKit
import Foundation
import UniformTypeIdentifiers

/// Teilen-Erweiterung für das macOS-Teilen-Menü („Zu Island hinzufügen“).
///
/// Die Erweiterung läuft in einer eigenen Sandbox und darf die Ablage von
/// StudySync nicht direkt schreiben. Sie kopiert die geteilten Dateien deshalb
/// in einen Eingangsordner in ihrem Container und öffnet anschließend das
/// URL-Schema `studysync://ablage`. Die Haupt-App liest den Eingang aus,
/// übernimmt die Dateien in die Ablage und zeigt die Insel.
@objc(ShareViewController)
final class ShareViewController: NSViewController {
    /// Name des Eingangsordners im Sandbox-Container. Die Haupt-App sucht ihn
    /// unter `~/Library/Containers/de.studysync.ablage-share/Data/`.
    static let eingangName = "Ablage-Eingang"

    /// Jede geteilte Datei bekommt einen eigenen Unterordner, damit gleiche
    /// Dateinamen aus verschiedenen Quellen nicht kollidieren.
    private let fm = FileManager.default
    private var gestartet = false

    // MARK: - Lebenszyklus

    override func loadView() {
        // Ohne Nib: eine kleine Fläche, die nur zeigt, dass etwas passiert.
        let flaeche = NSView(frame: NSRect(x: 0, y: 0, width: 300, height: 64))

        let spinner = NSProgressIndicator()
        spinner.style = .spinning
        spinner.controlSize = .small
        spinner.startAnimation(nil)
        spinner.translatesAutoresizingMaskIntoConstraints = false

        let label = NSTextField(labelWithString: "Zu Island hinzufügen …")
        label.font = .systemFont(ofSize: 13, weight: .medium)
        label.translatesAutoresizingMaskIntoConstraints = false

        flaeche.addSubview(spinner)
        flaeche.addSubview(label)
        NSLayoutConstraint.activate([
            spinner.leadingAnchor.constraint(equalTo: flaeche.leadingAnchor, constant: 18),
            spinner.centerYAnchor.constraint(equalTo: flaeche.centerYAnchor),
            label.leadingAnchor.constraint(equalTo: spinner.trailingAnchor, constant: 10),
            label.trailingAnchor.constraint(lessThanOrEqualTo: flaeche.trailingAnchor, constant: -18),
            label.centerYAnchor.constraint(equalTo: flaeche.centerYAnchor),
        ])
        view = flaeche
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        // Manche Hosts rufen nur die View auf, ohne `beginRequest(with:)`.
        starteFallsNoetig()
    }

    override func beginRequest(with context: NSExtensionContext) {
        starteFallsNoetig(context)
    }

    // MARK: - Ablauf

    private func starteFallsNoetig(_ kontext: NSExtensionContext? = nil) {
        guard !gestartet, let context = kontext ?? extensionContext else { return }
        gestartet = true

        let anhaenge = (context.inputItems as? [NSExtensionItem] ?? [])
            .flatMap { $0.attachments ?? [] }
        guard !anhaenge.isEmpty else {
            beende(context)
            return
        }

        let eingang = Self.eingang
        try? fm.createDirectory(at: eingang, withIntermediateDirectories: true)

        let gruppe = DispatchGroup()
        let zaehler = Zaehler()

        for anhang in anhaenge {
            if anhang.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) {
                gruppe.enter()
                anhang.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil) { [weak self] objekt, _ in
                    defer { gruppe.leave() }
                    guard let self,
                          let url = Self.dateiURL(aus: objekt),
                          self.kopiere(url, nach: eingang) else { return }
                    zaehler.erhoehe()
                }
            } else if let typ = Self.dateiTyp(anhang) {
                // Bilder/Movies aus anderen Apps kommen oft als Daten statt als
                // Datei-URL. `loadFileRepresentation` legt sie als Temp-Datei
                // ab – die muss noch im Completion-Handler kopiert werden.
                gruppe.enter()
                anhang.loadFileRepresentation(forTypeIdentifier: typ) { [weak self] url, _ in
                    defer { gruppe.leave() }
                    guard let self, let url, self.kopiere(url, nach: eingang) else { return }
                    zaehler.erhoehe()
                }
            }
        }

        gruppe.notify(queue: .main) { [weak self] in
            guard let self else { return }
            self.beende(context, oeffnen: zaehler.wert > 0)
        }
    }

    /// Kopiert eine Datei in einen frischen Unterordner des Eingangs.
    @discardableResult
    private func kopiere(_ quelle: URL, nach eingang: URL) -> Bool {
        let paket = eingang.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let name = quelle.lastPathComponent.isEmpty ? "Datei" : quelle.lastPathComponent
        let ziel = paket.appendingPathComponent(name)
        let zugriff = quelle.startAccessingSecurityScopedResource()
        defer { if zugriff { quelle.stopAccessingSecurityScopedResource() } }
        do {
            try fm.createDirectory(at: paket, withIntermediateDirectories: true)
            try fm.copyItem(at: quelle, to: ziel)
            return true
        } catch {
            try? fm.removeItem(at: paket)
            return false
        }
    }

    /// Schließt die Teilen-Anfrage und weckt bei Bedarf die Haupt-App, die den
    /// Eingang dann in die Ablage übernimmt.
    private func beende(_ context: NSExtensionContext, oeffnen: Bool = false) {
        let abschluss = {
            context.completeRequest(returningItems: [], completionHandler: nil)
        }
        guard oeffnen, let url = URL(string: "studysync://ablage") else {
            abschluss()
            return
        }
        context.open(url) { erfolg in
            if !erfolg {
                // Manche Hosts verweigern `open`; der direkte Weg über
                // NSWorkspace funktioniert auch aus der Sandbox.
                _ = NSWorkspace.shared.open(url)
            }
            DispatchQueue.main.async(execute: abschluss)
        }
    }

    // MARK: - Eingang

    private static var eingang: URL {
        // In der Sandbox ist `NSHomeDirectory()` bereits der Container
        // (`…/Containers/de.studysync.ablage-share/Data`).
        URL(fileURLWithPath: NSHomeDirectory(), isDirectory: true)
            .appendingPathComponent(eingangName, isDirectory: true)
    }

    private static func dateiURL(aus objekt: NSSecureCoding?) -> URL? {
        switch objekt {
        case let url as URL:
            return url
        case let url as NSURL:
            return url as URL
        case let daten as Data:
            return URL(dataRepresentation: daten, relativeTo: nil)
        default:
            return nil
        }
    }

    private static func dateiTyp(_ anhang: NSItemProvider) -> String? {
        for typ in [UTType.image.identifier, UTType.movie.identifier, UTType.data.identifier] {
            if anhang.hasItemConformingToTypeIdentifier(typ) {
                return typ
            }
        }
        return anhang.registeredTypeIdentifiers.first
    }
}

/// Kleiner threadsicherer Zähler für die parallel ladenden Anhänge.
private final class Zaehler {
    private let sperre = NSLock()
    private var anzahl = 0

    func erhoehe() {
        sperre.lock()
        anzahl += 1
        sperre.unlock()
    }

    var wert: Int {
        sperre.lock()
        defer { sperre.unlock() }
        return anzahl
    }
}
