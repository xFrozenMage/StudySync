import AppKit
import ServiceManagement
import SwiftUI
import UserNotifications

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, @preconcurrency UNUserNotificationCenterDelegate, NSWindowDelegate, NSMenuDelegate, NSPopoverDelegate {
    let model: AppModel

    private var statusItem: NSStatusItem?
    private let menue = NSMenu()
    /// URL-Aufruf aus dem Teilen-Menü, der eintraf, bevor die Insel existierte.
    private var geteilteDateienWarten = false
    private var infoAutoSync: NSMenuItem?
    private var infoLetzterSync: NSMenuItem?
    private var infoFaecher: NSMenuItem?
    private var infoFehler: NSMenuItem?
    private var updateMenuItem: NSMenuItem?
    private var syncAlleMenuItem: NSMenuItem?
    private let syncFaecherItem = NSMenuItem(title: "Fach synchronisieren", action: nil, keyEquivalent: "")
    private let letztesUebungsblattItem = NSMenuItem(title: "Letztes Übungsblatt", action: nil, keyEquivalent: "")
    private let letzteFolieItem = NSMenuItem(title: "Letzte Folie", action: nil, keyEquivalent: "")
    private var hauptFenster: NSWindow?
    private var willkommenFenster: NSWindow?
    private var statistikFenster: NSWindow?
    /// Die dynamische Insel (⌥D). Wird einmal gebaut und nur ein-/ausgeblendet.
    private var dynamicIsland: DynamicIslandController?
    /// Menüpunkt „Dynamische Insel“ – wird bei abgeschalteter Insel deaktiviert.
    private var dynamicIslandMenuItem: NSMenuItem?

    // Beenden-Steuerung: `systemBeendet` merkt sich, dass macOS gerade
    // herunterfährt/neustartet/abmeldet. `terminateWarteTask` hält die
    // ausstehende Antwort auf einen Beenden-Befehl offen, während wir klären,
    // ob es ⌘Q oder das System war.
    private var systemBeendet = false
    private var terminateWarteTask: Task<Void, Never>?
    private var terminateSignal: DispatchSourceSignal?

    /// Test-Schalter: Verhält sich beim Beenden wie beim Herunterfahren, ohne
    /// dass der Rechner wirklich ausgeschaltet werden muss. Nur für die
    /// Prüfung, dass der Shutdown-Pfad die App tatsächlich durchlässt –
    /// im Normalbetrieb nie gesetzt.
    var simuliereShutdown = false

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
        // Der Installer beendet die alte Instanz vor dem Bundle-Austausch.
        // Auch über SIGTERM die laufenden Sync-Prozesse sauber einsammeln.
        signal(SIGTERM, SIG_IGN)
        let signalQuelle = DispatchSource.makeSignalSource(signal: SIGTERM, queue: .main)
        signalQuelle.setEventHandler { [weak self] in
            guard let self else { return }
            self.model.markiereAppBeendet()
            AppQuit.erlaubt = true
            NSApp.terminate(nil)
        }
        terminateSignal = signalQuelle
        signalQuelle.resume()
        Benachrichtigung.anfragen()
        Benachrichtigung.registriereKategorien()
        UNUserNotificationCenter.current().delegate = self
        // Altlose Shutdown-Marke löschen (kann nach einem harten Kill zurückbleiben).
        ShutdownMarke.loeschen()
        baueHauptfenster()
        baueStatusItem()
        dynamicIsland = DynamicIslandController(model: model)
        // Teilen-Erweiterung an den gespeicherten Zustand angleichen: Ist die
        // Ablage oder die Insel aus, verschwindet „Zu Island hinzufügen“ aus
        // dem macOS-Teilen-Menü – auch nach einem Neustart.
        DynamicIslandTeilen.aktualisiere()
        // Kam der URL-Aufruf aus dem Teilen-Menü, bevor die Insel existierte,
        // jetzt nachholen – nach dem Event-Loop, damit er nicht verloren geht.
        DispatchQueue.main.async { [weak self] in
            guard let self, self.geteilteDateienWarten else { return }
            self.geteilteDateienWarten = false
            self.dynamicIsland?.importiereGeteilteDateien()
        }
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
                self?.aktualisiereIcon()
            }
        }
        NotificationCenter.default.addObserver(forName: DynamicIslandEinstellungen.geaendert, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in
                self?.aktualisiereInselMenue()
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
                self?.aktualisiereIcon()
            }
        }
        // System-Signale, mit denen sich „Nutzer drückt ⌘Q“ von „macOS fährt
        // herunter / startet neu / meldet ab“ unterscheiden lässt. Ohne diese
        // Beobachter würde die App auch das Herunterfahren blockieren.
        // `willPowerOff` = Herunterfahren/Neustart, `sessionDidResignActive` =
        // Abmeldung bzw. Benutzerwechsel.
        let wsZentrale = NSWorkspace.shared.notificationCenter
        wsZentrale.addObserver(forName: NSWorkspace.willPowerOffNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in
                self?.markiereSystemBeendet(setztMarker: true)
            }
        }
        wsZentrale.addObserver(forName: NSWorkspace.sessionDidResignActiveNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in
                self?.markiereSystemBeendet(setztMarker: false)
            }
        }
        wsZentrale.addObserver(forName: NSWorkspace.willSleepNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in
                self?.model.pausiereAutomatikFuerRuhezustand()
            }
        }
        // Nach dem Aufwachen mit kurzer Anlaufzeit nachholen.
        wsZentrale.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in
                self?.model.pruefeAutomatikNachAufwachen()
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
        if let index = CommandLine.arguments.firstIndex(of: "--update-start"),
           CommandLine.arguments.indices.contains(index + 1),
           let token = UUID(uuidString: CommandLine.arguments[index + 1]) {
            let bereit = UpdateStatus.pfad.deletingLastPathComponent().appendingPathComponent(token.uuidString)
            try? Data(Bundle.main.bundleURL.standardizedFileURL.path.utf8).write(to: bereit, options: .atomic)
        }
        DistributedNotificationCenter.default().addObserver(forName: .init("de.studysync.updateFertig"),
            object: nil, queue: .main) { _ in
                Task { @MainActor in AppUpdate.shared.zeigeStatusBeimStart() }
            }
        AppUpdate.shared.zeigeStatusBeimStart()
        if !AppEinstellungen.erststartErledigt {
            zeigeWillkommensfenster()
        }
        schliesseSelbstgeoeffneteEinstellungen()
        // Hintergrundstart (Login-Item): Fenster nach kurzer Zeit verstecken,
        // damit die App unsichtbar läuft. Ohne Fächer bleibt es offen (Erst-Start).
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 800_000_000)
            if !self.model.faecher.isEmpty {
                self.hauptFenster?.orderOut(nil)
            }
        }
    }

    /// Settings-Szene wieder schließen, falls macOS sie von allein gezeigt hat.
    ///
    /// Die App hat als einzige SwiftUI-Szene `Settings`. Eine Menüleisten-App
    /// hat aber kein Fenster, das SwiftUI selbst öffnen könnte – also präsen­
    /// tiert macOS beim Start die einzige vorhandene Szene. Folge: das
    /// Einstellungsfenster lag bei **jedem** Start auf, obwohl niemand es
    /// bestellt hatte, und überlappte das Hauptfenster.
    ///
    /// `EinstellungenOeffnen.oeffnen()` ist der einzige vorgesehene Weg
    /// dorthin und setzt `AppEinstellungen.wunschReiter` – der Start läuft
    /// nicht über diesen Weg. Deshalb genügt hier: einmal kurz nach dem Start
    /// alle Fenster schließen, die weder unsere eigenen sind noch gerade
    /// angefordert wurden.
    private func schliesseSelbstgeoeffneteEinstellungen() {
        // Zweimal: auf langsamen Rechnern kann das Fenster beim ersten Mal
        // noch gar nicht existieren.
        for verzoegerung in [0.4, 1.5] {
            DispatchQueue.main.asyncAfter(deadline: .now() + verzoegerung) {
                self.schliesseFremdeFenster()
            }
        }
    }

    /// Schließt Fenster, die weder unsere eigenen sind noch gerade bestellt
    /// wurden – also das selbst geöffnete Einstellungsfenster der Szene.
    private func schliesseFremdeFenster() {
        for fenster in NSApp.windows where fenster.isVisible {
            let eigen = fenster === hauptFenster
                || fenster === willkommenFenster
                || fenster === statistikFenster
                || fenster === dynamicIsland?.panel
                || fenster === dynamicIsland?.syncFenster
            if !eigen {
                // `close()` statt `orderOut`: bei `orderOut` blieb das Fenster
                // im Window-Server hängen – AppKit meldete `isVisible == false`,
                // auf dem Schirm blieb es trotzdem stehen.
                fenster.close()
            }
        }
    }

    // MARK: - Hauptfenster (von AppKit verwaltet, bleibt garantiert existent)

    private func baueHauptfenster() {
        let fenster = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 1180, height: 760),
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
        // Dunkler Fensterrahmen, sonst blitzt beim Start Weiß auf, während die
        // Spalten ihren Verlauf noch nicht gezeichnet haben.
        fenster.backgroundColor = D.fensterUnten.alsNSColor
        fenster.toolbar = NSToolbar(identifier: "HauptfensterToolbar")
        fenster.toolbarStyle = .unified
        let host = NSHostingController(rootView: FachListeView().environmentObject(model))
        fenster.contentViewController = host
        // Autosave zuerst: stellt einen selbst gewählten Rahmen wieder her.
        fenster.setFrameAutosaveName("Hauptfenster")
        if UserDefaults.standard.string(forKey: "NSWindow Frame Hauptfenster") == nil {
            fenster.setContentSize(NSSize(width: 1180, height: 760))
            // Der erste Layout-Durchlauf zieht das Fenster auf die View-Größe
            // zusammen – danach die Vorgabe noch einmal durchsetzen.
            DispatchQueue.main.async {
                fenster.setContentSize(NSSize(width: 1180, height: 760))
                fenster.center()
            }
        }
        // `preferredContentSize` ist das, was der Hosting-Controller dem Fenster
        // als Wunschgröße meldet. Ohne die Vorgabe zog AppKit das Fenster beim
        // ersten Layout auf die View-Größe zusammen (1180 → 1028). Wir
        // übernehmen die aktuelle Größe: damit bleibt die Vorgabe erhalten und
        // ein selbst gezogener Rahmen des Nutzers wird nicht überschrieben.
        host.preferredContentSize = fenster.contentView?.frame.size ?? NSSize(width: 1180, height: 760)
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

    /// URL-Aufruf aus dem Teilen-Menü („Zu Island hinzufügen“). Die Erweiterung
    /// hat die Dateien vorher in ihren Eingang kopiert.
    func application(_ application: NSApplication, open urls: [URL]) {
        guard urls.contains(where: { $0.scheme == "studysync" }) else { return }
        guard let dynamicIsland else {
            geteilteDateienWarten = true
            return
        }
        dynamicIsland.importiereGeteilteDateien()
    }

    func applicationWillTerminate(_ notification: Notification) {
        // Letzte Gelegenheit, die gestarteten run.py-Prozesse (samt Playwright-
        // Chromium) einzusammeln, damit sie nicht als Waisen zurückbleiben und
        // beim Herunterfahren noch Dateien/Sockets offen halten. Das Warten
        // fällt bewusst aus: der Shutdown soll nicht zusätzlich hängen.
        //
        // Vorher melden, dass wir selbst beenden: Der dadurch abgebrochene
        // Sync ist kein Fehlschlag und soll keinen Backoff hinterlassen.
        model.markiereAppBeendet()
        LaufendeProzesse.shared.beendeAlle()
        // Erinnerungen in der Apple-Reminders-App bestehen unabhängig weiter.
    }

    /// macOS fährt herunter / startet neu / meldet ab: alles blockierende
    /// fallen lassen. `willPowerOff` kommt beim Herunterfahren & Neustarten,
    /// `sessionDidResignActive` bei der Abmeldung bzw. beim Benutzerwechsel.
    /// Der Marker informiert das Selbstupdate darüber, dass es die App nicht
    /// wieder neu starten darf – bei einem Benutzerwechsel will man das Update
    /// dagegen ganz normal durchlaufen lassen, deshalb ist er abschaltbar.
    private func markiereSystemBeendet(setztMarker: Bool) {
        systemBeendet = true
        if setztMarker {
            ShutdownMarke.setzen()
        }
        // Lief bereits ein Beenden-Befehl und wartet auf unsere Antwort? Dann
        // ist die Antwort jetzt eindeutig: beenden.
        guard terminateWarteTask != nil else { return }
        terminateWarteTask?.cancel()
        terminateWarteTask = nil
        NSApp.reply(toApplicationShouldTerminate: true)
    }

    /// „Immer im Hintergrund“-Schutz – aber ausdrücklich NIE gegen das System.
    ///
    /// ⌘Q, das App-Menü und sonstige Beenden-Aufrufe des Nutzers bleiben
    /// abgefangen: Die App versteckt sich und läuft unter dem Menüleisten-Symbol
    /// weiter. Herunterfahren, Neustart und Abmeldung werden dagegen immer
    /// durchgelassen – blockiert eine App ihr eigenes Beenden, weigert sich
    /// macOS, den Rechner auszuschalten.
    ///
    /// Wie wird unterschieden? Beim Shutdown schickt das System den
    /// Beenden-Befehl und meldet unmittelbar danach `willPowerOff` bzw.
    /// `sessionDidResignActive`. Deshalb wird der Befehl mit `.terminateLater`
    /// zunächst angehalten und kurz abgewartet: Kommt eines der Systemsignale,
    /// wird sofort beendet. Bleibt es aus, war es ⌘Q – und die App versteckt
    /// sich wie bisher. Das Abwarten ist für den Nutzer nicht spürbar, weil die
    /// App währenddessen normal weiterläuft.
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        // 1. Ausdrücklich über „App beenden“ / „Beenden…“ erlaubt.
        if AppQuit.erlaubt {
            AppQuit.erlaubt = false
            return .terminateNow
        }
        // 2. Shutdown war bereits angekündigt → sofort durchlassen.
        if systemBeendet || simuliereShutdown {
            return .terminateNow
        }
        // 3. Kurz abwarten, ob das System doch noch nachlegt.
        terminateWarteTask?.cancel()
        terminateWarteTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 2_000_000_000)
            guard !Task.isCancelled, let self else { return }
            self.terminateWarteTask = nil
            // Während der Wartezeit wurde das Beenden über „Beenden…“ doch noch
            // ausdrücklich erlaubt → dieses Votum hat Vorrang.
            if AppQuit.erlaubt {
                AppQuit.erlaubt = false
                NSApp.reply(toApplicationShouldTerminate: true)
                return
            }
            if self.systemBeendet {
                NSApp.reply(toApplicationShouldTerminate: true)
                return
            }
            // Es war ⌘Q: Fenster verstecken, App läuft weiter.
            NSApp.setActivationPolicy(.accessory)
            self.hauptFenster?.orderOut(nil)
            Benachrichtigung.senden(
                titel: "StudySync läuft weiter",
                body: "Die App bleibt im Hintergrund aktiv. Beenden geht über „Beenden…“ im Menüleisten-Symbol oder in den Einstellungen ganz unten."
            )
            NSApp.reply(toApplicationShouldTerminate: false)
        }
        return .terminateLater
    }

    /// „Beenden…“ aus dem Menüleisten-Menü: Rückfrage, dann echtes Beenden.
    /// Die Warnung ist hier Pflicht, weil die App sonst still weiterläuft und
    /// ein Versehen unbemerkt den Auto-Sync abschaltet.
    @objc private func appBeendenFragen() {
        let alert = NSAlert()
        alert.messageText = "StudySync wirklich beenden?"
        alert.informativeText = "Danach laufen kein Auto-Sync und keine Fristenerinnerungen mehr. Beim nächsten Anmelden startet die App wieder – oder du öffnest sie jederzeit über das Menüleisten-Symbol."
        alert.alertStyle = .warning
        alert.addButton(withTitle: "Beenden").hasDestructiveAction = true
        alert.addButton(withTitle: "Abbrechen")
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
        let antwort = alert.runModal()
        if antwort == .alertFirstButtonReturn {
            AppQuit.erlaubt = true
            NSApp.terminate(nil)
            return
        }
        // Abgebrochen: zurück in den reinen Hintergrundbetrieb.
        if hauptFenster?.isVisible != true {
            NSApp.setActivationPolicy(.accessory)
        }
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

        for eintrag in [syncFaecherItem, letztesUebungsblattItem, letzteFolieItem] {
            let untermenue = NSMenu()
            untermenue.autoenablesItems = false
            eintrag.submenu = untermenue
            menue.addItem(eintrag)
        }

        menue.addItem(.separator())
        let inselEintrag = menueEintrag(#selector(dynamicIslandUmschalten),
                                        titel: "Dynamische Insel",
                                        taste: "d",
                                        optionen: [.option])
        dynamicIslandMenuItem = inselEintrag
        menue.addItem(inselEintrag)
        menue.addItem(menueEintrag(#selector(appOeffnen), titel: "App öffnen", taste: "o"))
        menue.addItem(.separator())
        // Ohne diesen Eintrag bliebe nur ⌘Q – und genau das fängt die App ab.
        // Eine Menüleisten-App ohne Beenden-Eintrag wirkt wie eine Sackgasse.
        menue.addItem(menueEintrag(#selector(appBeendenFragen), titel: "Beenden…", taste: "q"))

        menue.delegate = self
        item.menu = menue
        statusItem = item
        aktualisiereIcon()
        aktualisiereDropEinstellung()
        aktualisiereInselMenue()
    }

    /// Menüpunkt und ⌥D gelten nur, solange die Insel in den Einstellungen
    /// eingeschaltet ist. Der Eintrag verschwindet bei „aus“ ganz, weil das
    /// Menü seine Einträge beim Öffnen sonst automatisch wieder aktiviert.
    private func aktualisiereInselMenue() {
        let aktiv = DynamicIslandEinstellungen.aktiv
        dynamicIslandMenuItem?.isHidden = !aktiv
        dynamicIslandMenuItem?.isEnabled = aktiv
    }

    private func menueEintrag(_ sel: Selector, titel: String, taste: String,
                              optionen: NSEvent.ModifierFlags? = nil) -> NSMenuItem {
        let eintrag = NSMenuItem(title: titel, action: sel, keyEquivalent: taste)
        eintrag.target = self
        if let optionen {
            eintrag.keyEquivalentModifierMask = optionen
        }
        return eintrag
    }

    /// ⌥D: gleicher Weg wie der globale Hotkey. Menü und Carbon-Hotkey dürfen
    /// nicht getrennt umschalten, sonst käme ein Zustand doppelt vor.
    @objc private func dynamicIslandUmschalten() {
        guard DynamicIslandEinstellungen.aktiv else { return }
        dynamicIsland?.umschalten()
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

    func menuNeedsUpdate(_ menu: NSMenu) {
        // AppKit erlaubt Änderungen an Untermenüs beim Vorbereiten des Menüs.
        // In menuWillOpen ist das Menü bereits für die Anzeige aufgebaut.
        infoAutoSync?.title = model.autoSyncInfo
        infoLetzterSync?.title = model.letzterSyncInfo
        infoFaecher?.title = fachZeile
        AppUpdate.shared.pruefe()
        aktualisiereFehlerMenue()
        aktualisiereUpdateMenue()
        aktualisiereFachMenues()
    }

    private func aktualisiereIcon() {
        guard let button = statusItem?.button else { return }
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

    /// Zeigt die letzte Fehlermeldung (rot) als ersten Menüpunkt, solange der
    /// letzte Sync fehlschlug; sonst versteckt.
    private func aktualisiereFehlerMenue() {
        guard let infoFehler else { return }
        if let meldung = AppSyncFehler.meldung {
            infoFehler.isHidden = false
            let text = "⚠ Sync-Fehler: \(meldung)"
            let attr = NSMutableAttributedString(string: text)
            attr.addAttribute(.foregroundColor, value: NSColor.systemRed,
                               range: NSRange(location: 0, length: (text as NSString).length))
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
        if appUpdate.laeuft || (appUpdate.pruefungFehlgeschlagen && !appUpdate.verfuegbar) {
            updateMenuItem.isHidden = false
            updateMenuItem.isEnabled = false
            updateMenuItem.attributedTitle = NSAttributedString(
                string: appUpdate.laeuft ? "Update läuft …" : "Updateprüfung fehlgeschlagen")
            return
        }
        if appUpdate.keinGitRepo {
            updateMenuItem.isHidden = false
            updateMenuItem.isEnabled = false
            updateMenuItem.attributedTitle = NSAttributedString(
                string: "Auto-Update nicht möglich: kein Git-Repo (setup-git.sh ausführen)",
                attributes: [.foregroundColor: NSColor.systemOrange]
            )
            return
        }
        if appUpdate.blockiert {
            updateMenuItem.isHidden = false
            updateMenuItem.isEnabled = false
            updateMenuItem.title = "Update gesperrt: lokaler Git-Stand weicht ab"
            return
        }
        guard appUpdate.verfuegbar, let meldung = appUpdate.meldung, !meldung.isEmpty else {
            updateMenuItem.isHidden = true
            return
        }
        updateMenuItem.isHidden = false
        updateMenuItem.isEnabled = true
        let commits = appUpdate.anzahlNeueCommits
        let text = "Update verfügbar: „\(meldung)“ (\(commits) \(commits == 1 ? "Commit" : "Commits"))"
        let attr = NSMutableAttributedString(string: text)
        attr.addAttribute(.foregroundColor, value: NSColor.systemGreen, range: NSRange(location: 0, length: (text as NSString).length))
        updateMenuItem.attributedTitle = attr
    }

    private func aktualisiereFachMenues() {
        let syncLaeuft = model.syncRunning
        let faecher = model.faecher.sorted { $0.name < $1.name }
        syncAlleMenuItem?.isEnabled = !syncLaeuft && !faecher.isEmpty
        syncAlleMenuItem?.title = syncLaeuft ? "Sync läuft gerade …" : "Alle Fächer jetzt synchronisieren"

        befuelleFachMenue(syncFaecherItem, faecher: faecher, aktion: #selector(einzelFachSync(_:)), aktiv: !syncLaeuft)
        befuelleFachMenue(letztesUebungsblattItem, faecher: faecher, aktion: #selector(oeffneLetztesUebungsblatt(_:)))
        befuelleFachMenue(letzteFolieItem, faecher: faecher, aktion: #selector(oeffneLetzteFolie(_:)))
    }

    private func befuelleFachMenue(_ eintrag: NSMenuItem, faecher: [Fach], aktion: Selector, aktiv: Bool = true) {
        eintrag.isHidden = faecher.isEmpty
        guard let untermenue = eintrag.submenu else { return }
        untermenue.removeAllItems()
        for fach in faecher {
            let item = menueEintrag(aktion, titel: fach.name, taste: "")
            item.representedObject = fach.id
            item.isEnabled = aktiv
            untermenue.addItem(item)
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

    @objc private func oeffneLetztesUebungsblatt(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? Int,
              let fach = model.faecher.first(where: { $0.id == id }) else { return }
        let fachOrdner = model.fachOrdner(fuer: fach)
        Task {
            let datei = await Task.detached(priority: .userInitiated) {
                TimelineScanner.letztesUebungsblatt(fach: fach, fachOrdner: fachOrdner)
            }.value
            if let datei, NSWorkspace.shared.open(datei) { return }

            let alert = NSAlert()
            alert.messageText = datei == nil ? "Kein Übungsblatt gefunden" : "Übungsblatt konnte nicht geöffnet werden"
            alert.informativeText = datei?.lastPathComponent
                ?? "Für „\(fach.name)“ ist kein Übungsblatt lokal gespeichert."
            alert.addButton(withTitle: "OK")
            NSApp.activate(ignoringOtherApps: true)
            alert.runModal()
        }
    }

    @objc private func oeffneLetzteFolie(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? Int,
              let fach = model.faecher.first(where: { $0.id == id }) else { return }
        let fachOrdner = model.fachOrdner(fuer: fach)
        Task {
            let datei = await Task.detached(priority: .userInitiated) {
                TimelineScanner.letzteFolie(fach: fach, fachOrdner: fachOrdner)
            }.value
            if let datei, NSWorkspace.shared.open(datei) { return }

            let alert = NSAlert()
            alert.messageText = datei == nil ? "Keine Folie gefunden" : "Folie konnte nicht geöffnet werden"
            alert.informativeText = datei?.lastPathComponent
                ?? "Für „\(fach.name)“ ist keine Folie lokal gespeichert."
            alert.addButton(withTitle: "OK")
            NSApp.activate(ignoringOtherApps: true)
            alert.runModal()
        }
    }

    @objc private func appOeffnen() {
        NSApp.setActivationPolicy(.regular)
        konfiguriereHauptmenue()
        wendeSeitenleistenBreiteAn()
        hauptFenster?.makeKeyAndOrderFront(nil)
        NSRunningApplication.current.activate(options: [.activateAllWindows])
        NSApp.activate(ignoringOtherApps: true)
    }

    /// Erzwingt die in den Einstellungen gewählte Seitenleisten-Breite (Standard
    /// 232). SwiftUI legt `ideal` nur beim Erstaufbau an – nach einer manuell
    /// gezogenen Trennlinie bzw. Fenster-Wiederherstellung merkt es sich den
    /// alten Wert. Deshalb die Breite hier direkt setzen.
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
        guard !AppUpdate.shared.laeuft else { return }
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
        alert.informativeText = "StudySync bereitet das Update in einer eigenen Arbeitskopie vor und startet die App nach der Installation neu. Speichere offene Einstellungen vor dem Update."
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
        // Test-Schalter: `… --simulate-shutdown` verhält sich beim nächsten
        // Beenden-Befehl wie beim Herunterfahren. Nur zum Prüfen des Shutdown-
        // Pfades, ohne den Rechner wirklich auszuschalten.
        if CommandLine.arguments.contains("--simulate-shutdown") {
            appDelegate.simuliereShutdown = true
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
