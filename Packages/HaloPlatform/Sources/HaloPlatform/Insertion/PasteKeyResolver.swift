import Carbon.HIToolbox
import CoreGraphics
import Foundation

/// Finds the key that types "v" with Command held in a keyboard layout (add-dictation design.md
/// D8, paste step 3). Key code 9 is never assumed: Dvorak gives 47, Turkish F gives 8, and
/// Dvorak with QWERTY Command gives 9. `current()` caches its answer until the selected input
/// source changes. Main actor: Text Input Sources calls are made on the main thread.
@MainActor
public final class PasteKeyResolver {
    private var resolved = false
    private var cached: CGKeyCode?
    private var observer: (any NSObjectProtocol)?

    public init() {
        observer = DistributedNotificationCenter.default().addObserver(
            forName: Notification.Name(kTISNotifySelectedKeyboardInputSourceChanged as String),
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.resolved = false }
        }
    }

    isolated deinit {
        if let observer { DistributedNotificationCenter.default().removeObserver(observer) }
    }

    /// The Command-V key code for the current layout, falling back to the current ASCII-capable
    /// layout when the current source has no layout data; nil when no key types "v".
    public func current() -> CGKeyCode? {
        if resolved { return cached }
        let data =
            Self.layoutData(TISCopyCurrentKeyboardLayoutInputSource()?.takeRetainedValue())
            ?? Self.layoutData(TISCopyCurrentASCIICapableKeyboardLayoutInputSource()?.takeRetainedValue())
        cached = data.flatMap(Self.keyCode(layoutData:))
        resolved = true
        return cached
    }

    /// The ids of every installed keyboard layout, selected or not.
    public static func installedLayoutIDs() -> [String] {
        installedSources([kTISPropertyInputSourceType as String: kTISTypeKeyboardLayout as String])
            .compactMap { stringProperty($0, kTISPropertyInputSourceID) }
    }

    /// The Command-V key code of the installed layout with this id, without selecting it; nil
    /// when the layout is not installed or no key types "v".
    public static func keyCode(inputSourceID: String) -> CGKeyCode? {
        installedSources([kTISPropertyInputSourceID as String: inputSourceID])
            .lazy.compactMap { layoutData($0) }.first
            .flatMap(keyCode(layoutData:))
    }

    /// Pure: the lowest key code whose `UCKeyTranslate` with Command held gives "v", from a
    /// layout's `kTISPropertyUnicodeKeyLayoutData`.
    public nonisolated static func keyCode(layoutData: Data) -> CGKeyCode? {
        layoutData.withUnsafeBytes { raw -> CGKeyCode? in
            guard let base = raw.baseAddress, raw.count > 0 else { return nil }
            let layout = base.assumingMemoryBound(to: UCKeyboardLayout.self)
            let command = UInt32((cmdKey >> 8) & 0xFF)
            let keyboardType = UInt32(LMGetKbdType())
            for keyCode in UInt16(0)..<128 {
                var deadKeyState: UInt32 = 0
                var length = 0
                var characters = [UniChar](repeating: 0, count: 4)
                let status = UCKeyTranslate(
                    layout, keyCode, UInt16(kUCKeyActionDown), command, keyboardType,
                    OptionBits(kUCKeyTranslateNoDeadKeysMask), &deadKeyState, characters.count, &length,
                    &characters)
                if status == noErr, length == 1, characters[0] == UniChar(UInt8(ascii: "v")) {
                    return CGKeyCode(keyCode)
                }
            }
            return nil
        }
    }

    private static func installedSources(_ properties: [String: String]) -> [TISInputSource] {
        guard let list = TISCreateInputSourceList(properties as CFDictionary, true)?.takeRetainedValue() else {
            return []
        }
        return (list as? [TISInputSource]) ?? []
    }

    private static func layoutData(_ source: TISInputSource?) -> Data? {
        guard let source, let pointer = TISGetInputSourceProperty(source, kTISPropertyUnicodeKeyLayoutData) else {
            return nil
        }
        return Unmanaged<CFData>.fromOpaque(pointer).takeUnretainedValue() as Data
    }

    private static func stringProperty(_ source: TISInputSource, _ key: CFString) -> String? {
        guard let pointer = TISGetInputSourceProperty(source, key) else { return nil }
        return Unmanaged<CFString>.fromOpaque(pointer).takeUnretainedValue() as String
    }
}
