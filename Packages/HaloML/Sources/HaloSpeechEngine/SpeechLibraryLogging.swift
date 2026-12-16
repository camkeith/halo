import FluidAudio

/// FluidAudio's logging policy (add-speech-service D9). Its Debug builds mirror every level to stderr, and its debug
/// lines can contain transcript text, so the service keeps warnings and above, in the unified log only. Call before
/// anything touches FluidAudio.
public enum SpeechLibraryLogging {
    public static func apply() {
        AppLogger.minimumLevel = .warning
        AppLogger.mirrorsToConsole = false
    }
}
