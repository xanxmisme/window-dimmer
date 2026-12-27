import Carbon.HIToolbox
import Testing
@testable import WindowDimmerCore

@Suite("HotKeyCatalog & Bindings Tests")
struct HotKeyDefinitionTests {
    @Test("defaultBindings include required Control+Command+- and Control+Command++ mappings")
    func defaultBindingsIncludeRequiredShortcuts() {
        let bindings = HotKeyCatalog.defaultBindings
        let ctrlCmd = UInt32(controlKey | cmdKey)
        let ctrlCmdShift = UInt32(controlKey | cmdKey | shiftKey)

        // Dim more (Control + Command + -)
        #expect(bindings.contains {
            $0.action == .dimMore && $0.keyCode == UInt32(kVK_ANSI_Minus) && $0.carbonModifiers == ctrlCmd
        })
        #expect(bindings.contains {
            $0.action == .dimMore && $0.keyCode == UInt32(kVK_ANSI_KeypadMinus) && $0.carbonModifiers == ctrlCmd
        })

        // Dim less (Control + Command + + / = and Keypad +)
        #expect(bindings.contains {
            $0.action == .dimLess && $0.keyCode == UInt32(kVK_ANSI_Equal) && $0.carbonModifiers == ctrlCmd
        })
        #expect(bindings.contains {
            $0.action == .dimLess && $0.keyCode == UInt32(kVK_ANSI_Equal) && $0.carbonModifiers == ctrlCmdShift
        })
        #expect(bindings.contains {
            $0.action == .dimLess && $0.keyCode == UInt32(kVK_ANSI_KeypadPlus) && $0.carbonModifiers == ctrlCmd
        })

        // Optional toggle dimming (Control + Command + 0)
        #expect(bindings.contains {
            $0.action == .toggleDim && $0.keyCode == UInt32(kVK_ANSI_0) && $0.carbonModifiers == ctrlCmd
        })
    }

    @Test("All binding IDs are unique and reverse lookup matches action")
    func uniqueIDsAndReverseLookup() {
        let bindings = HotKeyCatalog.defaultBindings
        let ids = bindings.map(\.id)
        #expect(Set(ids).count == ids.count)

        for binding in bindings {
            #expect(HotKeyCatalog.action(forBindingID: binding.id) == binding.action)
            #expect(!binding.displayLabel.isEmpty)
        }

        #expect(HotKeyCatalog.action(forBindingID: 99_999) == nil)
        #expect(HotKeyCatalog.signature == 0x5744494D)
    }
}
