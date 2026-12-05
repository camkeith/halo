import Foundation
import HaloCore
import Testing

@testable import HaloData

@Suite struct AudioFrameTests {
    @Test func roundTripOneSecondAndAShortFrame() async throws {
        let fixture = StoreFixture()
        defer { fixture.remove() }
        let store = fixture.store()
        try await store.open()
        let dictation = try await store.insertDictation(
            rawText: "audio", cleanedText: nil, bundleID: nil, createdAt: Date())
        let full = (0..<16_000).map { Float($0 % 17) / 17 }
        let fullID = try await store.writeRecording(
            subject: .dictation, subjectID: dictation, samples: full, createdAt: Date())
        #expect(try await store.readSamples(recordingID: fullID) == full)
        let short = (0..<100).map { Float($0) / 100 }
        let shortID = try await store.writeRecording(
            subject: .dictation, subjectID: dictation, samples: short, createdAt: Date())
        #expect(try await store.readSamples(recordingID: shortID) == short)
        let spanned = (0..<(SpeechAudioFormat.sampleRate + 100)).map { Float($0 % 17) / 17 }
        let spannedID = try await store.writeRecording(
            subject: .dictation, subjectID: dictation, samples: spanned, createdAt: Date())
        #expect(try await store.readSamples(recordingID: spannedID) == spanned)
        let raw = SpeechAudioFormat.data(from: Array(full.prefix(16)))
        let file = try Data(contentsOf: audioFile(fixture.root, id: fullID))
        #expect(file.range(of: raw) == nil)
        await #expect(throws: StoreError.invalidAudio) {
            try await store.writeRecording(subject: .dictation, subjectID: dictation, samples: [], createdAt: Date())
        }
        #expect(throws: StoreError.invalidPath) {
            try AudioFile.validateRelativePath("Audio/../../secret")
        }
    }

    @Test func protectionAndBackupFlags() async throws {
        let fixture = StoreFixture()
        defer { fixture.remove() }
        let store = fixture.store()
        try await store.open()
        let dictation = try await store.insertDictation(
            rawText: "flags", cleanedText: nil, bundleID: nil, createdAt: Date())
        _ = try await store.writeRecording(
            subject: .dictation, subjectID: dictation, samples: [0.25], createdAt: Date())
        let audio = fixture.root.appending(path: "Audio", directoryHint: .isDirectory)
        let audioValues = try audio.resourceValues(forKeys: [.isExcludedFromBackupKey])
        #expect(audioValues.isExcludedFromBackup == true)
        let files = try FileManager.default.contentsOfDirectory(at: audio, includingPropertiesForKeys: nil)
        let fileValues = try #require(files.first).resourceValues(forKeys: [.fileProtectionKey])
        if LocalStore.canApplyClassA {
            #expect(fileValues.fileProtection == .complete)
        }
        let databaseValues = try fixture.databaseURL.resourceValues(forKeys: [.isExcludedFromBackupKey])
        #expect(databaseValues.isExcludedFromBackup != true)
        let recoveryValues = try fixture.recoveryURL.resourceValues(forKeys: [.isExcludedFromBackupKey])
        #expect(recoveryValues.isExcludedFromBackup != true)
    }

    @Test func finishedAudioSurvivesAStagingPath() async throws {
        let fixture = StoreFixture()
        defer { fixture.remove() }
        let store = fixture.store()
        try await store.open()
        let dictation = try await store.insertDictation(
            rawText: "moved", cleanedText: nil, bundleID: nil, createdAt: Date())
        let samples: [Float] = [0.25, -0.5]
        let id = try await store.writeRecording(
            subject: .dictation, subjectID: dictation, samples: samples, createdAt: Date())
        let audio = fixture.root.appending(path: "Audio/\(id).haloaudio")
        #expect(FileManager.default.fileExists(atPath: audio.path))
        try await store.withWrite { db in
            try db.execute(
                sql: "UPDATE recording SET relative_path = ? WHERE id = ?",
                arguments: ["Staging/\(id).haloaudio", id]
            )
        }
        await store.close()
        let reopened = fixture.store()
        try await reopened.open()
        #expect(try await reopened.readSamples(recordingID: id) == samples)
        #expect(FileManager.default.fileExists(atPath: audio.path))
        let path = try await reopened.withDatabase { db in
            try String.fetchOne(db, sql: "SELECT relative_path FROM recording WHERE id = ?", arguments: [id])
        }
        #expect(path == "Audio/\(id).haloaudio")
    }
}

private func audioFile(_ root: URL, id: String) -> URL {
    root.appending(path: "Audio/\(id).haloaudio")
}
