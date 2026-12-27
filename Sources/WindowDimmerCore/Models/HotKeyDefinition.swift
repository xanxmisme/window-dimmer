import Carbon.HIToolbox

public enum HotKeyAction: UInt32, Sendable, CaseIterable, Codable {
    case dimMore = 1      // Control + Command + -  (lower brightness / dim further)
    case dimLess = 2      // Control + Command + +  (raise brightness / lighten)
    case toggleDim = 3    // Optional: Control + Command + 0 (toggle dimming on/off for active window)
}

public struct HotKeyBinding: Sendable, Equatable, Hashable {
    public let id: UInt32
    public let action: HotKeyAction
    public let keyCode: UInt32
    public let carbonModifiers: UInt32
    public let displayLabel: String

    public init(
        id: UInt32,
        action: HotKeyAction,
        keyCode: UInt32,
        carbonModifiers: UInt32,
        displayLabel: String
    ) {
        self.id = id
        self.action = action
        self.keyCode = keyCode
        self.carbonModifiers = carbonModifiers
        self.displayLabel = displayLabel
    }
}

public enum HotKeyCatalog: Sendable {
    /// Four-char signature 'WDIM' (0x5744494D)
    public static let signature: OSType = 0x5744494D

    /// All bindings to register via Carbon `RegisterEventHotKey`:
    /// - `.dimMore`: `kVK_ANSI_Minus` (27) with `controlKey | cmdKey`, plus `kVK_ANSI_KeypadMinus` (78) with `controlKey | cmdKey`.
    /// - `.dimLess`: `kVK_ANSI_Equal` (24) with `controlKey | cmdKey`, `kVK_ANSI_Equal` (24) with `controlKey | cmdKey | shiftKey`, and `kVK_ANSI_KeypadPlus` (69) with `controlKey | cmdKey`.
    /// - `.toggleDim` (optional): `kVK_ANSI_0` (29) with `controlKey | cmdKey`.
    public static let defaultBindings: [HotKeyBinding] = [
        HotKeyBinding(
            id: 1,
            action: .dimMore,
            keyCode: UInt32(kVK_ANSI_Minus),
            carbonModifiers: UInt32(controlKey | cmdKey),
            displayLabel: "⌃⌘-"
        ),
        HotKeyBinding(
            id: 2,
            action: .dimMore,
            keyCode: UInt32(kVK_ANSI_KeypadMinus),
            carbonModifiers: UInt32(controlKey | cmdKey),
            displayLabel: "⌃⌘Keypad -"
        ),
        HotKeyBinding(
            id: 3,
            action: .dimLess,
            keyCode: UInt32(kVK_ANSI_Equal),
            carbonModifiers: UInt32(controlKey | cmdKey),
            displayLabel: "⌃⌘="
        ),
        HotKeyBinding(
            id: 4,
            action: .dimLess,
            keyCode: UInt32(kVK_ANSI_Equal),
            carbonModifiers: UInt32(controlKey | cmdKey | shiftKey),
            displayLabel: "⌃⌘+"
        ),
        HotKeyBinding(
            id: 5,
            action: .dimLess,
            keyCode: UInt32(kVK_ANSI_KeypadPlus),
            carbonModifiers: UInt32(controlKey | cmdKey),
            displayLabel: "⌃⌘Keypad +"
        ),
        HotKeyBinding(
            id: 6,
            action: .toggleDim,
            keyCode: UInt32(kVK_ANSI_0),
            carbonModifiers: UInt32(controlKey | cmdKey),
            displayLabel: "⌃⌘0"
        ),
    ]

    public static func action(forBindingID id: UInt32) -> HotKeyAction? {
        defaultBindings.first(where: { $0.id == id })?.action
    }
}
