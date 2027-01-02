import AppKit
import Carbon
import ServiceManagement

private final class HotkeyPending {
    weak var token: CarbonHotkeyToken?
    var signature: OSType = 0
    var id: UInt32 = 0
}

private final class CarbonHotkeyToken {
    let key: EventHotKeyRef
    let handler: EventHandlerRef
    let context: UnsafeMutableRawPointer
    let perform: () -> Void

    init(key: EventHotKeyRef, handler: EventHandlerRef, context: UnsafeMutableRawPointer,
         perform: @escaping () -> Void) {
        self.key = key
        self.handler = handler
        self.context = context
        self.perform = perform
    }

    deinit {
        UnregisterEventHotKey(key)
        RemoveEventHandler(handler)
        Unmanaged<HotkeyPending>.fromOpaque(context).release()
    }
}

final class CarbonHotkeyRegistrar: HotkeyRegistering {
    private static let signature: OSType = 0x5350434C // SPCL

    func register(_ spec: HotkeySpec, id: UInt32, action: @escaping () -> Void) -> AnyObject? {
        guard spec.isUsable else { return nil }
        let pending = HotkeyPending()
        pending.signature = Self.signature
        pending.id = id
        var type = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        var handler: EventHandlerRef?
        let install = InstallEventHandler(GetApplicationEventTarget(), { _, event, context in
            guard let context, let event else { return OSStatus(eventNotHandledErr) }
            var pressed = EventHotKeyID()
            let status = GetEventParameter(event, EventParamName(kEventParamDirectObject),
                EventParamType(typeEventHotKeyID), nil, MemoryLayout<EventHotKeyID>.size, nil, &pressed)
            guard status == noErr else { return OSStatus(eventNotHandledErr) }
            let box = Unmanaged<HotkeyPending>.fromOpaque(context).takeUnretainedValue()
            guard let token = box.token, pressed.signature == box.signature, pressed.id == box.id else {
                return OSStatus(eventNotHandledErr)
            }
            token.perform()
            return noErr
        }, 1, &type, Unmanaged.passRetained(pending).toOpaque(), &handler)
        guard install == noErr, let handler else {
            Unmanaged<HotkeyPending>.fromOpaque(Unmanaged.passUnretained(pending).toOpaque()).release()
            return nil
        }
        var key: EventHotKeyRef?
        let hotKeyID = EventHotKeyID(signature: Self.signature, id: id)
        let registered = RegisterEventHotKey(spec.keyCode, spec.modifiers, hotKeyID,
                                            GetApplicationEventTarget(), 0, &key)
        guard registered == noErr, let key else {
            RemoveEventHandler(handler)
            Unmanaged<HotkeyPending>.fromOpaque(Unmanaged.passUnretained(pending).toOpaque()).release()
            return nil
        }
        let token = CarbonHotkeyToken(key: key, handler: handler,
                                      context: Unmanaged.passUnretained(pending).toOpaque(),
                                      perform: action)
        pending.token = token
        return token
    }
}

final class SystemLoginItemController: LoginItemControlling {
    var isEnabled: Bool {
        SMAppService.mainApp.status == .enabled
    }

    func setEnabled(_ enabled: Bool) throws {
        if enabled {
            if SMAppService.mainApp.status != .enabled { try SMAppService.mainApp.register() }
        } else {
            if SMAppService.mainApp.status == .enabled { try SMAppService.mainApp.unregister() }
        }
    }
}
