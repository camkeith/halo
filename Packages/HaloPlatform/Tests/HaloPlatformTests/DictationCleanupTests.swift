import Foundation
import HaloCore
import HaloPlatform
import Synchronization
import Testing

/// The speech service's model host: records every request and answers as told. `hang` never answers and ignores
/// cancellation, like a stuck XPC call.
final class FakeCleaner: Sendable {
    enum Answer: Sendable {
        case text(String)
        case failure(CleanupModelFailure)
        case throwing
        case hang
    }

    private struct State {
        var answer = Answer.failure(.modelNotReady)
        var requests: [CleanupModelRequest] = []
        var hung: [CheckedContinuation<Void, Never>] = []
    }

    private struct Unavailable: Error {}

    private let state = Mutex(State())

    init(_ answer: Answer = .failure(.modelNotReady)) { state.withLock { $0.answer = answer } }

    var requests: [CleanupModelRequest] { state.withLock { $0.requests } }
    var calls: Int { requests.count }
    func answer(_ answer: Answer) { state.withLock { $0.answer = answer } }
    var hungCount: Int { state.withLock { $0.hung.count } }

    func releaseHung() {
        let hung = state.withLock { state in
            defer { state.hung.removeAll() }
            return state.hung
        }
        for waiter in hung { waiter.resume() }
    }

    var cleaner: DictationCleaner {
        DictationCleaner { request in
            let answer = self.state.withLock { state in
                state.requests.append(request)
                return state.answer
            }
            switch answer {
            case .text(let text): return CleanupModelReply(text: text, failure: nil, modelMilliseconds: 80)
            case .failure(let failure): return CleanupModelReply(text: nil, failure: failure, modelMilliseconds: nil)
            case .throwing: throw Unavailable()
            case .hang:
                await withCheckedContinuation { continuation in self.state.withLock { $0.hung.append(continuation) } }
                return CleanupModelReply(text: "late", failure: nil, modelMilliseconds: 999)
            }
        }
    }
}

@MainActor
struct DictationCleanupTests {
    private final class Suite {
        let name = "io.github.camkeith.halo.tests.dictationcleanup.\(UUID().uuidString)"
        let defaults: UserDefaults

        init() { defaults = UserDefaults(suiteName: name)! }

        deinit { defaults.removePersistentDomain(forName: name) }
    }

    private static let notes = "com.apple.Notes"
    private let suite = Suite()
    private let settings: CleanupSettings
    private let clock = ManualClock()

    init() { settings = CleanupSettings(defaults: suite.defaults) }

    private func run(
        _ text: String, fake: FakeCleaner, language: DictationLanguage = .en, bundleID: String? = notes,
        context: CaretContext? = nil, lowPower: Bool = false
    ) async -> CleanedTranscript {
        await DictationCleanup.run(
            text: text, language: language, bundleID: bundleID, context: context, settings: settings,
            cleaner: fake.cleaner, lowPower: lowPower, clock: clock)
    }

    // MARK: Glossary (add-personalization D7)

    @Test func theGlossaryRestoresATermAndKeepsTheRuleText() async {
        let fake = FakeCleaner(.text("We index it with PG vector."))
        let cleaned = await DictationCleanup.run(
            text: "um we index it with pgvector", language: .en, bundleID: Self.notes, context: nil,
            settings: settings, cleaner: fake.cleaner, lowPower: false, clock: clock,
            glossary: Glossary(entries: [GlossaryEntry(canonical: "pgvector")]))
        #expect(cleaned.route == .model)
        #expect(cleaned.text == "We index it with pgvector.")
        #expect(cleaned.ruleText == "we index it with pgvector")
        #expect(fake.requests.map(\.text) == ["we index it with pgvector"])
    }

    @Test func aDroppedTermFallsBackToTheRules() async {
        let fake = FakeCleaner(.text("Send the build to Mark."))
        let cleaned = await DictationCleanup.run(
            text: "send the build to Siobhan no wait send the build to Mark", language: .en, bundleID: Self.notes,
            context: nil, settings: settings, cleaner: fake.cleaner, lowPower: false, clock: clock,
            glossary: Glossary(entries: [GlossaryEntry(canonical: "Siobhan")]))
        #expect(cleaned.trip == .glossaryLock)
        #expect(cleaned.route == .rules)
        #expect(cleaned.text == cleaned.ruleText)
    }

