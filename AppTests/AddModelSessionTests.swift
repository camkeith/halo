import Foundation
import HaloCore
import HaloModels
import HaloUI
import Synchronization
import Testing

@testable import Halo

/// The Add a Model sheet's requests, without a network: what each button asks for, what ends a request, and what the
/// sheet then says (add-model-browser D4, D11).
@Suite @MainActor struct AddModelSessionTests {
    /// Answers each request when the test says so.
    private final class FakeHub: Sendable {
        struct State {
            var asked: [String] = []
            var waiting: [CheckedContinuation<Void, Never>] = []
            var holds = false
            var model: Result<AddedModel, any Error> = .failure(ModelReviewRefusal.notFound)
            var pages: [Result<[HubSearch.Row], any Error>] = []
        }

        let state = Mutex(State())
        var asked: [String] { state.withLock { $0.asked } }

        private func ask(_ what: String) async {
            let holds = state.withLock {
                $0.asked.append(what)
                return $0.holds
            }
            guard holds else { return }
            await withCheckedContinuation { waiter in state.withLock { $0.waiting.append(waiter) } }
        }

        func answer() {
            let waiting = state.withLock { state in
                defer { state.waiting = [] }
                return state.waiting
            }
            for waiter in waiting { waiter.resume() }
        }

        private func page(_ what: String) async throws -> AddModelSession.Page {
            await ask(what)
            let (rows, isLast) = try state.withLock { state in
                (try state.pages.isEmpty ? [] : state.pages.removeFirst().get(), state.pages.isEmpty)
            }
            guard !isLast else { return .init(rows: rows) }
            return .init(rows: rows, more: { try await self.page("more") })
        }

        var hub: AddModelSession.Hub {
            .init(
                inspect: { name in
                    await self.ask("review \(name)")
                    return try self.state.withLock { try $0.model.get() }
                },
                search: { selection in
                    switch selection {
                    case .search(let words): try await self.page("search \(words)")
                    case .popular: try await self.page("popular")
                    }
                })
        }
    }

    private let hub = FakeHub()
    private let store = FakeModelStore()
    private let added: AddedModels
    private let network: ModelEgressSettings
    private let session: AddModelSession

    init() {
        let suite = "AddModelSessionTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defaults.removePersistentDomain(forName: suite)
        network = ModelEgressSettings(defaults: defaults)
        added = AddedModels(
            client: FakeCheckService(), installs: store, offered: ModelRegistry.languageModels,
            probes: LanguageModelProbes(
                memoryBytes: 48 * HardwareModelTiers.gibibyte, workingSetBytes: { 40_201_000_000 },
                freeBytes: { 30_000_000_000 }, lowPowerMode: { false }, thermalSerious: { false },
                pressure: { AsyncStream { $0.finish() } }), defaults: defaults, chipName: "Apple M4 Max")
        session = AddModelSession(
            added: added, network: network, hub: hub.hub, hasRow: { $0 == ModelRegistry.qwen35_4B.id })
    }

    private var sheet: AddModelViewState { AddModelViewState.make(session.input ?? AddModelInput()) }

    private func idle() async -> Bool { await eventually { session.input?.activity == AddModelInput.Activity.none } }

    private static func rows(_ names: String...) -> [HubSearch.Row] {
        names.map { HubSearch.Row(id: "example-labs/\($0)", downloads: 10) }
    }

    // MARK: Nothing by itself

    @Test func openingTypingAndClosingAskNothing() async {
        #expect(session.input == nil)
        session.open()
        #expect(sheet.hint != nil)
        #expect(!session.actions.isRepository("qwen") && session.actions.isRepository("a/b"))
        session.submit("   ")
        session.close()
        #expect(session.input == nil)
        #expect(hub.asked.isEmpty)
    }

    @Test(arguments: ["a/b/c", "https://elsewhere.invalid/a/b", "/", "a/"])
    func aBadNameIsAnsweredHere(typed: String) {
        session.open()
        session.submit(typed)
        #expect(sheet.problem == "Enter a name like publisher/model.")
        #expect(hub.asked.isEmpty)
    }

    // MARK: Review

