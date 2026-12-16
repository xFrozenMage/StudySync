import Carbon.HIToolbox
import Foundation

/// Fängt Escape auch dann ab, wenn die Insel zwar offen, aber nicht mehr das
/// aktive Fenster ist (der Nutzer hat in eine andere App geklickt).
///
/// Wie beim ⌥D-Kurzbefehl kommt Carbon zum Einsatz: Ein globaler
/// `NSEvent`-Monitor bräuchte die Bedienungshilfen-Freigabe, `RegisterEventHotKey`
/// funktioniert ohne. Die Registrierung besteht nur, solange die Insel offen
/// ist, und beansprucht Escape in dieser Zeit systemweit.
final class DynamicIslandEscapeHotkey {
    /// Wird bei jedem Escape auf dem Hauptthread aufgerufen.
    var aktion: (() -> Void)?

    private var hotKeyRef: EventHotKeyRef?
    private var handlerRef: EventHandlerRef?

    private static let signatur: OSType = 0x5353_4445 // "SSDE"
    private static let kennung: UInt32 = 2

    /// Registriert Escape global. Mehrfaches Aufrufen ist unschädlich.
    func registriere() {
        guard hotKeyRef == nil else { return }

        var typ = EventTypeSpec(eventClass: OSType(kEventClassKeyboard),
                                eventKind: UInt32(kEventHotKeyPressed))
        let zeiger = Unmanaged.passUnretained(self).toOpaque()
        InstallEventHandler(GetApplicationEventTarget(),
                            dynamicIslandEscapeHandler,
                            1, &typ, zeiger, &handlerRef)

        var ref: EventHotKeyRef?
        let hotKeyID = EventHotKeyID(signature: Self.signatur, id: Self.kennung)
        let status = RegisterEventHotKey(UInt32(kVK_Escape),
                                         0,
                                         hotKeyID,
                                         GetApplicationEventTarget(),
                                         0,
                                         &ref)
        if status == noErr {
            hotKeyRef = ref
        } else if let handlerRef {
            RemoveEventHandler(handlerRef)
            self.handlerRef = nil
        }
    }

    /// Gibt Escape beim Schließen der Insel wieder frei, damit andere Apps
    /// den normalen Escape-Befehl zurückbekommen.
    func abmelde() {
        if let hotKeyRef {
            UnregisterEventHotKey(hotKeyRef)
            self.hotKeyRef = nil
        }
        if let handlerRef {
            RemoveEventHandler(handlerRef)
            self.handlerRef = nil
        }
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

private func dynamicIslandEscapeHandler(_ call: EventHandlerCallRef?,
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
    let hotkey = Unmanaged<DynamicIslandEscapeHotkey>.fromOpaque(userData).takeUnretainedValue()
    DispatchQueue.main.async {
        hotkey.aktion?()
    }
    return noErr
}
