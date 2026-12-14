import Foundation
import IOKit
import IOKit.hid

/// The keyboards attached to this Mac, read from IORegistry properties only, so onboarding can
/// start a first-time user on a key their keyboard has (add-onboarding-shortcuts D20). It never
/// opens a device, so it needs no Input Monitoring.
public enum KeyboardInventory {
    /// Apple's USB vendor id.
    public static let appleUSBVendor = 0x05AC
    /// Apple's Bluetooth vendor id.
    public static let appleBluetoothVendor = 0x004C

    /// One attached keyboard, as the properties the starting key needs.
    public struct Keyboard: Sendable, Equatable {
        public var vendorID: Int?
        public var transport: String?
        public var builtIn: Bool

        public init(vendorID: Int?, transport: String?, builtIn: Bool) {
            self.vendorID = vendorID
            self.transport = transport
            self.builtIn = builtIn
        }
    }

    /// The HID keyboards (generic desktop page 1, usage 6) in the IORegistry.
    public static func attached() -> [Keyboard] {
        guard let matching = IOServiceMatching(kIOHIDDeviceKey) as NSMutableDictionary? else { return [] }
        matching[kIOHIDPrimaryUsagePageKey] = kHIDPage_GenericDesktop
        matching[kIOHIDPrimaryUsageKey] = kHIDUsage_GD_Keyboard
        var iterator: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, matching, &iterator) == KERN_SUCCESS else {
            return []
        }
        defer { IOObjectRelease(iterator) }
        var keyboards: [Keyboard] = []
        while case let service = IOIteratorNext(iterator), service != 0 {
            defer { IOObjectRelease(service) }
            keyboards.append(
                Keyboard(
                    vendorID: property(service, kIOHIDVendorIDKey) as? Int,
                    transport: property(service, kIOHIDTransportKey) as? String,
                    builtIn: property(service, kIOHIDBuiltInKey) as? Bool ?? false))
        }
        return keyboards
    }

    /// Whether a keyboard with an Fn key is attached: true for a built-in keyboard or an Apple
    /// keyboard, false when keyboards are listed and none qualifies, nil when none is listed.
    public static func hasFnKeyboard(_ keyboards: [Keyboard]) -> Bool? {
        guard !keyboards.isEmpty else { return nil }
        return keyboards.contains { keyboard in
            keyboard.builtIn || keyboard.vendorID == appleUSBVendor || keyboard.vendorID == appleBluetoothVendor
        }
    }

    private static func property(_ service: io_object_t, _ key: String) -> Any? {
        IORegistryEntryCreateCFProperty(service, key as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue()
    }
}

extension DictationKey {
    /// The key a first run starts on (D20): Control and Option when the Globe key acts or no
    /// keyboard with an Fn key is attached (`hasFnKeyboard == false`); Fn otherwise, including
    /// when no keyboard is listed.
    public static func starting(globeActs: Bool, hasFnKeyboard: Bool?) -> DictationKey {
        globeActs || hasFnKeyboard == false ? .controlOption : .fn
    }
}
