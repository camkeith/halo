import FluidAudio
import HaloSpeechEngine
import Testing

@Suite struct SpeechLibraryLoggingTests {
    @Test func applyKeepsWarningsAndTurnsOffConsoleMirroring() {
        SpeechLibraryLogging.apply()
        #expect(AppLogger.minimumLevel == .warning)
        #expect(AppLogger.mirrorsToConsole == false)
    }
}
