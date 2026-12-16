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
    private let escapeHotkey = DynamicIslandEscapeHotkey()
    private let auswahl = DynamicIslandAuswahl(fallback: "ablage")
    private let kopfHoehe: CGFloat = 40

    private var plugins: [any DynamicIslandPlugin] = []
    private var auswahlBeobachter: AnyCancellable?
    private var escapeMonitor: Any?
    /// Verhindert, dass derselbe Escape einmal lokal und einmal über den
    /// globalen Carbon-Kurzbefehl verarbeitet wird.
    private var letzteEscapeBehandlung = Date.distantPast
    private var istOffen = false

    /// Ambienter Sync-Ring an der Notch. Er lebt außerhalb des Inselfensters,
    /// damit er auch bei geschlossener Insel sichtbar bleibt und umgekehrt die
    /// geöffnete Insel nicht doppelt beschriftet.
    private let syncInfo = DynamicIslandSyncInfo()
    private var syncBeobachter: AnyCancellable?
    private var syncLaufBeobachter: AnyCancellable?
    private var fortschrittBeobachter: AnyCancellable?
    private var syncPanel: NSPanel?
    private var syncSichtbar = false
    private var syncNotchBreite: CGFloat = -1
    private var syncHoehe: CGFloat = -1
    private let syncErweiterung: CGFloat = 56
    private let syncTooltipHoehe: CGFloat = 34
    private var syncHoverTimer: Timer?
    private var syncHoverRect: NSRect?

    /// Ambienter Hinweis auf laufende Browser-Downloads – gleiche Form wie der
    /// Sync-Ring, eigener Beobachter in `~/Downloads`.
    private let downloadInfo = DynamicIslandDownloadInfo()
    private let downloadBeobachter = DynamicIslandDownloadBeobachter()
    private var downloadPanel: NSPanel?
    private var downloadSichtbar = false
    private var downloadNotchBreite: CGFloat = -1
    private var downloadHoehe: CGFloat = -1
    private var downloadHoverTimer: Timer?
    private var downloadHoverRect: NSRect?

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
            download: downloadInfo,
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

        syncBeobachter = Publishers.CombineLatest3(
            model.$syncZustand,
            model.$syncDateiMeldung,
            model.$syncingFachId
        )
            .sink { [weak self] zustand, meldung, fachId in
                Task { @MainActor in
                    self?.aktualisiereSyncAnzeige(zustand: zustand,
                                                  meldung: meldung,
                                                  fachId: fachId)
                }
            }

        // Endet ein Sync ohne Dateimeldung, darf ein laufender Download den
        // Platz an der Notch wieder übernehmen.
        syncLaufBeobachter = model.$syncRunning
            .sink { [weak self] _ in
                Task { @MainActor in
                    self?.aktualisiereDownloadAnzeige()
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

        downloadBeobachter.beiAenderung = { [weak self] stand in
            Task { @MainActor in self?.downloadStandGeaendert(stand) }
        }
        downloadBeobachter.start()

        hotkey.aktion = { [weak self] in self?.umschalten() }
        escapeHotkey.aktion = { [weak self] in self?.behandleEscape() }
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
        aktualisiereSyncAnzeige(zustand: model.syncZustand,
                                meldung: model.syncDateiMeldung,
                                fachId: model.syncingFachId)
        aktualisiereDownloadAnzeige()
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
            download: downloadInfo,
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

    /// Das kleine Download-Fenster an der Notch – aus demselben Grund.
    var downloadFenster: NSWindow? { downloadPanel }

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
        versteckeDownloadAnzeige()
        installiereEscape()
        // Escape muss die Insel auch dann schließen, wenn der Nutzer danach
        // in eine andere App geklickt hat und die Insel nicht mehr den Fokus
        // hat.
        escapeHotkey.registriere()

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
        escapeHotkey.abmelde()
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
                // Läuft der Sync noch oder steht ein Fehler bzw. eine kurze
                // Dateimeldung an, übernimmt wieder die Sync-Anzeige an der
                // Notch; sonst kehrt der Download-Hinweis zurück.
                self.aktualisiereSyncAnzeige(zustand: self.model.syncZustand,
                                             meldung: self.model.syncDateiMeldung,
                                             fachId: self.model.syncingFachId)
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
        if downloadSichtbar { zeigeDownloadAnzeige() }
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

    /// Setzt Zustand und Fachname und blendet die Notch-Erweiterung passend
    /// ein oder aus. Eine kurze Dateimeldung nach erfolgreichem Sync geht den
    /// übrigen Zuständen vor. Bei geöffneter Insel genügt die Anzeige in deren
    /// Kopfzeile.
    private func aktualisiereSyncAnzeige(zustand: SyncZustand,
                                         meldung: SyncDateiMeldung?,
                                         fachId: Int?) {
        if let meldung, !meldung.istLeer {
            syncInfo.titel = meldung.fachName
            syncInfo.zustand = .dateien(meldung)
        } else {
            switch zustand {
            case .bereit:
                syncInfo.zustand = nil
            case .laeuft:
                syncInfo.zustand = .laeuft
            case .wartet:
                syncInfo.zustand = .wartet
            case .fehlgeschlagen(let fachName, let grund, let hinweis):
                syncInfo.titel = fachName
                syncInfo.zustand = .fehlgeschlagen(grund: grund, hinweis: hinweis)
            }
            if case .fehlgeschlagen = zustand {
                // Der Fachname steckt bereits im Fehlerzustand.
            } else if let fachId, let fach = model.faecher.first(where: { $0.id == fachId }) {
                syncInfo.titel = fach.name
            } else {
                syncInfo.titel = "Alle Fächer"
            }
        }

        guard DynamicIslandEinstellungen.aktiv else {
            versteckeSyncAnzeige()
            return
        }

        if syncInfo.zustand != nil, !istOffen {
            zeigeSyncAnzeige()
        } else {
            versteckeSyncAnzeige()
        }
        // Die Sync-Anzeige hat Vorrang; danach übernimmt wieder der Download.
        aktualisiereDownloadAnzeige()
    }

    private func zeigeSyncAnzeige() {
        guard DynamicIslandEinstellungen.aktiv else {
            versteckeSyncAnzeige()
            return
        }
        guard let bildschirm = zielBildschirm else { return }
        versteckeDownloadAnzeige()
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

    // MARK: - Download-Anzeige

    private func downloadStandGeaendert(_ stand: DynamicIslandDownloadStand?) {
        if let stand {
            downloadInfo.laeuft = true
            downloadInfo.titel = stand.titel
            downloadInfo.groesseText = stand.groesseText
            downloadInfo.fortschritt = stand.anteil
        } else {
            downloadInfo.laeuft = false
            downloadInfo.fortschritt = nil
            downloadInfo.zeigtNamen = false
        }
        aktualisiereDownloadAnzeige()
    }

    /// Zeigt den Download-Hinweis nur, wenn die Insel zu ist, kein Sync läuft
    /// und die Anzeige in den Einstellungen aktiv ist.
    private func aktualisiereDownloadAnzeige() {
        guard DynamicIslandEinstellungen.aktiv,
              DynamicIslandEinstellungen.downloadAnzeigeAktiv,
              downloadInfo.laeuft,
              !istOffen,
              !model.syncRunning,
              syncInfo.zustand == nil else {
            versteckeDownloadAnzeige()
            return
        }
        zeigeDownloadAnzeige()
    }

    private func zeigeDownloadAnzeige() {
        guard DynamicIslandEinstellungen.aktiv,
              DynamicIslandEinstellungen.downloadAnzeigeAktiv,
              !model.syncRunning,
              syncInfo.zustand == nil else {
            versteckeDownloadAnzeige()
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
            versteckeDownloadAnzeige()
            return
        }
        let fluegelHoehe = notchHoehe + 4
        let fluegelBreite = notchBreite + 2 * syncErweiterung

        let panel = downloadPanel ?? baueDownloadPanel()
        if abs(downloadNotchBreite - notchBreite) > 0.5 || abs(downloadHoehe - fluegelHoehe) > 0.5 {
            panel.contentView = NSHostingView(rootView: DynamicIslandDownloadAnzeige(
                info: downloadInfo,
                notchBreite: notchBreite,
                erweiterung: syncErweiterung,
                hoehe: fluegelHoehe,
                tooltipHoehe: syncTooltipHoehe
            ))
            downloadNotchBreite = notchBreite
            downloadHoehe = fluegelHoehe
        }

        panel.setFrame(rahmen, display: true)
        let mitteX = rahmen.midX + fluegelBreite / 2 - syncErweiterung / 2
        let mitteY = rahmen.maxY - fluegelHoehe / 2
        downloadHoverRect = NSRect(x: mitteX - 15, y: mitteY - 15, width: 30, height: 30)
        starteDownloadHover()

        if !downloadSichtbar {
            downloadSichtbar = true
            panel.alphaValue = 0
            panel.orderFrontRegardless()
            NSAnimationContext.runAnimationGroup { kontext in
                kontext.duration = 0.16
                kontext.timingFunction = CAMediaTimingFunction(name: .easeOut)
                panel.animator().alphaValue = 1
            }
        }
    }

    private func versteckeDownloadAnzeige() {
        guard downloadSichtbar, let panel = downloadPanel else { return }
        downloadSichtbar = false
        stoppeDownloadHover()
        panel.orderOut(nil)
    }

    private func starteDownloadHover() {
        guard downloadHoverTimer == nil else { return }
        let timer = Timer(timeInterval: 0.08, repeats: true) { [weak self] _ in
            Task { @MainActor in
                self?.pruefeDownloadHover()
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        downloadHoverTimer = timer
    }

    private func stoppeDownloadHover() {
        downloadHoverTimer?.invalidate()
        downloadHoverTimer = nil
        downloadHoverRect = nil
        if downloadInfo.zeigtNamen {
            downloadInfo.zeigtNamen = false
        }
    }

    private func pruefeDownloadHover() {
        guard downloadSichtbar, let downloadHoverRect else { return }
        let innen = downloadHoverRect.contains(NSEvent.mouseLocation)
        if downloadInfo.zeigtNamen != innen {
            downloadInfo.zeigtNamen = innen
        }
    }

    private func baueDownloadPanel() -> NSPanel {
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
        downloadPanel = panel
        return panel
    }

    // MARK: - Escape

    private func installiereEscape() {
        guard escapeMonitor == nil else { return }
        escapeMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self, event.window === self.panel else { return event }
            if event.keyCode == 53 {
                self.behandleEscape()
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

    /// Esc löst zuerst die Texteingabe, dann den Einlagern-Dialog und erst
    /// zuletzt die Insel selbst. Wird sowohl vom lokalen Monitor (fokussierte
    /// Insel) als auch vom globalen Carbon-Kurzbefehl (Fokus in anderer App)
    /// aufgerufen.
    private func behandleEscape() {
        guard istOffen else { return }
        let jetzt = Date()
        guard jetzt.timeIntervalSince(letzteEscapeBehandlung) > 0.12 else { return }
        letzteEscapeBehandlung = jetzt
        if istTexteingabeAktiv {
            fokusZuruecksetzen()
        } else if einlagerung.zeigtFlow {
            einlagerung.abbrechen()
        } else {
            schliesse()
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
