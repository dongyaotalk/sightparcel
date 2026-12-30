import Carbon

final class Hotkey {
    private var key: EventHotKeyRef?
    private var handler: EventHandlerRef?
    private let perform: () -> Void

    init?(_ perform: @escaping () -> Void) {
        self.perform = perform
        var type = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        let status = InstallEventHandler(GetApplicationEventTarget(), { _, event, context in
            guard let context, let event else { return OSStatus(eventNotHandledErr) }
            var id = EventHotKeyID()
            guard GetEventParameter(event, EventParamName(kEventParamDirectObject),
                EventParamType(typeEventHotKeyID), nil, MemoryLayout<EventHotKeyID>.size,
                nil, &id) == noErr, id.signature == 0x5350434C, id.id == 1 else {
                return OSStatus(eventNotHandledErr)
            }
            Unmanaged<Hotkey>.fromOpaque(context).takeUnretainedValue().perform()
            return noErr
        }, 1, &type, Unmanaged.passUnretained(self).toOpaque(), &handler)
        guard status == noErr else { return nil }
        let id = EventHotKeyID(signature: 0x5350434C, id: 1)
        guard RegisterEventHotKey(UInt32(kVK_ANSI_S), UInt32(controlKey | optionKey),
                                  id, GetApplicationEventTarget(), 0, &key) == noErr else { return nil }
    }

    deinit {
        if let key { UnregisterEventHotKey(key) }
        if let handler { RemoveEventHandler(handler) }
    }
}
