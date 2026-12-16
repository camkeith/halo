import Carbon.HIToolbox

/// The current text input source (add-dictation design.md D8 "Input methods"). Main actor:
/// Text Input Sources calls are made on the main thread.
@MainActor
public enum InputSourceState {
    /// True when the current input source is an input mode (`kTISTypeKeyboardInputMode`, for
    /// example Pinyin or Kotoeri): typing is never used then, because it would feed the
    /// composition.
    public static func isInputMode() -> Bool {
        guard let source = TISCopyCurrentKeyboardInputSource()?.takeRetainedValue(),
            let pointer = TISGetInputSourceProperty(source, kTISPropertyInputSourceType)
        else { return false }
        let type = Unmanaged<CFString>.fromOpaque(pointer).takeUnretainedValue() as String
        return type == kTISTypeKeyboardInputMode as String
    }
}