    @Test(arguments: [
        "example-labs/Example-9B-4bit", "  https://huggingface.co/example-labs/Example-9B-4bit/tree/main ",
    ])
    func aNameIsReviewedThenDownloaded(typed: String) async throws {
        let model = try AddedModelFixture.make()
        hub.state.withLock { $0.model = .success(model) }
        session.open()
        session.submit(typed)
        #expect(sheet.progress == "Reading example-labs/Example-9B-4bit")
        #expect(await idle())
        #expect(hub.asked == ["review example-labs/Example-9B-4bit"])
        #expect(sheet.review?.canDownload == true)
        #expect(added.models.isEmpty && store.calls.isEmpty, "a review adds nothing")

        session.actions.download()
        #expect(added.models == [model])
        #expect(store.calls == ["enqueue"])
        #expect(session.input == nil, "the sheet closes on the new row")
        #expect(session.revealed == model.id)
        session.didReveal()
        #expect(session.revealed == nil)
    }

    @Test func aRefusalIsSaidUnderTheField() async {
        session.open()
        session.submit("example-labs/Exmaple")
        #expect(await idle())
        #expect(sheet.problem?.hasPrefix("Halo couldn't find a public model with that name.") == true)
        session.actions.download()
        #expect(added.models.isEmpty)
    }

    @Test func tooLargeIsReviewedWithoutADownload() async throws {
        hub.state.withLock { $0.model = Result { try AddedModelFixture.make(weightBytes: 60_000_000_000) } }
        session.open()
        session.submit("example-labs/Example-9B-4bit")
        #expect(await idle())
        #expect(sheet.review?.canDownload == false)
        session.actions.download()
        #expect(added.models.isEmpty && store.calls.isEmpty)
    }

    @Test func aListedModelIsShownWithoutARequest() throws {
        let model = try AddedModelFixture.make()
        added.add(model)
        session.open()
        session.submit("example-labs/example-9b-4BIT")
        #expect(sheet.problem == "Example-9B-4bit is already in your list." && sheet.showsListed)
        session.actions.showListed()
        #expect(session.input == nil && session.revealed == model.id)

        // One of Halo's own, with a row and without one.
        session.open()
        session.submit(ModelRegistry.qwen35_4B.repo)
        #expect(sheet.problem == "Halo already offers Qwen3.5-4B-MLX-4bit." && sheet.showsListed)
        session.submit(ModelRegistry.qwen35_9B.repo)
        #expect(sheet.problem == "Halo already offers Qwen3.5-9B-4bit." && !sheet.showsListed)
        #expect(hub.asked.isEmpty)
    }

    // MARK: Search

    @Test func searchesShowsMoreAndReviewsAResult() async throws {
        hub.state.withLock {
            $0.pages = [.success(Self.rows("One", "Two")), .success(Self.rows("One", "Two", "Three"))]
            $0.model = Result { try AddedModelFixture.make("example-labs/Two") }
        }
        added.add(try AddedModelFixture.make("example-labs/One"))
        session.open()
        session.submit(" qwen 4bit ")
        #expect(sheet.progress == "Searching huggingface.co")
        #expect(await idle())
        #expect(sheet.results.map(\.detail) == ["In your list", "10 downloads last month"])
        #expect(sheet.hasMore)
        session.actions.more()
        #expect(sheet.isLoadingMore && sheet.results.count == 2, "the rows stay while the next page loads")
        #expect(await idle())
        #expect(sheet.results.count == 3 && !sheet.hasMore)
        session.actions.more()
        #expect(hub.asked == ["search qwen 4bit", "more"])

        session.actions.choose("example-labs/Two")
        #expect(await idle())
        #expect(sheet.review != nil)
        session.actions.back()
        #expect(sheet.review == nil && sheet.results.count == 3)
        session.actions.showPopular()
        #expect(await idle())
        #expect(sheet.resultsTitle == "No MLX models match.")
        #expect(hub.asked.last == "popular")
    }

    /// Rate limited on More: what was found stays, and More can be tried again.
    @Test func aFailedPageKeepsItsRows() async {
        hub.state.withLock {
            $0.pages = [
                .success(Self.rows("One")), .failure(HubSearchError.rateLimited), .success(Self.rows("One", "Two")),
            ]
        }
        session.open()
        session.submit("q")
        #expect(await idle())
        session.actions.more()
        #expect(await idle())
        #expect(sheet.problem == "Hugging Face is limiting requests. Try again later.")
        #expect(sheet.results.count == 1 && sheet.hasMore)
        session.actions.more()
        #expect(await idle())
        #expect(sheet.problem == nil && sheet.results.count == 2)
    }

    // MARK: What ends a request

