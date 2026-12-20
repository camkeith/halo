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
        let count = text.utf16.count
        let marks = origin.map { [AskInputSpan(0..<count, $0, dictationID: dictation)] } ?? []
        let version = AskVersion(
            turnID: UUID().uuidString, ordinal: 1, text: text, origins: marks, sentAt: time, lookIn: askScope())
        try await createConversation(firstVersion: version, attachments: [], at: time)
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

extension LocalStore {
    func setForgetStep(_ step: (@Sendable (ForgetStep) throws -> Void)?) { afterForgetStep = step }

    func stopForget(at stop: ForgetStep) {
        setForgetStep { step in if step == stop { throw StoreError.diskFull } }
    }

    /// A finished dictation that is still in the dictation journal. One that is not `settled` cannot leave it yet.
    func journaledDictation(_ text: String, settled: Bool = true) async throws -> String {
        let session = UUID()
        try await beginJournal(self, id: session, at: askEpoch)
        try await appendInChunks(self, id: session, samples: sineSamples(16_000))
        try await finishDictationJournal(id: session, text: textFields(text))
        if settled { try await setDictationOutcome(id: session, .inserted, fieldGroupID: nil) }
        return LocalStore.key(session)
    }

    /// Forgets with the boxes as the question shows them first, apart from those named here.
    @discardableResult
    func forgetMemory(
        _ question: MemoryForgetQuestion, eraseDictation: Bool, removeEarlier: Bool? = nil, deleteFiles: Bool? = nil,
        onCommit: (@MainActor @Sendable (MemoryForgetReport) -> Void)? = nil
    ) async throws -> Bool {
        var choices = question.startingChoices
        for (choice, isOn) in [
            (MemoryForgetChoice.dictations, eraseDictation), (.ownEarlier, removeEarlier),
            (.haloEarlier, removeEarlier), (.files, deleteFiles),
        ] {
            guard let isOn else { continue }
            if isOn { choices.insert(choice) } else { choices.remove(choice) }
        }
        return try await forgetMemory(question, choices: choices, onCommit: onCommit)
    }

    /// Asks, then forgets as the owner would with the question just shown.
    @discardableResult
    func forget(
        _ id: String, version: String? = nil, eraseDictation: Bool = true,
        onCommit: (@MainActor @Sendable (MemoryForgetReport) -> Void)? = nil
    ) async throws -> Bool {
        let question = try await memoryForgetQuestion(id: id, version: version)
        return try await forgetMemory(question, eraseDictation: eraseDictation, onCommit: onCommit)
    }

    /// The open version's id.
    func openVersion(_ id: String) async throws -> String {
        guard let open = try await memories().first(where: { $0.memoryID == id }) else { throw MemoryError.notFound }
        return open.id
    }

    // Edits as a window that shows the current version would make them.

    @discardableResult
    func changeMemory(
        id: String, to words: String, kind: MemoryKind? = nil, marks: [AskInputSpan], on day: MemoryDate?,
        timeZone: TimeZone = .current, at time: Date
    ) async throws -> String {
        try await changeMemory(
            version: try await openVersion(id), to: words, kind: kind, marks: marks, on: day, timeZone: timeZone,
            at: time)
    }

    @discardableResult
    func correctMemory(id: String, to words: String, kind: MemoryKind? = nil, marks: [AskInputSpan], at time: Date)
        async throws -> String
    {
        try await correctMemory(
            version: try await openVersion(id), to: words, kind: kind, marks: marks, at: time)
    }

    @discardableResult
    func setMemoryKind(id: String, _ kind: MemoryKind, at time: Date) async throws -> String {
        try await setMemoryKind(version: try await openVersion(id), kind, at: time)
    }

    @discardableResult
    func endMemory(id: String, on day: MemoryDate, at time: Date) async throws -> String {
        try await endMemory(version: try await openVersion(id), on: day, at: time)
    }

    /// Adds a question whose finished answer read `memories`, after `parent` or in a new chat. `cites` quotes the words
    /// in its source card.
    @discardableResult
    func answer(
        _ text: String, reading memories: [String] = [], cites: String? = nil, after parent: AskVersion? = nil,
        question: String = "Who leads it?"
    ) async throws -> (version: AskVersion, replyID: String) {
        let version = AskVersion(
            turnID: UUID().uuidString, ordinal: 1, text: question, sentAt: askEpoch, lookIn: askScope())
        if let parent {
            let chat = try await withDatabase { try AskStore.conversationID($0, versionID: parent.id) }
            try await appendTurn(
                conversationID: try requireValue(chat), parentVersionID: parent.id, version: version, attachments: [])
        } else {
            try await createConversation(firstVersion: version, attachments: [], at: askEpoch)
        }
        let reply = try await beginReply(versionID: version.id, at: askEpoch)
        try await registerAskMeetingInputs(replyID: reply, sources: [], previousReplies: [], memories: memories)
        let sources = cites.map {
            [AskSourceRecord(number: 1, kind: "memory", itemID: memories.first ?? "", excerpt: $0, title: $0)]
        }
        try await finishReply(
            id: reply, state: .done, text: text, modelID: nil, durationMs: 1, sources: sources ?? [], at: askEpoch)
        return (version, reply)
    }

    func replyText(_ id: String) async throws -> String? {
        try await withDatabase {
            try String.fetchOne($0, sql: "SELECT text FROM ask_reply WHERE id = ?", arguments: [id])
        }
    }

    func chat(of version: AskVersion) async throws -> String {
        try requireValue(try await withDatabase { try AskStore.conversationID($0, versionID: version.id) })
    }

    func messageText(_ versionID: String) async throws -> String? {
        try await withDatabase {
            try String.fetchOne($0, sql: "SELECT text FROM ask_version WHERE id = ?", arguments: [versionID])
        }
    }
}

/// Letters only, because a long row of random digits can pass for a card number.
func memoryToken() -> String {
    "zebra" + String((0..<16).compactMap { _ in "abcdefghijkmnopqrstuvwxyz".randomElement() })
}

/// Where a token can still be read: a text column, a decrypted page of either database, or a file's bytes.
func remains(of token: String, _ store: LocalStore, _ fixture: StoreFixture) async throws -> [String] {
    var found: [String] = []
    if let column = try await textHit(store, token: token) { found.append(column) }
    let needle = Data(token.utf8)
    if contains(needle, in: try await decryptedPages(store)) { found.append("page") }
    if let journal = await store.dictationJournalDatabase {
        let pages = try await journal.read { try Data.fetchAll($0, sql: "SELECT data FROM sqlite_dbpage") }
        if contains(needle, in: pages) { found.append("journal page") }
    }
    for file in regularFiles(under: fixture.support) where try Data(contentsOf: file).range(of: needle) != nil {
        found.append(file.lastPathComponent)
    }
    return found
}
