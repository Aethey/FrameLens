import Carbon

enum CaptureShortcut: String, CaseIterable, Identifiable {
    case optionS
    case optionX
    case controlShift4

    var id: String { rawValue }

    var title: String {
        switch self {
        case .optionS: "⌥S"
        case .optionX: "⌥X"
        case .controlShift4: "⌃⇧4"
        }
    }

    var keyCode: UInt32 {
        switch self {
        case .optionS: UInt32(kVK_ANSI_S)
        case .optionX: UInt32(kVK_ANSI_X)
        case .controlShift4: UInt32(kVK_ANSI_4)
        }
    }

    var modifiers: UInt32 {
        switch self {
        case .optionS, .optionX: UInt32(optionKey)
        case .controlShift4: UInt32(controlKey | shiftKey)
        }
    }
}

final class GlobalShortcut {
    private static let signature: OSType = 0x464C4E53
    private static let escapeID: UInt32 = 0

    private var handler: EventHandlerRef?
    private var registration: EventHotKeyRef?
    private var escapeRegistration: EventHotKeyRef?
    private var registrationID: UInt32 = 0
    private(set) var shortcut: CaptureShortcut?
    var onEvent: ((Bool) -> Void)?
    var onEscape: (() -> Void)?

    func register(_ shortcut: CaptureShortcut) -> OSStatus {
        if self.shortcut == shortcut, registration != nil { return noErr }
        let newID = max(registrationID &+ 1, 1)
        let (status, candidate) = register(keyCode: shortcut.keyCode, modifiers: shortcut.modifiers, id: newID)
        if status == noErr {
            if let registration { UnregisterEventHotKey(registration) }
            registration = candidate
            registrationID = newID
            self.shortcut = shortcut
        }
        return status
    }

    func setEscapeEnabled(_ enabled: Bool) -> OSStatus {
        if enabled {
            if escapeRegistration != nil { return noErr }
            let (status, candidate) = register(keyCode: UInt32(kVK_Escape), modifiers: 0, id: Self.escapeID)
        
            if status == noErr { escapeRegistration = candidate }
            return status
        }

        guard let escapeRegistration else { return noErr }
        let status = UnregisterEventHotKey(escapeRegistration)
        if status == noErr { self.escapeRegistration = nil }
        return status
    }

    private func register(keyCode: UInt32, modifiers: UInt32, id: UInt32) -> (OSStatus, EventHotKeyRef?) {
        guard let target = GetApplicationEventTarget() else { return (OSStatus(eventNotHandledErr), nil) }
        if handler == nil {
            let events = [
                EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed)),
                EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyReleased)),
            ]
            let context = Unmanaged.passUnretained(self).toOpaque()
            let callback: EventHandlerUPP = { _, event, context in
                guard let event, let context else { return OSStatus(eventNotHandledErr) }
                var id = EventHotKeyID()
                let status = GetEventParameter(
                    event,
                    EventParamName(kEventParamDirectObject),
                    EventParamType(typeEventHotKeyID),
                    nil,
                    MemoryLayout<EventHotKeyID>.size,
                    nil,
                    &id
                )
                guard status == noErr else {
                    return OSStatus(eventNotHandledErr)
                }
                let receiver = Unmanaged<GlobalShortcut>.fromOpaque(context).takeUnretainedValue()
                let pressed = GetEventKind(event) == UInt32(kEventHotKeyPressed)
                return MainActor.assumeIsolated {
                    guard id.signature == GlobalShortcut.signature else { return OSStatus(eventNotHandledErr) }
                    return receiver.handleEvent(id: id.id, pressed: pressed)
                }
            }
            let status = events.withUnsafeBufferPointer { events in
                InstallEventHandler(target, callback, events.count, events.baseAddress, context, &handler)
            }
            if status != noErr { return (status, nil) }
        }

        var candidate: EventHotKeyRef?
        let status = RegisterEventHotKey(
            keyCode,
            modifiers,
            EventHotKeyID(signature: Self.signature, id: id),
            target,
            OptionBits(kEventHotKeyExclusive),
            &candidate
        )
        return (status, candidate)
    }

    private func handleEvent(id: UInt32, pressed: Bool) -> OSStatus {
        if id == Self.escapeID, escapeRegistration != nil {
            if pressed { onEscape?() }
            return noErr
        }
        guard registration != nil, registrationID == id else { return OSStatus(eventNotHandledErr) }
        onEvent?(pressed)
        return noErr
    }

    func stop() {
        if let registration { UnregisterEventHotKey(registration) }
        if let escapeRegistration { UnregisterEventHotKey(escapeRegistration) }
        if let handler { RemoveEventHandler(handler) }
        registration = nil
        escapeRegistration = nil
        handler = nil
        shortcut = nil
    }
}