    /// The older answer arrives last and is not used.
    @Test func aNewRequestReplacesTheOldOne() async {
        hub.state.withLock {
            $0.holds = true
            $0.pages = [.success(Self.rows("Answer"))]
        }
        session.open()
        session.submit("first")
        #expect(await eventually { hub.asked == ["search first"] })
        hub.state.withLock { $0.holds = false }
        session.submit("second")
        #expect(await idle())
        #expect(sheet.results.map(\.id) == ["example-labs/Answer"])
        hub.answer()
        for _ in 0..<20 { try? await Task.sleep(for: .milliseconds(1)) }
        #expect(sheet.results.map(\.id) == ["example-labs/Answer"])
        #expect(sheet.resultsTitle == "MLX models for “second”")
    }

    @Test func pressingTheSameButtonTwiceAsksOnce() async {
        hub.state.withLock { $0.holds = true }
        session.open()
        session.submit("example-labs/One")
        session.submit("example-labs/One")
        #expect(await eventually { hub.asked.count == 1 })
        hub.answer()
        #expect(await idle())
        #expect(hub.asked.count == 1)
    }

    @Test func closingForgetsTheRequest() async throws {
        hub.state.withLock {
            $0.holds = true
            $0.model = Result { try AddedModelFixture.make() }
        }
        session.open()
        session.submit("example-labs/Example-9B-4bit")
        #expect(await eventually { hub.asked.count == 1 })
        session.close()
        session.open()
        hub.answer()
        for _ in 0..<20 { try? await Task.sleep(for: .milliseconds(1)) }
        #expect(sheet.review == nil && sheet.progress == nil && sheet.hint != nil)
    }

    // MARK: Offline

    @Test func offlineEndsAReviewAndSaysSo() async throws {
        hub.state.withLock {
            $0.holds = true
            $0.model = Result { try AddedModelFixture.make() }
        }
        session.open()
        session.submit("example-labs/Example-9B-4bit")
        #expect(await eventually { hub.asked.count == 1 })
        network.setOffline(true)
        #expect(sheet.progress == nil)
        #expect(sheet.problem == "Halo is Offline. Turn off Offline in Settings > Privacy to add a model.")
        hub.answer()
        for _ in 0..<20 { try? await Task.sleep(for: .milliseconds(1)) }
        #expect(sheet.review == nil)
        network.setOffline(false)
        #expect(sheet.problem == nil)
    }

    /// A review that is ready is taken back too, and the results lose their next page: its permit is gone.
    @Test func offlineBlocksWhatIsLeftToDo() async throws {
        hub.state.withLock {
            $0.pages = [.success(Self.rows("One")), .success(Self.rows("One", "Two"))]
            $0.model = Result { try AddedModelFixture.make() }
        }
        session.open()
        session.submit("q")
        #expect(await idle())
        session.actions.choose("example-labs/Example-9B-4bit")
        #expect(await idle())
        #expect(sheet.review != nil)
        network.setOffline(true)
        #expect(sheet.review == nil && sheet.results.count == 1 && !sheet.hasMore)
        session.actions.download()
        session.actions.more()
        #expect(added.models.isEmpty && hub.asked.count == 2)
        session.close()
        session.open()
        #expect(sheet.problem == AddModelViewState.offline, "an offline Halo says so before anything is tried")
    }

    /// Over the real request types, Offline answers without a request.
    @Test func theLiveHubRefusesOffline() async {
        network.setOffline(true)
        let live = AddModelSession.Hub.live(network.policy)
        await #expect(throws: ModelReviewRefusal.offline) { try await live.inspect("example-labs/Example") }
        await #expect(throws: HubSearchError.offline) { try await live.search(.popular) }
    }

    // MARK: Reasons

    @Test func everyReasonReachesItsSentence() {
        let pairs: [(ModelReviewRefusal, AddModelInput.Problem)] = [
            (.notARepository, .notARepository), (.notFound, .notFound), (.needsAccount, .needsAccount),
            (.notAnMLXModel, .notAnMLXModel), (.missingWeights, .missingWeights),
            (.unsupportedType("x"), .unsupportedType("x")),
            (.unverifiableFiles, .unverifiableFiles), (.ownCode, .ownCode), (.notForChat, .notForChat),
            (.contextTooSmall, .contextTooSmall), (.unknownMemory, .unknownMemory), (.rateLimited, .rateLimited),
            (.offline, .offline), (.unreachable, .unreachable), (.unreadable, .unreadable),
            (.alreadyListed("a/Example@x"), .alreadyAdded(name: "Example")),
        ]
        for (refusal, problem) in pairs { #expect(AddModelSession.problem(refusal) == problem) }
        #expect(AddModelSession.problem(HubSearchError.unreachable) == .unreachable)
        #expect(AddModelSession.problem(HubSearchError.invalidResponse) == .unreadable)
    }
}
