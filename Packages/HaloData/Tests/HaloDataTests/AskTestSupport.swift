import Foundation
import GRDB
import HaloCore

@testable import HaloData

/// A whole-second instant, because the store keeps times to the second.
let askEpoch = Date(timeIntervalSince1970: 1_796_000_000)

func withAskStore(_ body: (LocalStore, StoreFixture) async throws -> Void) async throws {
    let fixture = StoreFixture()
    defer { fixture.remove() }
    let store = fixture.store()
    try await store.open()
    do {
        try await body(store, fixture)
    } catch {
        await store.close()
        throw error
    }
    await store.close()
}

func askScope() -> AskScope { AskScope(shipped: [.dictations]) }

func askDraft(_ text: String, kind: String = "text") -> AskDraftAttachment {
    AskDraftAttachment(data: Data(text.utf8), kind: kind, extractedText: text, lineCount: 1)
}

func askRef(_ draft: AskDraftAttachment, _ name: String) -> AskAttachmentRef {
    AskAttachmentRef(blobHash: draft.hash, name: name)
}

/// Starts a chat with one message and a finished reply. Returns the pure thread as the store holds it.
@discardableResult
func askChat(
    _ store: LocalStore, text: String, drafts: [(AskDraftAttachment, String)] = [], answer: String = "answer",
    at time: Date = askEpoch
) async throws -> AskThread {
    let thread = AskThread.start(
        text: text, attachments: drafts.map { askRef($0.0, $0.1) }, lookIn: askScope(), at: time)
    let version = try requireValue(thread.selectedPath().first)
    let id = try await store.createConversation(
        id: thread.id, firstVersion: version, attachments: drafts.map(\.0), at: time)
    try await askAnswer(store, versionID: version.id, text: answer, at: time)
    return try requireValue(try await store.conversation(id: id))
}

func askAnswer(_ store: LocalStore, versionID: String, text: String, at time: Date = askEpoch) async throws {
    let reply = try await store.beginReply(versionID: versionID, at: time)
    try await store.finishReply(
        id: reply, state: .done, text: text, modelID: "mlx-community/Qwen3.5-9B-4bit", durationMs: 1_200,
        sources: [], at: time)
}

func attachmentFiles(_ fixture: StoreFixture) -> [String] {
    let directory = fixture.root.appending(path: "Attachments")
    return ((try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []).sorted()
}

func askCount(_ store: LocalStore, _ table: String) async throws -> Int {
    try await store.withDatabase { db in try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM \(table)") ?? -1 }
}

struct MissingValue: Error {}

/// `#require` for a value outside a test function's body.
func requireValue<T>(_ value: T?) throws -> T {
    guard let value else { throw MissingValue() }
    return value
}
