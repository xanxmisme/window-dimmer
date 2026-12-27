import Carbon.HIToolbox
import Foundation
import WindowDimmerCore

@MainActor
public final class CarbonHotKeyService: HotKeyRegistering {
    public var onHotKey: (@MainActor (HotKeyAction) -> Void)?

    private var hotKeyRefs: [UInt32: EventHotKeyRef] = [:]
    private var eventHandlerRef: EventHandlerRef?

    public init() {}

    @discardableResult
    public func registerDefaults() -> Bool {
        unregisterAll()

        var eventSpec = EventTypeSpec(
            eventClass: OSType(kEventClassKeyboard),
            eventKind: UInt32(kEventHotKeyPressed)
        )

        var handlerRef: EventHandlerRef?
        let refcon = Unmanaged.passUnretained(self).toOpaque()
        let installStatus = InstallEventHandler(
            GetEventDispatcherTarget(),
            carbonHotKeyHandler,
            1,
            &eventSpec,
            refcon,
            &handlerRef
        )

        guard installStatus == noErr, let installedHandler = handlerRef else {
            return false
        }
        eventHandlerRef = installedHandler

        var registeredActions: Set<HotKeyAction> = []

        for binding in HotKeyCatalog.defaultBindings {
            let hotKeyID = EventHotKeyID(
                signature: HotKeyCatalog.signature,
                id: binding.id
            )
            var hotKeyRef: EventHotKeyRef?
            let registerStatus = RegisterEventHotKey(
                binding.keyCode,
                binding.carbonModifiers,
                hotKeyID,
                GetEventDispatcherTarget(),
                0,
                &hotKeyRef
            )

            if registerStatus == noErr, let ref = hotKeyRef {
                hotKeyRefs[binding.id] = ref
                registeredActions.insert(binding.action)
            }
        }

        return registeredActions.contains(.dimMore) && registeredActions.contains(.dimLess)
    }

    public func unregisterAll() {
        for ref in hotKeyRefs.values {
            UnregisterEventHotKey(ref)
        }
        hotKeyRefs.removeAll()

        if let handler = eventHandlerRef {
            RemoveEventHandler(handler)
            eventHandlerRef = nil
        }
    }

    fileprivate func dispatchHotKeyAction(_ action: HotKeyAction) -> OSStatus {
        onHotKey?(action)
        return noErr
    }
}

private let carbonHotKeyHandler: EventHandlerUPP = { _, event, userData in
    guard let userData, let event else {
        return OSStatus(eventNotHandledErr)
    }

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

    guard status == noErr,
          hotKeyID.signature == HotKeyCatalog.signature,
          let action = HotKeyCatalog.action(forBindingID: hotKeyID.id)
    else {
        return OSStatus(eventNotHandledErr)
    }

    let service = Unmanaged<CarbonHotKeyService>.fromOpaque(userData).takeUnretainedValue()
    return MainActor.assumeIsolated {
        service.dispatchHotKeyAction(action)
    }
}
