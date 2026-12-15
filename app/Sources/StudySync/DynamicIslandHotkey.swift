import Carbon.HIToolbox
import Foundation

/// Globaler Tastatur-Kurzbefehl für die dynamische Insel.
///
/// Carbon statt `NSEvent.addGlobalMonitorForEvents`: Ein globaler Monitor
/// setzt die Bedienungshilfen-Freigabe voraus und funktioniert erst, nachdem
/// der Nutzer sie in den Systemeinstellungen erteilt hat. `RegisterEventHotKey`
/// bekommt die Taste dagegen ohne jede Freigabe – genau das braucht ⌥D, damit
/// die Insel vom ersten Start an aufgeht.
final class DynamicIslandHotkey {
    /// Wird bei jedem Tastendruck auf dem Hauptthread aufgerufen.
    var aktion: (() -> Void)?

    private var hotKeyRef: EventHotKeyRef?
    private var handlerRef: EventHandlerRef?

    /// Ob ⌥D tatsächlich belegt werden konnte. Kann scheitern, wenn eine
    /// andere App die Kombination bereits global für sich registriert hat.
    private(set) var registriert = false

    private static let signatur: OSType = 0x5353_4449 // "SSDI"
    private static let kennung: UInt32 = 1

    /// Registriert ⌥D. Mehrfaches Aufrufen ist unschädlich.
    func registriere() {
        guard hotKeyRef == nil else { return }

        var typ = EventTypeSpec(eventClass: OSType(kEventClassKeyboard),
                                eventKind: UInt32(kEventHotKeyPressed))
        let zeiger = Unmanaged.passUnretained(self).toOpaque()
        InstallEventHandler(GetApplicationEventTarget(),
                            dynamicIslandHotkeyHandler,
                            1, &typ, zeiger, &handlerRef)

        var ref: EventHotKeyRef?
        let hotKeyID = EventHotKeyID(signature: Self.signatur, id: Self.kennung)
        let status = RegisterEventHotKey(UInt32(kVK_ANSI_D),
                                         UInt32(optionKey),
                                         hotKeyID,
                                         GetApplicationEventTarget(),
                                         0,
                                         &ref)
        if status == noErr {
            hotKeyRef = ref
            registriert = true
        } else if let handlerRef {
            RemoveEventHandler(handlerRef)
            self.handlerRef = nil
        }
    }

    /// Gibt ⌥D wieder frei, wenn die Insel in den Einstellungen abgeschaltet
    /// wird. Sonst würde der Kurzbefehl weiterhin global abgefangen, obwohl
    /// gar keine Insel mehr erscheint.
    func abmelde() {
        if let hotKeyRef {
            UnregisterEventHotKey(hotKeyRef)
            self.hotKeyRef = nil
        }
        if let handlerRef {
            RemoveEventHandler(handlerRef)
            self.handlerRef = nil
        }
        registriert = false
    }

    deinit {
        if let hotKeyRef {
            UnregisterEventHotKey(hotKeyRef)
        }
        if let handlerRef {
            RemoveEventHandler(handlerRef)
        }
    }
}

private func dynamicIslandHotkeyHandler(_ call: EventHandlerCallRef?,
                                        _ event: EventRef?,
                                        _ userData: UnsafeMutableRawPointer?) -> OSStatus {
    guard let event, let userData else { return OSStatus(eventNotHandledErr) }
    var hotKeyID = EventHotKeyID()
    let status = GetEventParameter(event,
                                   EventParamName(kEventParamDirectObject),
                                   EventParamType(typeEventHotKeyID),
                                   nil,
                                   MemoryLayout<EventHotKeyID>.size,
                                   nil,
                                   &hotKeyID)
    guard status == noErr else { return OSStatus(eventNotHandledErr) }
    let hotkey = Unmanaged<DynamicIslandHotkey>.fromOpaque(userData).takeUnretainedValue()
    DispatchQueue.main.async {
        hotkey.aktion?()
    }
    return noErr
}
