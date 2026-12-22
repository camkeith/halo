import CryptoKit
import Foundation
import GRDB
import HaloCore
import Testing

@testable import HaloData

struct StoreFixture {
    let support: URL
    let root: URL
    let keys: MemoryKeyStore

    init(bundleIdentifier: String = "io.github.camkeith.halo.dev") {
        support = FileManager.default.temporaryDirectory.appending(
            path: "halo-data-\(UUID().uuidString)", directoryHint: .isDirectory)
        root = StoreLocation.root(applicationSupport: support, bundleIdentifier: bundleIdentifier)
        keys = MemoryKeyStore()
    }

    func store() -> LocalStore {
        LocalStore(root: root, keys: keys)
    }

    func remove() {
        try? FileManager.default.removeItem(at: support)
    }

    var databaseURL: URL { root.appending(path: "halo.db") }
    var recoveryURL: URL { root.appending(path: "recovery.bin") }
}

func decryptedPages(_ store: LocalStore) async throws -> [Data] {
    try await store.withDatabase { db in
        try Data.fetchAll(db, sql: "SELECT data FROM sqlite_dbpage WHERE schema = 'main'")
    }
}

func contains(_ needle: Data, in pages: [Data]) -> Bool {
    pages.contains { $0.range(of: needle) != nil }
}

func mode(of url: URL) -> Int {
    let attributes = try? FileManager.default.attributesOfItem(atPath: url.path)
    return (attributes?[.posixPermissions] as? NSNumber)?.intValue ?? -1
}

