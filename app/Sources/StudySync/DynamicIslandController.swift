import AppKit
import Combine
import QuartzCore
import SwiftUI

/// Fenster der dynamischen Insel.
///
/// Randlos, ohne Titelleiste, über der Menüleiste, auf allen Spaces sichtbar.
/// `canBecomeKey` ist trotz `.nonactivatingPanel` true: Suchfeld, Drop-Ziele
/// und Escape brauchen Tastaturfokus, ohne dass die App dafür nach vorn
/// geholt wird – sonst würde jeder Aufruf von ⌥D die aktive App wechseln.
final class DynamicIslandPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    /// Beim Key-Werden soll kein Textfeld den Fokus erben. Die Dateien-Suche
    /// würde sonst die Ziffern 1–9 schlucken, statt den Plugin-Wechsel
    /// auszulösen. `becomeKey` ist der früheste Punkt, an dem das Fenster
    /// den Fokus verteilt – danach noch einmal im nächsten Runloop, weil
    /// AppKit den ersten Key-View gern nachträglich einsetzt.
    override func becomeKey() {
        super.becomeKey()
        makeFirstResponder(nil)
        DispatchQueue.main.async { [weak self] in
            self?.makeFirstResponder(nil)
        }
    }
}

/// Steuert Sichtbarkeit, Position und Lebenszyklus der Insel.
///
/// Die Insel wird einmal gebaut und dann nur ein- und ausgeblendet. Ein neues
/// Fenster pro ⌥D würde den Datei-Index und die Ablage jedes Mal neu laden.
@MainActor
final class DynamicIslandController: NSObject {
    let panel: DynamicIslandPanel

    private let model: AppModel
    private let geometrie = DynamicIslandGeometrie()
    private let ablage = AblageStore()
    private let index = DateienIndexStore()
    /// Einlagern von Dateien im Dateien-Plugin. Der Zustand lebt im Controller,
    /// damit ein Schließen der Insel den Vorgang sauber beenden kann.
    private let einlagerung: DropFlowModel
    private let hotkey = DynamicIslandHotkey()
    private let auswahl = DynamicIslandAuswahl(fallback: "ablage")
    private let kopfHoehe: CGFloat = 40

    private var plugins: [any DynamicIslandPlugin] = []
    private var auswahlBeobachter: AnyCancellable?
    private var escapeMonitor: Any?
    private var istOffen = false

    /// Ambienter Sync-Ring an der Notch. Er lebt außerhalb des Inselfensters,
    /// damit er auch bei geschlossener Insel sichtbar bleibt und umgekehrt die
    /// geöffnete Insel nicht doppelt beschriftet.
    private let syncInfo = DynamicIslandSyncInfo()
    private var syncBeobachter: AnyCancellable?
    private var fortschrittBeobachter: AnyCancellable?
    private var syncPanel: NSPanel?
    private var syncSichtbar = false
    private var syncNotchBreite: CGFloat = -1
    private var syncHoehe: CGFloat = -1
    private let syncErweiterung: CGFloat = 56
    private let syncTooltipHoehe: CGFloat = 34
    private var syncHoverTimer: Timer?
    private var syncHoverRect: NSRect?

