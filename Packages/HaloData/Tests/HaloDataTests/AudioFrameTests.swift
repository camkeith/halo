import CryptoKit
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

    /// Meeting tracks are 16-bit PCM (add-meeting-capture D6): header format 2, 2 bytes a sample, so one second of
    /// one track is 32,000 bytes of samples plus the 28-byte frame overhead. Dictation keeps Float32 (format 1,
    /// 64,000 bytes a second), and both formats read back.
    @Test func meetingTracksAreSixteenBitAndBothFormatsRead() async throws {
        let fixture = StoreFixture()
        defer { fixture.remove() }
        let store = fixture.store()
        try await store.open()
        let id = try await finishedMeeting(store, at: Date(), seconds: 3)
        let recordings = try #require(try await store.meeting(id: id)).recordings
        #expect(recordings.count == 2)
        for recording in recordings {
            let file = try Data(contentsOf: audioFile(fixture.root, id: recording.id))
            #expect(file[34] == 2 && file[35] == 0)
            #expect(file.count == AudioFile.headerLength + 3 * (32_000 + AudioFile.frameOverhead))
            let expected = recording.track == .me ? sineSamples(48_000) : rampSamples(48_000)
            let samples = try await store.readSamples(recordingID: recording.id)
            #expect(samples == pcm16(expected))
            #expect(zip(samples, expected).allSatisfy { abs($0 - $1) <= 0.5 / 32_767 + 1e-7 })
        }

        let dictation = try await store.insertDictation(
            rawText: "audio", cleanedText: nil, bundleID: nil, createdAt: Date())
        let floats = sineSamples(16_000)
        let dictationID = try await store.writeRecording(
            subject: .dictation, subjectID: dictation, samples: floats, createdAt: Date())
        let dictationFile = try Data(contentsOf: audioFile(fixture.root, id: dictationID))
        #expect(dictationFile[34] == 1 && dictationFile[35] == 0)
        #expect(dictationFile.count == AudioFile.headerLength + 64_000 + AudioFile.frameOverhead)
        #expect(try await store.readSamples(recordingID: dictationID) == floats)
    }

    @Test func meetingFramesRequireTheirAuthenticatedFormat() throws {
        let url = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: url) }
        let key = SymmetricKey(size: .bits256)
        let id = UUID()
        let prefix = Data(repeating: 0, count: 4)
        let input: [Float] = [0.25, -0.5]
        let header = AudioFile.header(recordingID: id, noncePrefix: prefix, format: .int16)
        let frame = try AudioFile.frame(
            index: 0, samples: input, recordingID: id, noncePrefix: prefix, fileKey: key, format: .int16)
        for floatHeader in [
            AudioFile.header(recordingID: id, noncePrefix: prefix),
            header.prefix(34) + Data([1, 0]) + header.suffix(4),
        ] {
            try (floatHeader + frame).write(to: url)
            #expect(throws: (any Error).self) { try AudioFile.readSamples(from: url, fileKey: key) }
            #expect(
                (try? AudioFile.readCompleteFrames(from: url, fileKey: key, context: .meeting).samples.isEmpty) != false
            )
        }
    }

    @Test(arguments: [AudioFile.SampleFormat.int16, .float32])
    func redactionResealsOnlyTheIntervalAcrossAFrameBoundary(format: AudioFile.SampleFormat) throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: folder) }
        let sourceURL = folder.appending(path: "source")
        let targetURL = folder.appending(path: "target")
        let sourceID = UUID()
        let targetID = UUID()
        let sourceKey = SymmetricKey(size: .bits256)
        let targetKey = SymmetricKey(size: .bits256)
        let prefix = Data(repeating: 1, count: 4)
        let targetPrefix = Data(repeating: 2, count: 4)
        let frameSize = AudioFile.samplesPerFrame
        let samples = rampSamples(frameSize + 16)
        let source =
            try AudioFile.header(recordingID: sourceID, noncePrefix: prefix, format: format)
            + AudioFile.frame(
                index: 0, samples: Array(samples.prefix(frameSize)), recordingID: sourceID, noncePrefix: prefix,
                fileKey: sourceKey, format: format)
            + AudioFile.frame(
                index: 1, samples: Array(samples.suffix(16)), recordingID: sourceID, noncePrefix: prefix,
                fileKey: sourceKey, format: format)
        try source.write(to: sourceURL)
        try Data().write(to: targetURL)
        let sourceHandle = try FileHandle(forReadingFrom: sourceURL)
        defer { try? sourceHandle.close() }
        let targetHandle = try FileHandle(forWritingTo: targetURL)
        defer { try? targetHandle.close() }
        let range = (frameSize - 7)..<(frameSize + 3)
        #expect(
            try AudioFile.writeRedactedMeetingAudio(
                from: sourceHandle, sourceID: sourceID, sourceKey: sourceKey, frameCount: 2,
                to: targetHandle, replacementID: targetID, replacementKey: targetKey, replacementPrefix: targetPrefix,
                silencing: range) == range.count)

        var expected = try AudioFile.readSamples(from: sourceURL, fileKey: sourceKey, context: .meeting)
        for index in range { expected[index] = 0 }
        #expect(try AudioFile.readSamples(from: targetURL, fileKey: targetKey, context: .meeting) == expected)
        let verificationHandle = try FileHandle(forReadingFrom: targetURL)
        defer { try? verificationHandle.close() }
        #expect(
            try AudioFile.authenticatesFirstFrame(
                verificationHandle, id: targetID, fileKey: targetKey, interrupted: false))
        #expect(throws: StoreError.invalidAudio) {
            try AudioFile.readSamples(from: targetURL, fileKey: sourceKey, context: .meeting)
        }
        #expect(try Data(contentsOf: sourceURL) == source)
    }

    @Test(arguments: [false, true])
    func redactionRejectsACorruptOrTrailingFrame(appendByte: Bool) throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: folder) }
        let sourceURL = folder.appending(path: "source")
        let targetURL = folder.appending(path: "target")
        let sourceID = UUID()
        let key = SymmetricKey(size: .bits256)
        let prefix = Data(repeating: 1, count: 4)
        var source =
            try AudioFile.header(recordingID: sourceID, noncePrefix: prefix, format: .int16)
            + AudioFile.frame(
                index: 0, samples: [0.3, 0.6], recordingID: sourceID, noncePrefix: prefix, fileKey: key, format: .int16)
        if appendByte {
            source.append(1)
        } else {
            source[source.count - 1] ^= 1
        }
        try source.write(to: sourceURL)
        try Data().write(to: targetURL)
        let sourceHandle = try FileHandle(forReadingFrom: sourceURL)
        defer { try? sourceHandle.close() }
        let targetHandle = try FileHandle(forWritingTo: targetURL)
        defer { try? targetHandle.close() }
        #expect(throws: StoreError.invalidAudio) {
            try AudioFile.writeRedactedMeetingAudio(
                from: sourceHandle, sourceID: sourceID, sourceKey: key, frameCount: 1,
                to: targetHandle, replacementID: UUID(), replacementKey: SymmetricKey(size: .bits256),
                replacementPrefix: prefix, silencing: 0..<1)
        }
        #expect(try Data(contentsOf: sourceURL) == source)
    }

    @Test func legacyAudioCompatibility() throws {
        let url = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: url) }
        let key = SymmetricKey(data: Data(repeating: 0, count: 32))
        // Independent v1 fixtures with one frame, sealed with the original AAD.
        let floats = try #require(
            Data(
                base64Encoded:
                    "SEFMT0FGMDEBACgAAAECAwQFBgcICQoLDA0OD4A+AAABAAEAAAECAwAAAAAIAAAAGAAAABRmn3W9+G+MRUA5HDPAhj8jbNW9XSb17A=="
            ))
        try floats.write(to: url)
        #expect(try AudioFile.readSamples(from: url, fileKey: key) == [0.25, -0.5])
        #expect(try AudioFile.readCompleteFrames(from: url, fileKey: key).samples == [0.25, -0.5])
        let unboundPCM = try #require(
            Data(
                base64Encoded:
                    "SEFMT0FGMDEBACgAAAECAwQFBgcICQoLDA0OD4A+AAABAAIAAAECAwAAAAAEAAAAFAAAABRGH4sa6jEUOFQrnNCQJwfiQb9Z"))
        try unboundPCM.write(to: url)
        #expect(throws: StoreError.invalidAudio) { try AudioFile.readSamples(from: url, fileKey: key) }
        #expect(throws: StoreError.invalidAudio) { try AudioFile.readCompleteFrames(from: url, fileKey: key) }
    }

    @Test func sixteenBitClampsAndRoundTrips() {
        let samples: [Float] = [-2, -1, -0.5, 0, 0.25, 1, 3, .nan]
        let data = AudioFile.encode(samples, format: .int16)
        #expect(data.count == samples.count * 2)
        let expected: [Float] = [-1, -1, -16_384 / 32_767, 0, 8_192 / 32_767, 1, 1, 0]
        #expect(AudioFile.decode(data, format: .int16) == expected)
        #expect(AudioFile.decode(data.dropLast(), format: .int16) == nil)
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

    @Test(arguments: [1, 12, 100])
    func aTornFourthFrameKeepsTheFirstThree(bytesIntoFrame: Int) async throws {
        let fixture = StoreFixture()
        defer { fixture.remove() }
        let (url, key, samples) = try await fourFrameFile(fixture)
        let fourth = AudioFile.headerLength + 3 * AudioFile.frameLength(samples: AudioFile.samplesPerFrame)
        try truncateFile(url, to: fourth + bytesIntoFrame)
        let read = try AudioFile.readCompleteFrames(from: url, fileKey: key)
        #expect(read.samples == Array(samples.prefix(3 * AudioFile.samplesPerFrame)))
        #expect(read.tornTail)
        #expect(!read.corrupt)
        #expect(read.validLength == fourth)
        #expect(throws: (any Error).self) {
            try AudioFile.readSamples(from: url, fileKey: key)
        }
    }

    @Test func aZeroFilledTailOfTwoFramesIsTorn() async throws {
        let fixture = StoreFixture()
        defer { fixture.remove() }
        let (url, key, samples) = try await fourFrameFile(fixture)
        let third = AudioFile.headerLength + 2 * AudioFile.frameLength(samples: AudioFile.samplesPerFrame)
        let handle = try FileHandle(forWritingTo: url)
        try handle.seek(toOffset: UInt64(third))
        try handle.write(contentsOf: Data(count: 2 * AudioFile.frameLength(samples: AudioFile.samplesPerFrame)))
        try handle.close()
        let read = try AudioFile.readCompleteFrames(from: url, fileKey: key)
        #expect(read.samples == Array(samples.prefix(2 * AudioFile.samplesPerFrame)))
        #expect(read.tornTail)
        #expect(!read.corrupt)
        #expect(read.validLength == third)
    }

    @Test func aFlippedByteInFrameTwoIsCorrupt() async throws {
        let fixture = StoreFixture()
        defer { fixture.remove() }
        let (url, key, _) = try await fourFrameFile(fixture)
        let second = AudioFile.headerLength + AudioFile.frameLength(samples: AudioFile.samplesPerFrame)
        try flipByte(url, at: second + 12 + 50)
        let read = try AudioFile.readCompleteFrames(from: url, fileKey: key)
        #expect(read.corrupt)
        #expect(!read.tornTail)
    }

    @Test func anIntactFileReadsWhole() async throws {
        let fixture = StoreFixture()
        defer { fixture.remove() }
        let (url, key, samples) = try await fourFrameFile(fixture)
        let read = try AudioFile.readCompleteFrames(from: url, fileKey: key)
        #expect(read.samples == samples)
        #expect(!read.tornTail)
        #expect(!read.corrupt)
        #expect(read.validLength == fileSize(url))
    }
}

/// A finished recording of exactly four full frames, its file key and its samples.
private func fourFrameFile(_ fixture: StoreFixture) async throws -> (URL, SymmetricKey, [Float]) {
    let store = fixture.store()
    try await store.open()
    let dictation = try await store.insertDictation(
        rawText: "frames", cleanedText: nil, bundleID: nil, createdAt: Date())
    let samples = sineSamples(4 * AudioFile.samplesPerFrame)
    let id = try await store.writeRecording(
        subject: .dictation, subjectID: dictation, samples: samples, createdAt: Date())
    let wrapped = try #require(try await wrappedKey(store, recordingID: id))
    let audioKey = try #require(await fixture.keys.audioKey())
    let key = try unwrapFileKey(wrapped, audioKey: audioKey)
    await store.close()
    return (audioFile(fixture.root, id: id), key, samples)
}

private func audioFile(_ root: URL, id: String) -> URL {
    root.appending(path: "Audio/\(id).haloaudio")
}
