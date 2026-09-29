import AppKit
import ServiceManagement
import SwiftUI
import UserNotifications

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, @preconcurrency UNUserNotificationCenterDelegate, NSWindowDelegate, NSMenuDelegate, NSPopoverDelegate {
    let model: AppModel

    private var statusItem: NSStatusItem?
    private let menue = NSMenu()
    private var infoAutoSync: NSMenuItem?
    private var infoLetzterSync: NSMenuItem?
    private var infoFaecher: NSMenuItem?
    private var infoFehler: NSMenuItem?
    private var updateMenuItem: NSMenuItem?
    private var syncAlleMenuItem: NSMenuItem?
    private var syncFaecherItem: NSMenuItem?
    private var syncFaecherSubMenu: NSMenu?
    private var hauptFenster: NSWindow?
    private var willkommenFenster: NSWindow?
    private var statistikFenster: NSWindow?
    private var syncTimer: Timer?
    private var syncFrames: [NSImage] = []
    private var syncFrameIndex = 0

    // Drop & Ask: Zustand, Popover und Auto-Schließ-Watchdog.
    private var dropFlow: DropFlowModel?
    private var dropPopover: NSPopover?
    private var dropWatchdog: Timer?
    private weak var dropOverlay: DropZielView?

    override init() {
        model = AppModel()
        super.init()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        Benachrichtigung.anfragen()
        Benachrichtigung.registriereKategorien()
        UNUserNotificationCenter.current().delegate = self
        baueHauptfenster()
        baueStatusItem()
        DispatchQueue.main.async { [weak self] in
            self?.konfiguriereHauptmenue()
        }
        NotificationCenter.default.addObserver(forName: .statistikFensterOeffnen, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in
                self?.zeigeStatistikFenster()
            }
        }
        NotificationCenter.default.addObserver(forName: .tutorialOeffnen, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in
                self?.zeigeWillkommensfenster()
            }
        }
        NotificationCenter.default.addObserver(forName: .syncStatusGeaendert, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in
                self?.aktualisiereStatus()
                self?.aktualisiereSyncAnimation()
            }
        }
        NotificationCenter.default.addObserver(forName: .configImportiert, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in
                self?.model.reloadAll()
            }
        }
        NotificationCenter.default.addObserver(forName: .dropAppOeffnen, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in
                self?.appOeffnen()
            }
        }
        NotificationCenter.default.addObserver(forName: .dropAndAskEinstellungGeaendert, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in
                self?.aktualisiereDropEinstellung()
            }
        }
        NotificationCenter.default.addObserver(forName: .updateStatusGeaendert, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in
                self?.aktualisiereStatus()
            }
        }
        NotificationCenter.default.addObserver(forName: .seitenleistenBreiteGeaendert, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in
                self?.wendeSeitenleistenBreiteAn()
            }
        }
        // Git-Prüfung beim Start: zeigt ggf. ein Update im Menüleisten-Menü an.
        AppUpdate.shared.pruefe()
        // Ergebnis eines abgeschlossenen/fehlgeschlagenen Selbstupdates melden.
        AppUpdate.shared.zeigeStatusBeimStart()
        if !AppEinstellungen.erststartErledigt {
            zeigeWillkommensfenster()
        }
        // Hintergrundstart (Login-Item): Fenster nach kurzer Zeit verstecken,
        // damit die App unsichtbar läuft. Ohne Fächer bleibt es offen (Erst-Start).
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 800_000_000)
            if !self.model.faecher.isEmpty {
                self.hauptFenster?.orderOut(nil)
            }
        }
    }

    // MARK: - Hauptfenster (von AppKit verwaltet, bleibt garantiert existent)

    private func baueHauptfenster() {
        let fenster = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 1000, height: 640),
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        fenster.title = "StudySync"
        fenster.center()
        fenster.isReleasedWhenClosed = false
        fenster.delegate = self
        fenster.titlebarAppearsTransparent = true
        fenster.titleVisibility = .hidden
        fenster.toolbar = NSToolbar(identifier: "HauptfensterToolbar")
        fenster.toolbarStyle = .unified
        let host = NSHostingController(rootView: FachListeView().environmentObject(model))
        fenster.contentViewController = host
        // NSHostingController schrumpft das Fenster auf die View-Größe →
        // explizite Fenstergröße setzen (damit die Fächerliste groß erscheint).
        fenster.setContentSize(NSSize(width: 1000, height: 640))
        fenster.setFrameAutosaveName("Hauptfenster")
        fenster.center()
        hauptFenster = fenster
        fenster.orderOut(nil)
    }

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        guard sender === hauptFenster else { return true }
        sender.orderOut(nil)
        NSApp.setActivationPolicy(.accessory)
        return false
    }

    /// Nur für das Willkommensfenster: einmal gezeigt → für immer weg.
    func windowWillClose(_ notification: Notification) {
        guard let fenster = notification.object as? NSWindow else { return }
        if fenster === willkommenFenster {
            AppEinstellungen.erststartErledigt = true
            willkommenFenster = nil
            NSApp.setActivationPolicy(.accessory)
        } else if fenster === statistikFenster {
            statistikFenster = nil
        }
    }

    @objc private func zeigeTutorial() {
        zeigeWillkommensfenster()
    }

    /// Öffnet die Einstellungen direkt auf „Anmeldungen“ – der Weg, den die
    /// Hinweiskarte im Hauptfenster und der Menüleisten-Eintrag nehmen.
    @objc private func zeigeAnmeldungen() {
        if !EinstellungenOeffnen.oeffnen(reiter: .anmeldungen) {
            NSAlert(error: NSError(domain: "de.studysync", code: 1, userInfo: [
                NSLocalizedDescriptionKey:
                    "Das Einstellungsfenster ließ sich nicht öffnen. "
                    + "Bitte über StudySync → Einstellungen… (⌘,) öffnen.",
            ])).runModal()
        }
    }

    /// Fügt die Menüpunkte „Einführung & Tutorial ansehen…“ und „Anmeldungen…“
    /// in das Haupt-App-Menü (StudySync) oben links ein.
    func konfiguriereHauptmenue() {
        guard let mainMenu = NSApp.mainMenu,
              let appMenuItem = mainMenu.items.first,
              let appSubmenu = appMenuItem.submenu else { return }

        if appSubmenu.items.contains(where: { $0.title.contains("Tutorial") || $0.title.contains("Einführung") }) {
            return
        }

        let tutorialItem = NSMenuItem(
            title: "Einführung & Tutorial ansehen…",
            action: #selector(zeigeTutorial),
            keyEquivalent: ""
        )
        tutorialItem.target = self

        let anmeldungItem = NSMenuItem(
            title: "Anmeldungen einrichten…",
            action: #selector(zeigeAnmeldungen),
            keyEquivalent: ""
        )
        anmeldungItem.target = self

        if appSubmenu.items.count > 1 {
            appSubmenu.insertItem(tutorialItem, at: 1)
            appSubmenu.insertItem(anmeldungItem, at: 2)
        } else {
            appSubmenu.addItem(tutorialItem)
            appSubmenu.addItem(anmeldungItem)
        }
    }

    /// Öffnet den interaktiven Willkommens- und Setup-Assistenten.
    private func zeigeWillkommensfenster() {
        if let willkommenFenster {
            NSApp.setActivationPolicy(.regular)
            willkommenFenster.makeKeyAndOrderFront(nil)
            NSRunningApplication.current.activate(options: [.activateAllWindows])
            NSApp.activate(ignoringOtherApps: true)
            return
        }
        let fenster = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 640, height: 550),
            styleMask: [.titled, .closable],
            backing: .buffered,
            defer: false
        )
        fenster.title = "Willkommen bei StudySync"
        fenster.center()
        fenster.isReleasedWhenClosed = false
        fenster.delegate = self
        let host = NSHostingController(rootView: WillkommenView(
            beiBestaetigung: { [weak self] in
                self?.willkommenFenster?.close()
                self?.appOeffnen()
            },
            beiErstesFachHinzufuegen: { [weak self] in
                self?.willkommenFenster?.close()
                self?.appOeffnen()
                NotificationCenter.default.post(name: .fachHinzufuegenOeffnen, object: nil)
            }
        ))
        fenster.contentViewController = host
        willkommenFenster = fenster
        NSApp.setActivationPolicy(.regular)
        fenster.makeKeyAndOrderFront(nil)
        NSRunningApplication.current.activate(options: [.activateAllWindows])
        NSApp.activate(ignoringOtherApps: true)
    }

    /// Statistik-Fenster aus den Einstellungen öffnen (einmalig, wiederverwendbar).
    private func zeigeStatistikFenster() {
        if let statistikFenster {
            statistikFenster.makeKeyAndOrderFront(nil)
            NSRunningApplication.current.activate(options: [.activateAllWindows])
            NSApp.activate(ignoringOtherApps: true)
            return
        }
        let fenster = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 440, height: 320),
            styleMask: [.titled, .closable],
            backing: .buffered,
            defer: false
        )
        fenster.title = "Statistik"
        fenster.center()
        fenster.isReleasedWhenClosed = false
        fenster.delegate = self
        let host = NSHostingController(rootView: StatistikView())
        fenster.contentViewController = host
        statistikFenster = fenster
        NSApp.setActivationPolicy(.regular)
        fenster.makeKeyAndOrderFront(nil)
        NSRunningApplication.current.activate(options: [.activateAllWindows])
        NSApp.activate(ignoringOtherApps: true)
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        appOeffnen()
        // Rückgabe von false verhindert, dass Cocoa/SwiftUI bei Reopen automatisch
        // die 'Settings'-Scene öffnet (da es keine WindowGroup gibt).
        return false
    }

    func applicationWillTerminate(_ notification: Notification) {
        // App-Status ruhig beenden; Erinnerungen bleiben bestehen.
    }

    /// „Immer im Hintergrund“-Schutz: Auch ⌘Q beendet die App NICHT mehr.
    /// Stattdessen wird nur das Fenster versteckt (+ Hinweis), die App läuft
    /// unter dem Menüleisten-Symbol weiter. Ein echtes Beenden ist damit nur
    /// noch per `killall StudySync` möglich (z. B. vor Update/Deinstall).
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        // Einzige Ausnahme: der Nutzer hat in den Einstellungen bewusst
        // „App beenden“ gewählt (mit Warnung). Dann wirklich beenden.
        if AppQuit.erlaubt {
            AppQuit.erlaubt = false
            return .terminateNow
        }
        // ⌘Q / sonstige Beenden-Aufrufe: Fenster nur verstecken, App läuft
        // unter dem Menüleisten-Symbol im Hintergrund weiter.
        NSApp.setActivationPolicy(.accessory)
        hauptFenster?.orderOut(nil)
        Benachrichtigung.senden(
            titel: "StudySync läuft weiter",
            body: "Die App bleibt im Hintergrund aktiv. Beenden geht in den Einstellungen ganz unten über „App beenden“."
        )
        return .terminateCancel
    }

    // MARK: - Menüleisten-Icon (NSStatusItem, auf macOS 26 zuverlässig)

    private func baueStatusItem() {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        if let button = item.button {
            let bild = NSImage(systemSymbolName: "tray.and.arrow.down.fill",
                               accessibilityDescription: "StudySync")
            bild?.isTemplate = true
            button.image = bild
            button.toolTip = "StudySync"

            // Drag & Ask: transparentes Drag-Ziel über dem Icon.
            let flow = DropFlowModel(engine: model.engine)
            dropFlow = flow
            let overlay = DropZielView(frame: button.bounds)
            overlay.autoresizingMask = [.width, .height]
            overlay.flow = flow
            overlay.beimEintreten = { [weak self, weak button] in
                guard let button else { return }
                self?.oeffneDropPopover(button: button)
            }
            dropOverlay = overlay
            button.addSubview(overlay)
        }

        infoAutoSync = NSMenuItem(title: model.autoSyncInfo, action: nil, keyEquivalent: "")
        infoLetzterSync = NSMenuItem(title: model.letzterSyncInfo, action: nil, keyEquivalent: "")
        infoFaecher = NSMenuItem(title: fachZeile, action: nil, keyEquivalent: "")
        infoFehler = NSMenuItem(title: "", action: nil, keyEquivalent: "")
        // Update-Eintrag (nur sichtbar, wenn origin/main neue Commits hat).
        updateMenuItem = NSMenuItem(title: "", action: #selector(fuehreUpdateAus), keyEquivalent: "")
        updateMenuItem?.target = self
        updateMenuItem?.isHidden = true
        menue.addItem(updateMenuItem ?? NSMenuItem())
        menue.addItem(infoFehler ?? NSMenuItem())
        menue.addItem(infoAutoSync ?? NSMenuItem())
        menue.addItem(infoLetzterSync ?? NSMenuItem())
        menue.addItem(infoFaecher ?? NSMenuItem())
        menue.addItem(.separator())

        let syncAlle = menueEintrag(#selector(alleFaecherSync), titel: "Alle Fächer jetzt synchronisieren", taste: "s")
        syncAlleMenuItem = syncAlle
        menue.addItem(syncAlle)

        let subItem = NSMenuItem(title: "Fach synchronisieren", action: nil, keyEquivalent: "")
        let subMenu = NSMenu()
        subItem.submenu = subMenu
        syncFaecherItem = subItem
        syncFaecherSubMenu = subMenu
        menue.addItem(subItem)

        menue.addItem(.separator())
        menue.addItem(menueEintrag(#selector(appOeffnen), titel: "App öffnen", taste: "o"))

        menue.delegate = self
        item.menu = menue
        statusItem = item
        aktualisiereStatus()
        aktualisiereDropEinstellung()
    }

    private func menueEintrag(_ sel: Selector, titel: String, taste: String) -> NSMenuItem {
        let eintrag = NSMenuItem(title: titel, action: sel, keyEquivalent: taste)
        eintrag.target = self
        return eintrag
    }

    // MARK: - Drop & Ask (Popover)

    /// Registriert/abmeldet das Drag-Ziel am Menüleisten-Icon, je nachdem ob
    /// die Funktion in den Einstellungen aktiv ist. Beim Ausschalten wird ein
    /// offenes Popover sofort geschlossen.
    private func aktualisiereDropEinstellung() {
        if AppEinstellungen.dropAndAskAktiv {
            dropOverlay?.registerForDraggedTypes([.fileURL])
        } else {
            dropOverlay?.unregisterDraggedTypes()
            schliesseDropPopover()
        }
    }

    /// Öffnet beim Eintreten eines Datei-Drags das Popover mit der Fachauswahl.
    private func oeffneDropPopover(button: NSView) {
        guard AppEinstellungen.dropAndAskAktiv,
              dropPopover == nil, let flow = dropFlow else { return }
        let popover = NSPopover()
        popover.behavior = .transient
        popover.animates = true
        popover.delegate = self // Teilt der App mit, wenn der Nutzer danebenklickt

        let host = NSHostingController(rootView: DropPopoverView(dropdown: flow).environmentObject(model))
        popover.contentViewController = host

        flow.schliessen = { [weak self] in
            self?.schliesseDropPopover()
        }
        popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
        dropPopover = popover
        starteWatchdog()
    }

    private func schliesseDropPopover() {
        dropPopover?.close()
        dropPopover = nil
        beendeWatchdog()
        dropFlow?.reset()
    }

    /// Wird von macOS aufgerufen, wenn das Popover geschlossen wird – auch
    /// durch einen Klick daneben (behavior = .transient). So merkt sich die
    /// App das Schließen und lässt beim nächsten Drag wieder öffnen.
    func popoverDidClose(_ notification: Notification) {
        guard let pop = notification.object as? NSPopover, pop === dropPopover else { return }
        dropPopover = nil
        beendeWatchdog()
        dropFlow?.reset()
    }

    /// Schließt das Popover automatisch, wenn ein angefangener Datei-Drag
    /// nicht (mehr) über Icon schwebt und der Nutzer auf dem Schreibtisch
    /// abgebrochen hat – aber nur in der Fachauswahl (Zustand B–D laufen
    /// selbst ab). Großzügig bemessen, damit kurzes Verharren über einer
    /// Kachel das Popover nicht schließt.
    private func starteWatchdog() {
        beendeWatchdog()
        let timer = Timer(timeInterval: 0.5, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, let popover = self.dropPopover, let flow = self.dropFlow else { return }
                if popover.isShown && flow.zeigtFachAuswahl && Date().timeIntervalSince(flow.dropAktivitaet) > 4.0 {
                    self.schliesseDropPopover()
                }
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        dropWatchdog = timer
    }

    private func beendeWatchdog() {
        dropWatchdog?.invalidate()
        dropWatchdog = nil
    }

    private var fachZeile: String {
        "\(model.faecher.count) Fach/Fächer konfiguriert"
    }

    func menuWillOpen(_ menu: NSMenu) {
        infoAutoSync?.title = model.autoSyncInfo
        infoLetzterSync?.title = model.letzterSyncInfo
        infoFaecher?.title = fachZeile
        AppUpdate.shared.pruefe()
        aktualisiereStatus()
        aktualisiereSyncMenue()
    }

    /// Icon + Fehler-/Update-Eintrag an den letzten Status anpassen. Wird beim
    /// Menü-Öffnen und über die Notifications (`.syncStatusGeaendert`,
    /// `.updateStatusGeaendert`) aufgerufen.
    private func aktualisiereStatus() {
        aktualisiereIcon()
        aktualisiereFehlerMenue()
        aktualisiereUpdateMenue()
        aktualisiereSyncMenue()
    }

    private func aktualisiereIcon() {
        guard let button = statusItem?.button else { return }
        // Bei laufendem Sync übernimmt die Rotation-Animation das Icon;
        // Fehler-/Update-Status wird nach Sync-Ende wieder angezeigt.
        if model.syncRunning {
            return
        }
        if AppSyncFehler.vorhanden,
           let rot = NSImage(systemSymbolName: "xmark.circle.fill",
                             accessibilityDescription: "Sync-Fehler")?
               .withSymbolConfiguration(NSImage.SymbolConfiguration(paletteColors: [.systemRed])) {
            button.image = rot
            button.image?.isTemplate = false
            button.toolTip = AppSyncFehler.meldung
        } else if AppUpdate.shared.verfuegbar,
                  let meldung = AppUpdate.shared.meldung,
                  let gruen = NSImage(systemSymbolName: "tray.and.arrow.down.fill",
                                      accessibilityDescription: "Update verfügbar")?
                      .withSymbolConfiguration(NSImage.SymbolConfiguration(paletteColors: [.systemGreen])) {
            // Git-Meldung direkt im Menüleisten-Icon (Tooltip) anzeigen.
            button.image = gruen
            button.image?.isTemplate = false
            button.toolTip = "Update verfügbar: \(meldung)"
        } else {
            let bild = NSImage(systemSymbolName: "tray.and.arrow.down.fill",
                               accessibilityDescription: "StudySync")
            bild?.isTemplate = true
            button.image = bild
            button.toolTip = "StudySync"
        }
    }

    /// Animiert das Menüleisten-Icon, solange ein Sync läuft: Die Frames eines
    /// rotierenden Refresh-Symbols werden im Takt gewechselt. Beendet sich der
    /// Sync, wird der Grundzustand (Fehler/Update/normal) wiederhergestellt.
    private func aktualisiereSyncAnimation() {
        if model.syncRunning {
            guard syncTimer == nil else { return }
            syncFrames = Self.syncBilder()
            syncFrameIndex = 0
            let timer = Timer(timeInterval: 1.0 / 12.0, repeats: true) { [weak self] _ in
                Task { @MainActor in
                    self?.naechsterSyncFrame()
                }
            }
            RunLoop.main.add(timer, forMode: .common)
            syncTimer = timer
            statusItem?.button?.toolTip = "StudySync – Sync läuft"
        } else {
            guard syncTimer != nil else { return }
            syncTimer?.invalidate()
            syncTimer = nil
            syncFrames = []
            statusItem?.button?.toolTip = "StudySync"
            aktualisiereIcon()
        }
    }

    private func naechsterSyncFrame() {
        guard let button = statusItem?.button, !syncFrames.isEmpty else { return }
        button.image = syncFrames[syncFrameIndex % syncFrames.count]
        syncFrameIndex += 1
    }

    /// Vorgefertigte Rotations-Frames des klassischen Refresh-SF-Symbols
    /// (arrow.triangle.2.circlepath) – kontinuierliche 360°-Drehung, damit der
    /// klassische „Läuft gerade“-Spinner sichtbar ist (zwei Pfeile in der Runde).
    private static func syncBilder() -> [NSImage] {
        guard let symbol = NSImage(systemSymbolName: "arrow.triangle.2.circlepath",
                                   accessibilityDescription: "Sync läuft") else { return [] }
        let winkel: [CGFloat] = stride(from: 0, to: 360, by: 30).map { CGFloat($0) }
        return winkel.map { w in
            let bild = NSImage(size: NSSize(width: 18, height: 18))
            bild.lockFocus()
            defer { bild.unlockFocus() }
            let kontext = NSGraphicsContext.current?.cgContext
            kontext?.saveGState()
            kontext?.translateBy(x: 9, y: 9)
            kontext?.rotate(by: w * .pi / 180)
            kontext?.translateBy(x: -9, y: -9)
            symbol.draw(in: NSRect(x: 1.5, y: 1.5, width: 15, height: 15))
            kontext?.restoreGState()
            bild.isTemplate = true
            return bild
        }
    }

    /// Zeigt die letzte Fehlermeldung (rot) als ersten Menüpunkt, solange der
    /// letzte Sync fehlschlug; sonst versteckt.
    private func aktualisiereFehlerMenue() {
        guard let infoFehler else { return }
        if let meldung = AppSyncFehler.meldung {
            infoFehler.isHidden = false
            let text = "⚠ Sync-Fehler: \(meldung)"
            let attr = NSMutableAttributedString(string: text)
            attr.addAttribute(.foregroundColor, value: NSColor.systemRed,
                              range: NSRange(location: 0, length: text.count))
            infoFehler.attributedTitle = attr
        } else {
            infoFehler.isHidden = true
        }
    }

    /// „Neues Feld“ im Menü – nur sichtbar, wenn ein App-Update vorliegt.
    /// Zeigt die Git-Meldung und startet auf Klick Update + Neustart.
    private func aktualisiereUpdateMenue() {
        guard let updateMenuItem else { return }
        let appUpdate = AppUpdate.shared
        guard appUpdate.verfuegbar, let meldung = appUpdate.meldung, !meldung.isEmpty else {
            updateMenuItem.isHidden = true
            return
        }
        updateMenuItem.isHidden = false
        let commits = appUpdate.anzahlNeueCommits
        let text = "Update verfügbar: „\(meldung)“ (\(commits) \(commits == 1 ? "Commit" : "Commits"))"
        let attr = NSMutableAttributedString(string: text)
        attr.addAttribute(.foregroundColor, value: NSColor.systemGreen, range: NSRange(location: 0, length: text.count))
        updateMenuItem.attributedTitle = attr
    }

    private func aktualisiereSyncMenue() {
        let syncLaeuft = model.syncRunning
        let keineFaecher = model.faecher.isEmpty
        syncAlleMenuItem?.isEnabled = !syncLaeuft && !keineFaecher
        syncAlleMenuItem?.title = syncLaeuft ? "Sync läuft gerade …" : "Alle Fächer jetzt synchronisieren"

        guard let subMenu = syncFaecherSubMenu, let subItem = syncFaecherItem else { return }
        subMenu.removeAllItems()
        if keineFaecher {
            subItem.isHidden = true
        } else {
            subItem.isHidden = false
            for fach in model.faecher.sorted(by: { $0.name < $1.name }) {
                let item = NSMenuItem(title: fach.name, action: #selector(einzelFachSync(_:)), keyEquivalent: "")
                item.target = self
                item.representedObject = fach.id
                item.isEnabled = !syncLaeuft
                subMenu.addItem(item)
            }
        }
    }

    // MARK: - Menü-Aktionen

    @objc private func alleFaecherSync() {
        model.syncAlle()
    }

    @objc private func einzelFachSync(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? Int else { return }
        model.syncFach(id: id)
    }

    @objc private func appOeffnen() {
        NSApp.setActivationPolicy(.regular)
        konfiguriereHauptmenue()
        wendeSeitenleistenBreiteAn()
        hauptFenster?.makeKeyAndOrderFront(nil)
        NSRunningApplication.current.activate(options: [.activateAllWindows])
        NSApp.activate(ignoringOtherApps: true)
    }

    /// Erzwingt die eingestellte Seitenleisten-Breite an der NSSplitView des
    /// Hauptfensters. SwiftUI legt `ideal` nur beim Erstaufbau an – nach einer
    /// manuell gezogenen Trennlinie bzw. Fenster-Wiederherstellung merkt es sich
    /// den alten Wert. Deshalb die Breite hier direkt setzen.
    private func wendeSeitenleistenBreiteAn() {
        guard let fenster = hauptFenster, let content = fenster.contentView else { return }
        let ziel = AppEinstellungen.seitenleistenBreite
        var stapel = [content]
        while let view = stapel.popLast() {
            if let teiler = view as? NSSplitView, teiler.subviews.count >= 2 {
                let maxWert = max(160, teiler.bounds.width - 200)
                let breite = min(max(ziel, 160), maxWert)
                teiler.setPosition(breite, ofDividerAt: 0)
                // Nach dem Layout-Pass erneut anwenden, damit SwiftUI die Position
                // nicht beim ersten Re-Layout des Split-Views wieder zurücksetzt.
                DispatchQueue.main.async {
                    teiler.setPosition(breite, ofDividerAt: 0)
                }
                return
            }
            stapel.append(contentsOf: view.subviews.reversed())
        }
    }

    /// Klick auf „Update verfügbar …“: Bestätigen, dann Pull + Build + Neustart.
    @objc private func fuehreUpdateAus() {
        // Sync-Guard: Ein laufender Sync würde durch pkill mitten im Download
        // abgebrochen – den Nutzer ausdrücklich warnen, bevor es passiert.
        if model.syncRunning {
            let sync = NSAlert()
            sync.messageText = "Update während laufendem Sync?"
            sync.informativeText = "Es läuft gerade ein Sync (Fächer werden heruntergeladen). Ein Update jetzt würde ihn abbrechen. Bitte warte, bis er fertig ist – oder führe das Update trotzdem aus."
            sync.addButton(withTitle: "Abbrechen")
            sync.addButton(withTitle: "Trotzdem aktualisieren")
            if sync.runModal() != .alertSecondButtonReturn { return }
        }
        let alert = NSAlert()
        alert.messageText = "App-Update installieren?"
        alert.informativeText = "Die App zieht die neuesten Commits aus dem Git-Repository, baut sich neu und startet sich danach selbst neu. Schlägt der Build fehl, wird automatisch auf den vorherigen Stand zurückgesetzt. Offene Änderungen in den Einstellungen gehen dabei verloren."
        alert.addButton(withTitle: "Jetzt aktualisieren")
        alert.addButton(withTitle: "Abbrechen")
        if alert.runModal() == .alertFirstButtonReturn {
            // „Update läuft“ ist bewusst nicht abschaltbar – der Nutzer soll immer
            // sehen, dass die App im Hintergrund aktualisiert wird.
            Benachrichtigung.senden(
                titel: "Update läuft",
                body: "StudySync wird aktualisiert und neu gestartet …"
            )
            AppUpdate.shared.ladeHerunterUndStarteNeu()
        }
    }

    // MARK: - Benachrichtigungen

    func userNotificationCenter(_ center: UNUserNotificationCenter,
                                didReceive response: UNNotificationResponse,
                                withCompletionHandler completionHandler: @escaping () -> Void) {
        // Nutzer hat die Benachrichtigung weggeklickt → nicht mehr wiederholen.
        // (Wird nur mit den Kategorie-Optionen [.customDismissAction] ausgelöst,
        // auf macOS gibt es dafür keine eigene Delegate-Methode.)
        if response.actionIdentifier == UNNotificationDismissActionIdentifier {
            Benachrichtigung.notifikationAbgeschlossen(response.notification.request.identifier)
            completionHandler()
            return
        }
        // „Vorschau“ ist nur Anschauen: Die Benachrichtigung bleibt als offen
        // erhalten (sie wird still wieder zugestellt), damit der Nutzer danach
        // noch über Hinzufügen/Bearbeiten/Löschen entscheiden kann.
        if response.actionIdentifier != "VORSCHAU" {
            Benachrichtigung.notifikationAbgeschlossen(response.notification.request.identifier)
        }
        Benachrichtigung.actionHandler?(response)
        completionHandler()
    }

    func userNotificationCenter(_ center: UNUserNotificationCenter,
                                willPresent notification: UNNotification,
                                withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void) {
        // Auch im Vordergrund anzeigen, damit die "bleibt bis abgeschlossen"-Logik greift.
        completionHandler([.banner, .sound])
    }
}

@main
struct StudySyncApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate

    init() {
        // CLI-Schalter für die Deinstallation: uninstall.sh ruft den App-Binary
        // vor dem Löschen mit diesem Flag auf, damit das SMAppService-Login-Item
        // deregistriert wird (sonst bliebe ein verwaister Anmeldeobjekt-Eintrag).
        if CommandLine.arguments.contains("--login-item-unregister") {
            if #available(macOS 13.0, *) {
                try? SMAppService.mainApp.unregister()
            }
            exit(0)
        }
    }

    var body: some Scene {
        Settings {
            EinstellungenView()
        }
        .commands {
            CommandGroup(after: .appInfo) {
                Button("Einführung & Tutorial ansehen…") {
                    NotificationCenter.default.post(name: .tutorialOeffnen, object: nil)
                }
            }
        }
    }
}