func repoRoot() -> URL {
    var url = URL(filePath: #filePath).deletingLastPathComponent()
    while url.path != "/" {
        if FileManager.default.fileExists(atPath: url.appending(path: "project.yml").path) { return url }
        url.deleteLastPathComponent()
    }
    return URL(filePath: #filePath)
}

enum RawKeyLiteral {
    static func make(_ key: Data, quoted: Bool) -> Data {
        var buffer = Data(count: quoted ? 67 : 66)
        buffer[0] = UInt8(ascii: "x")
        buffer[1] = UInt8(ascii: "'")
        let digits = Array("0123456789abcdef".utf8)
        for index in 0..<32 {
            let byte = key[index]
            buffer[2 + index * 2] = digits[Int(byte >> 4)]
            buffer[3 + index * 2] = digits[Int(byte & 0x0F)]
        }
        if quoted { buffer[66] = UInt8(ascii: "'") }
        return buffer
    }
}

/// A 440 Hz tone at 16 kHz. Float32 values round-trip exactly through the frame format.
func sineSamples(_ count: Int) -> [Float] {
    (0..<count).map { Float(sin(Double($0) * 2 * Double.pi * 440 / 16_000)) * 0.5 }
}

func fileSize(_ url: URL) -> Int {
    let attributes = try? FileManager.default.attributesOfItem(atPath: url.path)
    return (attributes?[.size] as? NSNumber)?.intValue ?? -1
}

/// Every regular file under `directory`, recursively.
func regularFiles(under directory: URL) -> [URL] {
    let keys: [URLResourceKey] = [.isRegularFileKey]
    guard let enumerator = FileManager.default.enumerator(at: directory, includingPropertiesForKeys: keys) else {
        return []
    }
    return enumerator.compactMap { $0 as? URL }.filter {
        (try? $0.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true
    }
}

/// Opens a recording's wrapped file key with the audio key, as `LocalStore` does.
func unwrapFileKey(_ wrapped: Data, audioKey: Data) throws -> SymmetricKey {
    guard wrapped.first == 1 else { throw StoreError.invalidAudio }
    let box = try AES.GCM.SealedBox(combined: wrapped.dropFirst())
    return SymmetricKey(data: try AES.GCM.open(box, using: SymmetricKey(data: audioKey)))
}

func wrappedKey(_ store: LocalStore, recordingID: String) async throws -> Data? {
    try await store.withDatabase { db in
        try Data.fetchOne(db, sql: "SELECT wrapped_file_key FROM recording WHERE id = ?", arguments: [recordingID])
    }
}

func appendInChunks(_ store: LocalStore, id: UUID, samples: [Float], chunk: Int = 1_600) async throws {
    var offset = 0
    while offset < samples.count {
        let end = min(offset + chunk, samples.count)
        try await store.appendJournal(id: id, samples: Array(samples[offset..<end]))
        offset = end
    }
}

func beginJournal(_ store: LocalStore, id: UUID, at date: Date = Date()) async throws {
    try await store.beginDictationJournal(
        id: id, createdAt: date, language: "en", mode: "pushToTalk", appName: "Notes", bundleID: "com.apple.Notes",
        expiresAt: date.addingTimeInterval(30 * 86_400), audioExpiresAt: nil)
}

func textFields(_ raw: String, engine: String = "parakeetUltra") -> DictationTextFields {
    DictationTextFields(
        rawText: raw, engine: engine, language: "en", audioMilliseconds: nil, decodeMilliseconds: 120)
}

func flipByte(_ url: URL, at offset: Int) throws {
    var data = try Data(contentsOf: url)
    data[offset] ^= 0xFF
    try data.write(to: url)
}

func truncateFile(_ url: URL, to length: Int) throws {
    let handle = try FileHandle(forWritingTo: url)
    try handle.truncate(atOffset: UInt64(length))
    try handle.close()
}

// MARK: Meetings (add-meeting-capture)

/// A `recording` meeting with fixed fixture fields.
func startMeeting(
    _ store: LocalStore, at date: Date = Date(), title: String? = nil, inPerson: Bool = false
) async throws -> String {
    try await store.createMeeting(
        createdAt: date, title: title, sourceApp: "Zoom", inPerson: inPerson, language: "en",
        calendarSeriesKey: nil, occurrenceDate: nil)
}

func appendMeetingInChunks(
    _ store: LocalStore, id: String, track: MeetingTrack, samples: [Float], chunk: Int = 1_600
) async throws {
    var offset = 0
    while offset < samples.count {
        let end = min(offset + chunk, samples.count)
        try await store.appendMeetingAudio(id: id, track: track, samples: Array(samples[offset..<end]))
        offset = end
    }
}

/// A second fixture that differs from `sineSamples` at every index, so a mixed-up track fails byte comparison.
/// `samples` as a meeting track stores them: 16-bit PCM, read back (add-meeting-capture D6).
func pcm16(_ samples: [Float]) -> [Float] {
    AudioFile.decode(AudioFile.encode(samples, format: .int16), format: .int16) ?? []
}

func rampSamples(_ count: Int) -> [Float] {
    (0..<count).map { Float($0 % 1_000) / 1_000 - 0.75 }
}

/// A meeting with `seconds` of audio on both tracks, finished and in `state`.
func finishedMeeting(
    _ store: LocalStore, at date: Date, seconds: Int = 1, title: String? = nil, state: MeetingState = .done,
    audioExpiresAt: Date? = nil
) async throws -> String {
    let id = try await startMeeting(store, at: date, title: title)
    for track in MeetingTrack.allCases {
        try await store.beginMeetingJournal(
            id: id, track: track, startOffsetMs: 0, createdAt: date, audioExpiresAt: audioExpiresAt)
        try await store.appendMeetingAudio(
            id: id, track: track, samples: track == .me ? sineSamples(seconds * 16_000) : rampSamples(seconds * 16_000))
        try await store.finishMeetingJournal(id: id, track: track)
    }
    try await store.setMeetingState(
        id: id, state, endedAt: date.addingTimeInterval(TimeInterval(seconds)), durationMs: seconds * 1_000)
    return id
}

func meetingDate(_ text: String) throws -> Date {
    try #require(StoreTime.date(from: text))
}

// MARK: Conversations (add-always-on)

/// Journals one piece of a conversation that is recording, `offset` seconds after its first sample.
func heardPiece(
    _ store: LocalStore, _ id: String, at offset: Int = 0, samples: [Float], createdAt: Date = Date(),
    audioExpiresAt: Date? = nil, finish: Bool = true
) async throws {
    try await store.beginMeetingJournal(
        id: id, track: .me, startOffsetMs: offset * 1_000, createdAt: createdAt, audioExpiresAt: audioExpiresAt)
    if !samples.isEmpty { try await store.appendMeetingAudio(id: id, track: .me, samples: samples) }
    if finish { try await store.finishMeetingJournal(id: id, track: .me) }
}

/// What the final pass hands the store for a conversation. `read` is what the pass had read, when that is not what the
/// library holds now.
func heardWords(
    _ store: LocalStore, _ id: String, _ lines: [(start: Int, end: Int, text: String)],
    redactionGeneration: Int? = nil, read: [MeetingRecordingInfo]? = nil
) async throws {
    let transcript = MeetingTranscript(
        segments: lines.map {
            LiveTranscriptSegment(startMilliseconds: $0.start, endMilliseconds: $0.end, text: $0.text)
        }, engine: .ultra, audioMilliseconds: 1_000, decodeMilliseconds: 10)
    let current = try await store.meeting(id: id)?.redactionGeneration
    try await store.commitFinalTranscript(
        id: id, tracks: [.me: transcript], redactionGeneration: redactionGeneration ?? current ?? 0, read: read)
}

/// A conversation that ended after `seconds`: `done` with `words` in its first second, or `processing` without.
func finishedHeard(
    _ store: LocalStore, at date: Date = Date(), seconds: Int = 1, words: String? = nil, textExpiresAt: Date? = nil,
    audioExpiresAt: Date? = nil
) async throws -> String {
    let id = try await store.createHeard(startedAt: date, language: "en", textExpiresAt: textExpiresAt)
    try await heardPiece(
        store, id, samples: sineSamples(seconds * 16_000), createdAt: date, audioExpiresAt: audioExpiresAt)
    try await store.finishHeard(id: id, endedAt: date.addingTimeInterval(TimeInterval(seconds)))
    if let words { try await heardWords(store, id, [(0, 900, words)]) }
    return id
}