    init(model: AppModel) {
        self.model = model
        einlagerung = DropFlowModel(engine: model.engine)
        panel = DynamicIslandPanel(
            contentRect: .zero,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        super.init()

        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.level = .statusBar
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.isMovable = false
        panel.animationBehavior = .none

        let plugins: [any DynamicIslandPlugin] = passendePlugins()
        self.plugins = plugins
        if !plugins.contains(where: { $0.id == auswahl.aktivesPlugin }),
           let erstes = plugins.first {
            auswahl.aktivesPlugin = erstes.id
        }
        let view = DynamicIslandView(
            plugins: plugins,
            geometrie: geometrie,
            auswahl: auswahl,
            sync: syncInfo,
            schliessen: { [weak self] in self?.schliesse() }
        )
        panel.contentView = NSHostingView(rootView: view)

        // Wechselt das Plugin, wächst oder schrumpft das Fenster mit. Die
        // Auswahl liegt außerhalb der View, damit der Controller sie sieht.
        auswahlBeobachter = auswahl.$aktivesPlugin
            .dropFirst()
            .sink { [weak self] id in
                Task { @MainActor in
                    guard let self else { return }
                    // Ein angefangenes Einlagern gehört zum Dateien-Plugin;
                    // beim Wechsel wäre die Karte über einem fremden Inhalt.
                    if id != "dateien" { self.einlagerung.reset() }
                    // Versteckte Plugins behalten sonst ihren Tastaturfokus:
                    // Nach einem Klick in die Dateien-Suche würde jedes
                    // weitere Zeichen dort landen – auch Ziffern, die
                    // längst wieder das Plugin wechseln sollen.
                    if self.istOffen { self.fokusZuruecksetzen() }
                    self.passeGroesseAn()
                }
            }

        syncBeobachter = model.$syncRunning
            .combineLatest(model.$syncingFachId)
            .sink { [weak self] laeuft, fachId in
                Task { @MainActor in
                    self?.aktualisiereSyncAnzeige(laeuft: laeuft, fachId: fachId)
                }
            }

        // Die Schätzung kommt zeilenweise aus dem Modell; der Ring übernimmt
        // nur den Anteil. Ohne Schätzung (erster Sync eines Fachs) bleibt der
        // Wert `nil` und der Ring dreht weiter.
        fortschrittBeobachter = model.$syncFortschritt
            .sink { [weak self] fortschritt in
                Task { @MainActor in
                    self?.syncInfo.fortschritt = fortschritt?.anteil
                    self?.syncInfo.restzeit = fortschritt.flatMap { $0.restzeitText() }
                }
            }

        hotkey.aktion = { [weak self] in self?.umschalten() }
        if DynamicIslandEinstellungen.aktiv {
            hotkey.registriere()
        }

        NotificationCenter.default.addObserver(
            forName: DynamicIslandEinstellungen.geaendert,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                self?.einstellungenGeaendert()
            }
        }

        NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                self?.aktualisierePosition()
            }
        }
    }

    /// Baut nur die in den Einstellungen freigegebenen Plugins. Der Katalog
    /// bleibt vollständig; die Auswahl wird beim Umschalten neu zusammengesetzt.
    private func passendePlugins() -> [any DynamicIslandPlugin] {
        var liste: [any DynamicIslandPlugin] = []
        if DynamicIslandEinstellungen.pluginAktiv("ablage") {
            liste.append(AblagePlugin(store: ablage))
        }
        if DynamicIslandEinstellungen.pluginAktiv("dateien") {
            liste.append(DateienPlugin(model: model, index: index,
                                       einlagerung: einlagerung))
        }
        return liste
    }

    /// Reagiert auf den Hauptschalter und die Plugin-Schalter.
    ///
    /// Aus: ⌥D wird freigegeben, die Insel schließt, der Sync-Ring verschwindet.
    /// Ein/aus eines Plugins baut die Leiste neu; war das aktive Plugin dabei,
    /// rückt das erste verbliebene nach.
    private func einstellungenGeaendert() {
        if DynamicIslandEinstellungen.aktiv {
            hotkey.registriere()
        } else {
            hotkey.abmelde()
            schliesse()
        }

        bauePluginsNeu()
        aktualisiereSyncAnzeige(laeuft: model.syncRunning, fachId: model.syncingFachId)
    }

    private func bauePluginsNeu() {
        let neue = passendePlugins()
        plugins = neue
        guard !neue.isEmpty else {
            schliesse()
            return
        }
        if !neue.contains(where: { $0.id == auswahl.aktivesPlugin }) {
            auswahl.aktivesPlugin = neue[0].id
        }

        panel.contentView = NSHostingView(rootView: DynamicIslandView(
            plugins: neue,
            geometrie: geometrie,
            auswahl: auswahl,
            sync: syncInfo,
            schliessen: { [weak self] in self?.schliesse() }
        ))
        if istOffen {
            passeGroesseAn()
        }
    }

    // MARK: - Sichtbarkeit

    func umschalten() {
        guard DynamicIslandEinstellungen.aktiv else { return }
        istOffen ? schliesse() : oeffne()
    }

    /// Das kleine Sync-Fenster an der Notch – für die Fenster-Aufräumroutine
    /// des App-Delegaten, die sonst fremde Fenster schließt.
    var syncFenster: NSWindow? { syncPanel }

    /// Datei(en) aus dem macOS-Teilen-Menü übernehmen und die Insel zeigen.
    ///
    /// Die Teilen-Erweiterung läuft sandboxed und kann die Ablage nicht selbst
    /// schreiben. Sie legt die Dateien in ihren Container und öffnet danach
    /// `studysync://ablage`; dieser Weg landet hier.
    func importiereGeteilteDateien() {
        guard DynamicIslandEinstellungen.aktiv,
              DynamicIslandEinstellungen.pluginAktiv("ablage") else { return }
        ablage.importiereGeteilteDateien()
        auswahl.aktivesPlugin = "ablage"
        oeffne()
    }

    func oeffne() {
        guard DynamicIslandEinstellungen.aktiv, !plugins.isEmpty else { return }
        guard !istOffen else { return }
        guard let bildschirm = zielBildschirm else { return }

        geometrie.notchHoehe = bildschirm.studySyncNotchHoehe
        geometrie.notchBreite = bildschirm.studySyncNotchBreite

        let ziel = frame(fuer: bildschirm)
        let start = ziel.offsetBy(dx: 0, dy: 24)
        panel.setFrame(start, display: false)
        panel.alphaValue = 0
        panel.makeKeyAndOrderFront(nil)
        // Der Fokus gehört beim Öffnen dem Fenster, nicht dem ersten
        // Textfeld eines Plugins. Sonst steht die Dateien-Suche sofort im
        // Eingabemodus und schluckt die Ziffern für den Plugin-Wechsel.
        fokusZuruecksetzen()
        istOffen = true
        versteckeSyncAnzeige()
        installiereEscape()

        NSAnimationContext.runAnimationGroup { kontext in
            kontext.duration = 0.24
            kontext.timingFunction = CAMediaTimingFunction(name: .easeOut)
            panel.animator().setFrame(ziel, display: true)
            panel.animator().alphaValue = 1
        }
    }

    func schliesse() {
        guard istOffen else { return }
        istOffen = false
        entferneEscape()
        einlagerung.reset()

        let ziel = panel.frame.offsetBy(dx: 0, dy: 16)
        NSAnimationContext.runAnimationGroup { kontext in
            kontext.duration = 0.18
            kontext.timingFunction = CAMediaTimingFunction(name: .easeIn)
            panel.animator().setFrame(ziel, display: true)
            panel.animator().alphaValue = 0
        } completionHandler: { [weak self] in
            Task { @MainActor in
                guard let self, !self.istOffen else { return }
                self.panel.orderOut(nil)
                self.panel.alphaValue = 1
                // Läuft der Sync noch, übernimmt wieder der Ring an der Notch.
                if self.model.syncRunning {
                    self.zeigeSyncAnzeige()
                }
            }
        }
    }

    private func aktualisierePosition() {
        if istOffen, let bildschirm = zielBildschirm {
            geometrie.notchHoehe = bildschirm.studySyncNotchHoehe
            geometrie.notchBreite = bildschirm.studySyncNotchBreite
            panel.setFrame(frame(fuer: bildschirm), display: true)
        }
        if syncSichtbar { zeigeSyncAnzeige() }
    }

    /// Nach einem Plugin-Wechsel die Fensterhöhe nachziehen. Die Oberkante
    /// bleibt stehen, nur die Unterkante wandert – sonst würde die Insel bei
    /// jedem Wechsel unter der Notch hervorspringen.
    private func passeGroesseAn() {
        guard istOffen, let bildschirm = zielBildschirm else { return }
        NSAnimationContext.runAnimationGroup { kontext in
            kontext.duration = 0.26
            kontext.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            panel.animator().setFrame(frame(fuer: bildschirm), display: true)
        }
    }

    // MARK: - Geometrie

    private var zielBildschirm: NSScreen? {
        let maus = NSEvent.mouseLocation
        return NSScreen.screens.first { NSMouseInRect(maus, $0.frame, false) } ?? NSScreen.main
    }

    /// Höhe des aktuell gewählten Plugin-Inhalts. Die Ablage ist bewusst
    /// flach; nur die Dateiliste braucht die große Fläche.
    private var inhaltsHoehe: CGFloat {
        plugins.first { $0.id == auswahl.aktivesPlugin }?.inhaltHoehe
            ?? plugins.first?.inhaltHoehe
            ?? 150
    }

    private var inhaltsBreite: CGFloat {
        plugins.first { $0.id == auswahl.aktivesPlugin }?.breite
            ?? plugins.first?.breite
            ?? 560
    }

    private func frame(fuer bildschirm: NSScreen) -> NSRect {
        // Immer um die Notch herum mittig, aber nie breiter als der Bildschirm
        // (mit etwas Luft zum Rand).
        let breite = min(inhaltsBreite, bildschirm.frame.width - 80)
        // Notch-Streifen + Kopfzeile + Plugin-Inhalt + unterer Rand.
        let hoehe = bildschirm.studySyncNotchHoehe + kopfHoehe + inhaltsHoehe + 10
        return NSRect(
            x: bildschirm.frame.midX - breite / 2,
            y: bildschirm.frame.maxY - hoehe,
            width: breite,
            height: hoehe
        )
    }

    // MARK: - Sync-Anzeige

    /// Setzt Ring und Fachname und blendet die Notch-Erweiterung passend ein
    /// oder aus. Bei geöffneter Insel genügt der Ring in deren Kopfzeile.
    private func aktualisiereSyncAnzeige(laeuft: Bool, fachId: Int?) {
        syncInfo.laeuft = laeuft
        if let fachId, let fach = model.faecher.first(where: { $0.id == fachId }) {
            syncInfo.titel = fach.name
        } else {
            syncInfo.titel = "Alle Fächer"
        }

        guard DynamicIslandEinstellungen.aktiv else {
            versteckeSyncAnzeige()
            return
        }

        if laeuft, !istOffen {
            zeigeSyncAnzeige()
        } else {
            versteckeSyncAnzeige()
        }
    }

    private func zeigeSyncAnzeige() {
        guard DynamicIslandEinstellungen.aktiv else {
            versteckeSyncAnzeige()
            return
        }
        guard let bildschirm = zielBildschirm else { return }
        let notchBreite = bildschirm.studySyncNotchBreite
        let notchHoehe = bildschirm.studySyncNotchHoehe
        guard let rahmen = DynamicIslandSyncGeometrie.rahmen(
            bildschirmRahmen: bildschirm.frame,
            notchBreite: notchBreite,
            notchHoehe: notchHoehe,
            erweiterung: syncErweiterung,
            tooltipHoehe: syncTooltipHoehe
        ) else {
            versteckeSyncAnzeige()
            return
        }
        let fluegelHoehe = notchHoehe + 4
        let fluegelBreite = notchBreite + 2 * syncErweiterung

        let panel = syncPanel ?? baueSyncPanel()
        // Andere Notch (z. B. anderes Display): Die View kennt die Breite beim
        // Bau; sie wird deshalb neu erzeugt, wenn sich die Maße ändern.
        if abs(syncNotchBreite - notchBreite) > 0.5 || abs(syncHoehe - fluegelHoehe) > 0.5 {
            panel.contentView = NSHostingView(rootView: DynamicIslandSyncAnzeige(
                info: syncInfo,
                notchBreite: notchBreite,
                erweiterung: syncErweiterung,
                hoehe: fluegelHoehe,
                tooltipHoehe: syncTooltipHoehe
            ))
            syncNotchBreite = notchBreite
            syncHoehe = fluegelHoehe
        }

        panel.setFrame(rahmen, display: true)
        // Rechte Flügelmitte = Ordner-Symbol. Der Hover wird über die globale
        // Mausposition geprüft, damit das Fenster klickdurchlässig bleiben kann
        // und keine Menüleisten-Klicks schluckt.
        let mitteX = rahmen.midX + fluegelBreite / 2 - syncErweiterung / 2
        let mitteY = rahmen.maxY - fluegelHoehe / 2
        syncHoverRect = NSRect(x: mitteX - 15, y: mitteY - 15, width: 30, height: 30)
        starteSyncHover()

        if !syncSichtbar {
            syncSichtbar = true
            panel.alphaValue = 0
            panel.orderFrontRegardless()
            NSAnimationContext.runAnimationGroup { kontext in
                kontext.duration = 0.16
                kontext.timingFunction = CAMediaTimingFunction(name: .easeOut)
                panel.animator().alphaValue = 1
            }
        }
    }

    private func versteckeSyncAnzeige() {
        guard syncSichtbar, let panel = syncPanel else { return }
        syncSichtbar = false
        stoppeSyncHover()
        panel.orderOut(nil)
    }

    private func starteSyncHover() {
        guard syncHoverTimer == nil else { return }
        let timer = Timer(timeInterval: 0.08, repeats: true) { [weak self] _ in
            Task { @MainActor in
                self?.pruefeSyncHover()
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        syncHoverTimer = timer
    }

    private func stoppeSyncHover() {
        syncHoverTimer?.invalidate()
        syncHoverTimer = nil
        syncHoverRect = nil
        if syncInfo.zeigtNamen {
            syncInfo.zeigtNamen = false
        }
    }

    /// Zeigt den Fachnamen nur, solange die Maus auf dem Ordner-Symbol steht.
    /// `NSEvent.mouseLocation` braucht keine Bedienungshilfen-Freigabe – anders
    /// als ein globaler Event-Monitor.
    private func pruefeSyncHover() {
        guard syncSichtbar, let syncHoverRect else { return }
        let innen = syncHoverRect.contains(NSEvent.mouseLocation)
        if syncInfo.zeigtNamen != innen {
            syncInfo.zeigtNamen = innen
            // Beim Aufklappen die Restzeit frisch rechnen – zwischen zwei
            // Engine-Zeilen kann die letzte Schätzung schon veraltet sein.
            if innen { syncInfo.restzeit = model.syncRestzeitText }
        }
    }

    private func baueSyncPanel() -> NSPanel {
        let panel = NSPanel(
            contentRect: .zero,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.level = .statusBar
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.isMovable = false
        panel.ignoresMouseEvents = true
        panel.animationBehavior = .none
        syncPanel = panel
        return panel
    }

    // MARK: - Escape

    private func installiereEscape() {
        guard escapeMonitor == nil else { return }
        escapeMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self, event.window === self.panel else { return event }
            if event.keyCode == 53 {
                // Esc löst zuerst die Texteingabe, dann den Einlagern-Dialog
                // und erst zuletzt die Insel selbst.
                if self.istTexteingabeAktiv {
                    self.fokusZuruecksetzen()
                } else if self.einlagerung.zeigtFlow {
                    self.einlagerung.abbrechen()
                } else {
                    self.schliesse()
                }
                return nil
            }
            // 1–9 wechseln das Plugin. In einem Textfeld (z. B. der Suche der
            // Dateien-Ansicht) haben Ziffern Vorrang und bleiben Text.
            guard !self.istTexteingabeAktiv,
                  event.modifierFlags.intersection([.command, .control, .option]).isEmpty,
                  let index = DynamicIslandTasten.pluginIndex(
                      fuer: event.charactersIgnoringModifiers,
                      anzahl: self.plugins.count
                  ) else { return event }
            self.waehlePlugin(index)
            return nil
        }
    }

    private var istTexteingabeAktiv: Bool {
        if panel.firstResponder is NSTextView { return true }
        if let feld = panel.firstResponder as? NSTextField, feld.isEditable { return true }
        return false
    }

    /// Nimmt dem Inhalt den Tastaturfokus. SwiftUI macht beim ersten Layout
    /// gern das Suchfeld zum First Responder; deshalb wird zusätzlich im
    /// nächsten Runloop-Durchlauf erneut zurückgesetzt.
    private func fokusZuruecksetzen() {
        panel.makeFirstResponder(nil)
        DispatchQueue.main.async { [weak self] in
            guard let self, self.istOffen else { return }
            self.panel.makeFirstResponder(nil)
        }
    }

    private func waehlePlugin(_ index: Int) {
        guard plugins.indices.contains(index) else { return }
        let id = plugins[index].id
        guard id != auswahl.aktivesPlugin else { return }
        auswahl.aktivesPlugin = id
    }

    private func entferneEscape() {
        if let escapeMonitor {
            NSEvent.removeMonitor(escapeMonitor)
            self.escapeMonitor = nil
        }
    }
}

extension NSScreen {
    /// Höhe der Notch bzw. der Menüleiste, die das Fenster freihalten muss.
    var studySyncNotchHoehe: CGFloat {
        safeAreaInsets.top
    }

    /// Breite der Notch aus den beiden Bereichen links und rechts daneben.
    /// `0`, wenn das Display keine Notch hat.
    var studySyncNotchBreite: CGFloat {
        guard let links = auxiliaryTopLeftArea, let rechts = auxiliaryTopRightArea else { return 0 }
        return max(0, rechts.minX - links.maxX)
    }
}

/// Zifferntasten 1–9 als Schnellwahl für die Plugins.
///
/// Bewusst als eigene, reine Funktion: So lässt sich die Zuordnung testen,
/// ohne ein echtes Tastatur-Ereignis zu erzeugen.
enum DynamicIslandTasten {
    static func pluginIndex(fuer zeichen: String?, anzahl: Int) -> Int? {
        guard let zeichen, zeichen.count == 1,
              let zahl = Int(zeichen),
              zahl >= 1, zahl <= anzahl else { return nil }
        return zahl - 1
    }
}