    // MARK: Routes and reasons

    @Test func theModelRouteUsesTheModelText() async {
        let fake = FakeCleaner(.text("Hello there."))
        let cleaned = await run("um hello there", fake: fake)
        #expect(cleaned.route == .model)
        #expect(cleaned.reason == CleanupReason.none)
        #expect(cleaned.trip == nil)
        #expect(cleaned.text == "Hello there.")
        #expect(cleaned.transcript == "um hello there")
        #expect(cleaned.modelID == "s1-mini-q4km")
        #expect(cleaned.modelID == ModelRegistry.s1MiniQ4KM.id)
        #expect(fake.calls == 1)
        #expect(fake.requests.first?.text == "hello there")
        #expect(fake.requests.first?.deadlineMilliseconds == CleanupRouting.deadlineMilliseconds)
        #expect(
            fake.requests.first?.control.controlLine == "[Styling: semi-formal] [Structure: lists] [Context: general]")
    }

    @Test func cleanupOffTakesNoRouteAndAsksNothing() async {
        settings.enabled = false
        let fake = FakeCleaner(.text("Hello."))
        let cleaned = await run("um hello", fake: fake)
        #expect(cleaned.route == CleanupRoute.none)
        #expect(cleaned.reason == .off)
        #expect(cleaned.text == "um hello")
        #expect(cleaned.milliseconds == nil)
        #expect(cleaned.modelID == nil)
        #expect(fake.calls == 0)
    }

    @Test func aRulesOnlyAppTakesTheRules() async {
        let fake = FakeCleaner(.text("Hello."))
        let cleaned = await run("um hello", fake: fake, bundleID: "com.apple.dt.Xcode")
        #expect(cleaned.route == .rules)
        #expect(cleaned.reason == .rulesOnlyApp)
        #expect(cleaned.text == "hello")
        #expect(cleaned.modelID == nil)
        #expect(fake.calls == 0)
    }

    @Test func anAddedAppTakesTheRules() async {
        settings.add(Self.notes)
        let fake = FakeCleaner(.text("Hello."))
        #expect(await run("um hello", fake: fake).reason == .rulesOnlyApp)
        #expect(fake.calls == 0)
    }

    @Test func lowPowerTakesTheRules() async {
        let fake = FakeCleaner(.text("Hello."))
        let cleaned = await run("um hello", fake: fake, lowPower: true)
        #expect(cleaned.route == .rules)
        #expect(cleaned.reason == .lowPower)
        #expect(fake.calls == 0)
    }

    @Test func anotherLanguageTakesItsRules() async {
        let fake = FakeCleaner(.text("Hallo."))
        let cleaned = await run("äh wir treffen uns um drei", fake: fake, language: .de)
        #expect(cleaned.route == .rules)
        #expect(cleaned.reason == .language)
        #expect(cleaned.text == "wir treffen uns um drei")
        #expect(fake.calls == 0)
    }

    @Test func aLongDictationTakesTheRules() async {
        let fake = FakeCleaner(.text("Hello."))
        let words = (1...(CleanupRouting.modelWordLimit + 1)).map { "word\($0)" }.joined(separator: " ")
        let cleaned = await run(words, fake: fake)
        #expect(cleaned.route == .rules)
        #expect(cleaned.reason == .tooLong)
        #expect(fake.calls == 0)
    }

    @Test(arguments: [
        (CleanupModelFailure.modelNotReady, CleanupReason.modelNotReady), (.tooLong, .tooLong),
        (.deadline, .deadline), (.modelFailed, .modelFailed),
    ])
    func aServiceFailureFallsBackToTheRules(_ failure: CleanupModelFailure, _ reason: CleanupReason) async {
        let fake = FakeCleaner(.failure(failure))
        let cleaned = await run("um hello there", fake: fake)
        #expect(cleaned.route == .rules)
        #expect(cleaned.reason == reason)
        #expect(cleaned.text == "hello there")
        #expect(cleaned.modelID == nil)
        #expect(fake.calls == 1)
    }

    @Test func aGuardTripFallsBackToTheRules() async {
        let fake = FakeCleaner(.text("Superwhisper says hello there."))
        let cleaned = await run("um hello there", fake: fake)
        #expect(cleaned.route == .rules)
        #expect(cleaned.reason == .guardTripped)
        #expect(cleaned.trip == .novelWord)
        #expect(cleaned.text == "hello there")
        #expect(cleaned.modelID == nil)
    }

    @Test func aThrownCallIsServiceUnavailable() async {
        let fake = FakeCleaner(.throwing)
        let cleaned = await run("um hello there", fake: fake)
        #expect(cleaned.route == .rules)
        #expect(cleaned.reason == .serviceUnavailable)
        #expect(cleaned.text == "hello there")
    }

    @Test func aHungCallGivesTheRulesAtTheDeadline() async {
        let fake = FakeCleaner(.hang)
        let task = Task { await run("um hello there", fake: fake) }
        #expect(await eventually { clock.sleepers == 1 && fake.calls == 1 })
        clock.advance(by: .milliseconds(299))
        #expect(clock.sleepers == 1)
        clock.advance(by: .milliseconds(1))
        let cleaned = await task.value
        #expect(cleaned.route == .rules)
        #expect(cleaned.reason == .deadline)
        #expect(cleaned.text == "hello there")
        #expect(cleaned.milliseconds == 300)
    }

    // MARK: Control line

    @Test func veryCasualReachesTheControlLine() async {
        settings.style = .veryCasual
        let fake = FakeCleaner(.text("hello there"))
        _ = await run("um hello there", fake: fake)
        #expect(fake.requests.first?.control.controlLine.contains("[Styling: casual]") == true)
    }

    @Test func listsOffReachesTheControlLine() async {
        settings.lists = false
        let fake = FakeCleaner(.text("Hello there."))
        _ = await run("um hello there", fake: fake)
        #expect(fake.requests.first?.control.controlLine.contains("[Structure: prose]") == true)
    }

    @Test func mailReachesTheControlLine() async {
        let fake = FakeCleaner(.text("Hello there."))
        _ = await run("um hello there", fake: fake, bundleID: "com.apple.mail")
        #expect(fake.requests.first?.control.controlLine.contains("[Context: email]") == true)
    }

    // MARK: Casing, line commands and terminals

    /// A rules-only app gets no caret read, so its text stays as cleaned: no casing, spacing or French spacing
    /// change (review finding 5).
    @Test func rulesOnlyAppsKeepTheTextAsCleaned() async {
        let context = CaretContext(before: "We should", after: "", elementToken: "1")
        let fake = FakeCleaner()
        let code = await run("The launch moved.", fake: fake, bundleID: "com.apple.dt.Xcode", context: context)
        #expect(code.text == "The launch moved.")
        let prose = await run("The launch moved.", fake: fake, context: context)
        #expect(prose.text == " the launch moved.")
    }

    @Test func lineCommandsWorkWithCleanupOff() async {
        settings.enabled = false
        let cleaned = await run("hello new line world", fake: FakeCleaner())
        #expect(cleaned.text == "hello\nworld")
    }

    @Test func aTerminalKeepsTheLineCommandAsWords() async {
        let fake = FakeCleaner()
        let cleaned = await run("git status new line", fake: fake, bundleID: "com.apple.Terminal")
        #expect(!cleaned.text.contains("\n"))
        #expect(cleaned.reason == .rulesOnlyApp)
        #expect(fake.calls == 0)
    }

    // MARK: History fields

    @Test func historyFieldsNameTheModelOrTheRules() async {
        let model = await run("um hello there", fake: FakeCleaner(.text("Hello there.")))
        #expect(model.historyFields.cleanupModel == "s1-mini-q4km")
        #expect(model.historyFields.cleanedText == "Hello there.")
        let rules = await run("um hello there", fake: FakeCleaner())
        #expect(rules.historyFields.cleanupModel == "rules")
        settings.enabled = false
        let off = await run("um hello there", fake: FakeCleaner())
        #expect(off.historyFields.cleanupModel == nil)
        #expect(off.historyFields.cleanupMilliseconds == nil)
    }

    /// A filler-only dictation cleans to nothing; history keeps the raw words as its text (D11).
    @Test func historyFieldsKeepTheRawWordsOfAFillerOnlyDictation() async {
        let rules = await run("um uh", fake: FakeCleaner())
        #expect(rules.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        #expect(rules.historyFields.cleanedText == "um uh")
        #expect(rules.historyFields.cleanupModel != nil)
    }
}
