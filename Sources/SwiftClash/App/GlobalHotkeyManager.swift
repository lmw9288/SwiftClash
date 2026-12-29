import Carbon.HIToolbox
import Foundation

private final class HotKeyCallbackBox: @unchecked Sendable {
    let onTrigger: @Sendable (UInt32) -> Void

    init(onTrigger: @escaping @Sendable (UInt32) -> Void) {
        self.onTrigger = onTrigger
    }
}

/// Registers system-wide global hotkeys via Carbon HIToolbox (requires no Accessibility permission):
///   - ID 1: ⌃⌥P — Toggle system proxy
///   - ID 2: ⌃⌥M — Cycle outbound mode (rule → global → direct → rule)
///   - ID 3: ⌃⌥S — Toggle main window
@MainActor
public final class GlobalHotkeyManager {
    private static let signature: OSType = 0x5357434C // 'SWCL'

    private var eventHandler: EventHandlerRef?
    private var hotKeyRefs: [EventHotKeyRef] = []
    private var callbackBox: HotKeyCallbackBox?

    public init() {}

    public func register(
        onToggleSystemProxy: @escaping @MainActor @Sendable () -> Void,
        onCycleMode: @escaping @MainActor @Sendable () -> Void,
        onToggleWindow: @escaping @MainActor @Sendable () -> Void
    ) {
        unregisterAll()

        let box = HotKeyCallbackBox { id in
            Task { @MainActor in
                switch id {
                case 1: onToggleSystemProxy()
                case 2: onCycleMode()
                case 3: onToggleWindow()
                default: break
                }
            }
        }
        self.callbackBox = box

        var eventType = EventTypeSpec(
            eventClass: OSType(kEventClassKeyboard),
            eventKind: UInt32(kEventHotKeyPressed)
        )

        let userData = Unmanaged.passUnretained(box).toOpaque()
        var handlerRef: EventHandlerRef?
        let installStatus = InstallEventHandler(
            GetApplicationEventTarget(),
            { _, event, userData in
                guard let event, let userData else { return OSStatus(eventNotHandledErr) }
                var hotKeyID = EventHotKeyID()
                let status = GetEventParameter(
                    event,
                    EventParamName(kEventParamDirectObject),
                    EventParamType(typeEventHotKeyID),
                    nil,
                    MemoryLayout<EventHotKeyID>.size,
                    nil,
                    &hotKeyID
                )
                guard status == noErr, hotKeyID.signature == GlobalHotkeyManager.signature else {
                    return OSStatus(eventNotHandledErr)
                }
                let callback = Unmanaged<HotKeyCallbackBox>.fromOpaque(userData).takeUnretainedValue()
                callback.onTrigger(hotKeyID.id)
                return noErr
            },
            1,
            &eventType,
            userData,
            &handlerRef
        )
        guard installStatus == noErr else {
            self.callbackBox = nil
            return
        }
        self.eventHandler = handlerRef

        let modifiers = UInt32(controlKey | optionKey)
        let bindings: [(id: UInt32, keyCode: UInt32)] = [
            (1, UInt32(kVK_ANSI_P)),
            (2, UInt32(kVK_ANSI_M)),
            (3, UInt32(kVK_ANSI_S))
        ]

        for binding in bindings {
            var ref: EventHotKeyRef?
            let hotKeyID = EventHotKeyID(signature: Self.signature, id: binding.id)
            let status = RegisterEventHotKey(
                binding.keyCode,
                modifiers,
                hotKeyID,
                GetApplicationEventTarget(),
                0,
                &ref
            )
            if status == noErr, let ref {
                hotKeyRefs.append(ref)
            }
        }
    }

    public func unregisterAll() {
        for ref in hotKeyRefs {
            UnregisterEventHotKey(ref)
        }
        hotKeyRefs.removeAll()
        if let handler = eventHandler {
            RemoveEventHandler(handler)
            eventHandler = nil
        }
        callbackBox = nil
    }
}
