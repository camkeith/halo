import Foundation
import HaloCore
import HaloPlatform
import Synchronization

@testable import Halo
@testable import HaloData

/// A library in a per-test temporary directory with in-memory keys; never the real store root or the keychain.
struct TemporaryStore {
    let support: URL
    let root: URL
    let keys: MemoryKeyStore
    let store: LocalStore

    init() async throws {
        support = FileManager.default.temporaryDirectory.appending(
            path: "halo-history-\(UUID().uuidString)", directoryHint: .isDirectory)
        root = StoreLocation.root(applicationSupport: support, bundleIdentifier: "io.github.camkeith.halo.dev")
        keys = MemoryKeyStore()
        store = LocalStore(root: root, keys: keys)
        try await store.open()
    }

    /// A second store over the same files and keys, opened: what the next launch sees.
    func reopened() async throws -> LocalStore {
        let next = LocalStore(root: root, keys: keys)
        try await next.open()
        return next
    }

    /// Every file under `Audio/` and `Staging/`.
    func audioFiles() -> [String] {
        ["Audio", "Staging"].flatMap { folder in
            ((try? FileManager.default.contentsOfDirectory(atPath: root.appending(path: folder).path)) ?? [])
                .map { "\(folder)/\($0)" }
        }
    }

    func remove() {
        try? FileManager.default.removeItem(at: support)
    }
}

/// Settings over a throwaway defaults suite, never the app's real domain.
/// History's cleanup on the rules route, as it runs before S1-mini is ready (add-dictation-cleanup D11), with
/// cleanup settings in a temporary defaults suite.
@MainActor func rulesRetryCleanup() -> DictationRetryCleanup {
    let name = "halo-cleanup-tests-\(UUID().uuidString)"
    let defaults = UserDefaults(suiteName: name)!
    defaults.removePersistentDomain(forName: name)
    return DictationRetryCleanup(
        settings: CleanupSettings(defaults: defaults), cleaner: .passThrough, lowPower: { false },
        clock: SystemInsertionClock())
}

/// A private defaults suite, so the player's remembered speed never touches the app's real defaults.
func temporaryDefaults() -> UserDefaults {
    let name = "halo-player-tests-\(UUID().uuidString)"
    let defaults = UserDefaults(suiteName: name)!
    defaults.removePersistentDomain(forName: name)
    return defaults
}

@MainActor func temporaryHistorySettings() -> DictationHistorySettings {
    let name = "halo-history-tests-\(UUID().uuidString)"
    let defaults = UserDefaults(suiteName: name)!
    defaults.removePersistentDomain(forName: name)
    return DictationHistorySettings(defaults: defaults)
}

func historyTranscript(_ text: String, engine: SpeechEngineID = .ultra) -> Transcript {
    Transcript(
        text: text, engine: engine, language: .en, mode: .batch, audioMilliseconds: 1_500, decodeMilliseconds: 210)
}

/// A ramp so samples are distinct and exact through Float32.
func historySamples(_ count: Int, offset: Int = 0) -> [Float] {
    (0..<count).map { Float((($0 + offset) % 1_000) - 500) / 1_000 }
}

/// A speech service that answers each history session with the next scripted reply; records the order.
final class ScriptedSpeech: Sendable {
    struct State {
        var replies: [Result<String, SpeechServiceError>]
        var begins = 0
        var engine = SpeechEngineID.ultra
        var samples: [[Float]] = []
        /// The speech time every reply reports (add-speech-timing).
        var speechMilliseconds: Int?
    }

    let state: Mutex<State>

    init(_ replies: [Result<String, SpeechServiceError>], speechMilliseconds: Int? = nil) {
        state = Mutex(State(replies: replies, speechMilliseconds: speechMilliseconds))
    }

    var begins: Int { state.withLock { $0.begins } }

    var transcriber: DictationTranscriber {
        DictationTranscriber(
            prewarm: { _, _ in },
            begin: { request in
                let engine = request.preferredEngine ?? .ultra
                self.state.withLock {
                    $0.begins += 1
                    $0.samples.append([])
                    $0.engine = engine
                }
                return engine
            },
            append: { _, samples in self.state.withLock { $0.samples[$0.samples.count - 1] += samples } },
            finish: { _ in
                let reply = self.state.withLock {
                    $0.replies.isEmpty ? .failure(.invalidAudio) : $0.replies.removeFirst()
                }
                switch reply {
                case .success(let text):
                    var transcript = historyTranscript(text, engine: self.state.withLock { $0.engine })
                    transcript.speechMilliseconds = self.state.withLock { $0.speechMilliseconds }
                    return transcript
                case .failure(let error): throw error
                }
            },
            cancel: { _ in })
    }
}

/// Runs `body` while `peer` holds a read snapshot, which keeps the library's WAL from being truncated.
@MainActor func withReadSnapshot(of peer: LocalStore, _ body: () async throws -> Void) async throws {
    let (snapshot, ready) = AsyncStream<Void>.makeStream()
    let release = DispatchSemaphore(value: 0)
    let reading = Task {
        defer { ready.finish() }
        try await peer.read { db in
            try db.execute(sql: "SELECT id FROM note")
            ready.finish()
            guard release.wait(timeout: .now() + 15) == .success else { throw StoreError.fileSystem }
        }
    }
    defer { release.signal() }
    for await _ in snapshot {}
    try await body()
    release.signal()
    try await reading.value
}
