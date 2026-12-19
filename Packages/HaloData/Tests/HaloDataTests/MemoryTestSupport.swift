import Foundation
import GRDB
import HaloCore

@testable import HaloData

let memoryZone = TimeZone(identifier: "America/New_York")!

/// Noon in New York on a `YYYY-MM-DD` day.
func noon(_ day: String) -> Date {
    (StoreTime.date(from: "\(day)T17:00:00Z") ?? .distantPast)
}

func on(_ day: String, _ precision: MemoryDate.Precision = .day) -> MemoryDate {
    MemoryDate(noon(day), precision, in: memoryZone)
}

extension LocalStore {
    /// Sends "Remember that <words>" in a new chat, typed by the owner unless `origin` says otherwise. `dictation`
    /// spoke it.
    func ask(
        toRemember words: String, origin: AskInputSpan.Origin? = .typed, dictation: String? = nil,
        at time: Date = askEpoch
    ) async throws -> (version: AskVersion, words: Range<Int>) {
        let text = "Remember that \(words)"
        let version = AskVersion(
            turnID: UUID().uuidString, ordinal: 1, text: text, sentAt: time, lookIn: askScope())
        let count = text.utf16.count
        let marks = origin.map { [AskInputSpan(0..<count, $0, dictationID: dictation)] } ?? []
        try await createConversation(firstVersion: version, attachments: [], at: time, origins: marks)
        return (version, "Remember that ".utf16.count..<count)
    }

    /// Saves a fact the owner typed in Ask. Returns the memory's id.
    @discardableResult
    func tell(_ words: String, since: MemoryDate? = nil, dictation: String? = nil, at time: Date = askEpoch)
        async throws -> String
    {
        let sent = try await ask(
            toRemember: words, origin: dictation == nil ? .typed : .dictated, dictation: dictation, at: time)
        return try await save(
            words, from: .asked(versionID: sent.version.id, range: sent.words), since: since, at: time)
    }

    @discardableResult
    func save(
        _ words: String, kind: MemoryKind = .fact, from origin: MemoryOrigin, since: MemoryDate? = nil,
        at time: Date = askEpoch
    ) async throws -> String {
        switch try await saveMemory(
            words, kind: kind, from: origin, since: since, confirmed: true, timeZone: memoryZone, at: time)
        {
        case .saved(let memoryID, _), .alreadySaved(let memoryID): return memoryID
        }
    }

    /// A finished call whose other speaker said `words`.
    func call(_ words: String, at time: Date = askEpoch) async throws -> String {
        let id = try await finishedMeeting(self, at: time, state: .processing)
        try await replaceSegments(
            meetingID: id, track: .others, with: [MeetingSegmentDraft(startMs: 0, endMs: 900, text: words)],
            engine: "parakeetUltra", ms: 10)
        try await setMeetingState(id: id, .done)
        return id
    }
}

func typed(_ words: String) -> [AskInputSpan] { [AskInputSpan(0..<words.utf16.count, .typed)] }
