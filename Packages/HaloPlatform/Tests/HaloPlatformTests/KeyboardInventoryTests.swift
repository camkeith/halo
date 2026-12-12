import HaloPlatform
import Testing

/// Fixed keyboard lists only: no test reads the IORegistry (add-onboarding-shortcuts D20).
struct KeyboardInventoryTests {
    private typealias Keyboard = KeyboardInventory.Keyboard

    private static let builtIn = Keyboard(vendorID: 0x05AC, transport: "FIFO", builtIn: true)
    private static let appleUSB = Keyboard(vendorID: 0x05AC, transport: "USB", builtIn: false)
    private static let appleBluetooth = Keyboard(vendorID: 0x004C, transport: "Bluetooth", builtIn: false)
    private static let thirdParty = Keyboard(vendorID: 0x046D, transport: "USB", builtIn: false)
    private static let unknownVendor = Keyboard(vendorID: nil, transport: nil, builtIn: false)

    @Test func noKeyboardListedIsUnknown() {
        #expect(KeyboardInventory.hasFnKeyboard([]) == nil)
    }

    @Test func builtInKeyboardHasFn() {
        #expect(KeyboardInventory.hasFnKeyboard([Self.builtIn]) == true)
        // A MacBook with an external third-party keyboard still has its built-in Fn key.
        #expect(KeyboardInventory.hasFnKeyboard([Self.thirdParty, Self.builtIn]) == true)
        // Built-in wins whatever the vendor reads.
        #expect(KeyboardInventory.hasFnKeyboard([Keyboard(vendorID: nil, transport: nil, builtIn: true)]) == true)
    }

    @Test func appleVendorsHaveFn() {
        #expect(KeyboardInventory.hasFnKeyboard([Self.appleUSB]) == true)
        #expect(KeyboardInventory.hasFnKeyboard([Self.appleBluetooth]) == true)
        #expect(KeyboardInventory.hasFnKeyboard([Self.thirdParty, Self.appleBluetooth]) == true)
    }

    @Test func onlyThirdPartyKeyboardsHaveNoFn() {
        #expect(KeyboardInventory.hasFnKeyboard([Self.thirdParty]) == false)
        #expect(KeyboardInventory.hasFnKeyboard([Self.thirdParty, Self.unknownVendor]) == false)
    }

    @Test(arguments: [
        // (globeActs, hasFnKeyboard, expected)
        (false, Bool?.none, DictationKey.fn),
        (false, true, .fn),
        (false, false, .controlOption),
        (true, nil, .controlOption),
        (true, true, .controlOption),
        (true, false, .controlOption),
    ])
    func startingKey(_ c: (Bool, Bool?, DictationKey)) {
        #expect(DictationKey.starting(globeActs: c.0, hasFnKeyboard: c.1) == c.2)
    }
}
