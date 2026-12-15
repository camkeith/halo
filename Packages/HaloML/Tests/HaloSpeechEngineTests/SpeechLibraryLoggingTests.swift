import FluidAudio
import Foundation
import HaloSpeechEngine
import Testing

@Suite struct SpeechLibraryLoggingTests {
    @Test func applyKeepsWarningsAndTurnsOffConsoleMirroring() {
        SpeechLibraryLogging.apply()
        #expect(AppLogger.minimumLevel == .warning)
        #expect(AppLogger.mirrorsToConsole == false)
    }

    @Test func realModelHarnessDoesNotWriteToStandardError() throws {
        // Check the opt-in harness without loading models or redirecting process-wide test output.
        let harness = URL(filePath: #filePath).deletingLastPathComponent().appending(path: "RealModelTests.swift")
        let source = try String(contentsOf: harness, encoding: .utf8)
        let writesToStandardError = source.contains("FileHandle.standardError")
        #expect(!writesToStandardError, "The real-model harness must not emit timing to stderr.")
    }
}
