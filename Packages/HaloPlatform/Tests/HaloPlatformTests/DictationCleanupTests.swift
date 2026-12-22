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
        context: CaretContext? = nil, lowPower: Bool = false, glossary: Glossary = .empty
    ) async -> CleanedTranscript {
        await DictationCleanup.run(
            text: text, language: language, bundleID: bundleID, context: context, settings: settings,
            cleaner: fake.cleaner, lowPower: lowPower, clock: clock, glossary: glossary)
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
            text: "send the build to Cameron no wait send the build to Mark", language: .en, bundleID: Self.notes,
            context: nil, settings: settings, cleaner: fake.cleaner, lowPower: false, clock: clock,
            glossary: Glossary(entries: [GlossaryEntry(canonical: "Cameron")]))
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

    // MARK: Writing style (add-writing-styles-and-languages D4)

    @Test func theControlLineCarriesTheKindsPreset() async {
        let fake = FakeCleaner(.text("Sounds good."))
        _ = await run("sounds good", fake: fake, bundleID: "com.apple.MobileSMS")
        #expect(fake.requests.first?.control.style == .casual)
        #expect(fake.requests.first?.control.email == false)
        _ = await run("sounds good", fake: fake, bundleID: "com.apple.mail")
        #expect(fake.requests.last?.control.style == .standard)
        #expect(fake.requests.last?.control.email == true)
    }

    @Test func aPersonalMessageLosesItsFinalPeriod() async {
        let fake = FakeCleaner(.text("On my way."))
        let cleaned = await run("on my way", fake: fake, bundleID: "com.apple.MobileSMS")
        #expect(cleaned.text == "On my way")
        #expect(cleaned.droppedFinalPeriod)
        #expect(cleaned.kind == .personal)
        #expect(cleaned.styleFields == "kind=personal period=dropped")
    }

    @Test func anEmailKeepsItsFinalPeriod() async {
        let fake = FakeCleaner(.text("On my way."))
        let cleaned = await run("on my way", fake: fake, bundleID: "com.apple.mail")
        #expect(cleaned.text == "On my way.")
        #expect(!cleaned.droppedFinalPeriod)
        #expect(cleaned.styleFields == "kind=email period=kept")
    }

    @Test func workChatKeepsThePeriodOfALongerMessage() async {
        let fake = FakeCleaner(.text("On my way. Be there at five."))
        let cleaned = await run("on my way be there at five", fake: fake, bundleID: "com.tinyspeck.slackmacgap")
        #expect(cleaned.text == "On my way. Be there at five.")
        #expect(!cleaned.droppedFinalPeriod)
        let short = await run(
            "on my way", fake: FakeCleaner(.text("On my way.")), bundleID: "com.tinyspeck.slackmacgap")
        #expect(short.text == "On my way")
    }

    @Test func theStyleAppliesOnTheRulesRouteToo() async {
        let fake = FakeCleaner(.failure(.modelNotReady))
        let cleaned = await run("on my way period", fake: fake, bundleID: "com.apple.MobileSMS")
        #expect(cleaned.route == .rules)
        // Without a caret context the casing pass does not capitalize, as it does not today; the style still takes
        // the period.
        #expect(cleaned.text == "on my way")
        #expect(cleaned.droppedFinalPeriod)
    }

    @Test func aKindGivenByTheCallerWinsOverTheApp() async {
        let fake = FakeCleaner(.text("On my way."))
        let cleaned = await DictationCleanup.run(
            text: "on my way", language: .en, bundleID: "com.apple.mail", kind: .personal, context: nil,
            settings: settings, cleaner: fake.cleaner, lowPower: false, clock: clock)
        #expect(cleaned.kind == .personal)
        #expect(cleaned.text == "On my way")
    }

    @Test func cleanupOffAppliesNoStyle() async {
        settings.enabled = false
        let fake = FakeCleaner(.text("On my way."))
        let cleaned = await run("On my way.", fake: fake, bundleID: "com.apple.MobileSMS")
        #expect(cleaned.text == "On my way.")
        #expect(!cleaned.droppedFinalPeriod)
    }

    @Test func anAppThatKeepsItsWordingKeepsItsCapitalsAndPeriod() async {
        settings.setPreset(.veryCasual, for: .other)
        for kind in WritingKind.allCases { settings.setPreset(.veryCasual, for: kind) }
        let fake = FakeCleaner(.text("unused"))
        let cleaned = await run("Open the file.", fake: fake, bundleID: "com.apple.dt.Xcode")
        #expect(cleaned.reason == .rulesOnlyApp)
        #expect(cleaned.text == "Open the file.")
        #expect(!cleaned.droppedFinalPeriod)
        #expect(fake.calls == 0)
    }

    @Test func veryCasualReportsTheDroppedPeriod() async {
        settings.setPreset(.veryCasual, for: .other)
        let fake = FakeCleaner(.text("Sounds good."))
        let cleaned = await run("sounds good", fake: fake, bundleID: Self.notes)
        #expect(cleaned.text == "sounds good")
        #expect(cleaned.droppedFinalPeriod)
    }

    @Test func textAfterTheCaretKeepsThePeriod() async {
        // The dictation is not at the end of its line, so the period is not the end of what the reader sees.
        let context = CaretContext(before: "", after: " Then home", elementToken: "element-1")
        let fake = FakeCleaner(.text("On my way."))
        let cleaned = await run("on my way", fake: fake, bundleID: "com.apple.MobileSMS", context: context)
        #expect(cleaned.text == "On my way.")
        #expect(!cleaned.droppedFinalPeriod)
        // The next line down is a line of its own, so the period comes off.
        let onItsOwnLine = CaretContext(before: "", after: "\nThen home", elementToken: "element-1")
        let next = await run(
            "on my way", fake: FakeCleaner(.text("On my way.")), bundleID: "com.apple.MobileSMS",
            context: onItsOwnLine)
        #expect(next.text == "On my way")
        #expect(next.droppedFinalPeriod)
    }

    /// Very casual follows the Final period requirement on every route: the period stays before text on the same line,
    /// and an abbreviation keeps its own.
    @Test func veryCasualKeepsAPeriodThatIsNotTheEnd() async {
        settings.setPreset(.veryCasual, for: .personal)
        let messages = "com.apple.MobileSMS"
        let context = CaretContext(before: "", after: " Then we go.", elementToken: "element-1")
        for fake in [FakeCleaner(.text("Sounds good.")), FakeCleaner(.failure(.modelNotReady))] {
            let cleaned = await run("Sounds good.", fake: fake, bundleID: messages, context: context)
            #expect(cleaned.text == "sounds good.")
            #expect(cleaned.ruleText == "sounds good.")
            #expect(!cleaned.droppedFinalPeriod)
        }
        for text in ["bring milk, bread, etc.", "it is in the U.S."] {
            let cleaned = await run(text, fake: FakeCleaner(.text(text)), bundleID: messages)
            #expect(cleaned.text == text)
            #expect(!cleaned.droppedFinalPeriod)
        }
    }

    /// Settings says styles change nothing in Japanese and Chinese, not even a Latin word at the start.
    @Test(arguments: [
        (DictationLanguage.ja, "Zoom\u{3067}\u{4F1A}\u{8B70}\u{3057}\u{307E}\u{3059}\u{3002}"),
        (.zh, "Zoom\u{4F1A}\u{8BAE}\u{5F00}\u{59CB}\u{4E86}\u{3002}"), (.ja, "Zoom."),
    ])
    func noStyleReachesJapaneseOrChinese(language: DictationLanguage, text: String) async {
        settings.setPreset(.veryCasual, for: .personal)
        settings.setPreset(.standard, for: .email)
        settings.setLowercase(true, for: .email)
        settings.setFinalPeriod(.never, for: .email)
        for app in ["com.apple.MobileSMS", "com.apple.mail"] {
            let cleaned = await run(text, fake: FakeCleaner(), language: language, bundleID: app)
            #expect(cleaned.text == text)
            #expect(!cleaned.droppedFinalPeriod)
        }
    }

    /// The rule text is what a swallowed snippet trigger expands instead, so it gets the same style and layout as the
    /// model's text.
    @Test func theRuleTextGetsTheSameStyleAndLayout() async {
        let message = await run(
            "On my way.", fake: FakeCleaner(.text("On my way.")), bundleID: "com.apple.MobileSMS")
        #expect(message.route == .model && message.ruleText == "On my way")
        let email = await run(
            "Hi Jon, can you send the deck?", fake: FakeCleaner(.text("Hi Jon, can you send the deck?")),
            bundleID: "com.apple.mail")
        #expect(email.route == .model && email.ruleText == "Hi Jon,\n\nCan you send the deck?")
    }

    @Test func aGlossaryWordKeepsItsCapitalInLowercase() async {
        settings.setPreset(.veryCasual, for: .personal)
        let text = "Parakeet heard it. The deck is in."
        let cleaned = await run(
            text, fake: FakeCleaner(.text(text)), bundleID: "com.apple.MobileSMS",
            glossary: Glossary(entries: [GlossaryEntry(canonical: "Parakeet")]))
        #expect(cleaned.text == "Parakeet heard it. the deck is in")
        #expect(cleaned.ruleText == cleaned.text)
    }

    /// The layout reads the text around the caret: no greeting in the middle of an email, and no sign-off before text
    /// on the same line.
    @Test func theCaretContextReachesTheEmailLayout() async {
        let text = "Hi Jon, can you send the deck? Thanks, Cameron"
        func laidOut(before: String, after: String) async -> CleanedTranscript {
            await run(
                text, fake: FakeCleaner(.text(text)), bundleID: "com.apple.mail",
                context: CaretContext(before: before, after: after, elementToken: "element-1"))
        }
        let middle = await laidOut(before: "The build is green. ", after: "")
        #expect(middle.text == "Hi Jon, can you send the deck?\n\nThanks,\nCameron")
        #expect(middle.ruleText == middle.text)
        let inFront = await laidOut(before: "", after: " The rest.")
        #expect(inFront.text == "Hi Jon,\n\nCan you send the deck? Thanks, Cameron")
        #expect(inFront.ruleText == inFront.text)
    }

    /// The engine often writes a comma after the greeting word too; the greeted name never starts the body.
    @Test func aCommaAfterTheGreetingWordKeepsTheNameInTheGreeting() async {
        let mail = "com.apple.mail"
        let model = await run(
            "hi jon can you send the deck", fake: FakeCleaner(.text("Hi, Jon, can you send the deck?")),
            bundleID: mail)
        #expect(model.text == "Hi, Jon,\n\nCan you send the deck?")
        let body = (1...CleanupRouting.modelWordLimit).map { "word\($0)" }.joined(separator: " ")
        let rules = await run("Hi, Jon. The \(body).", fake: FakeCleaner(), bundleID: mail)
        #expect(rules.route == .rules)
        #expect(rules.text == "Hi, Jon,\n\nThe \(body).")
    }

    /// A capitalized word that names nobody never joins the greeting, on either route.
    @Test func aDayAfterTheGreetingWordStartsTheBody() async {
        let mail = "com.apple.mail"
        let model = await run(
            "hi friday i'll be out of the office", fake: FakeCleaner(.text("Hi, Friday I'll be out of the office.")),
            bundleID: mail)
        #expect(model.text == "Hi,\n\nFriday I'll be out of the office.")
        let body = (1...CleanupRouting.modelWordLimit).map { "word\($0)" }.joined(separator: " ")
        let rules = await run("Hi, Slack, Zoom and Teams \(body).", fake: FakeCleaner(), bundleID: mail)
        #expect(rules.route == .rules)
        #expect(rules.text == "Hi, Slack, Zoom and Teams \(body).")
    }

    @Test func anEmailIsLaidOutOnBothRoutes() async {
        let fake = FakeCleaner(.text("Hi Jon, can you send the deck? Thanks, Cameron"))
        let model = await run("hi jon can you send the deck thanks cameron", fake: fake, bundleID: "com.apple.mail")
        #expect(model.text == "Hi Jon,\n\nCan you send the deck?\n\nThanks,\nCameron")
        let rules = await run(
            "Hi Jon comma can you send the deck question mark Thanks comma Cameron",
            fake: FakeCleaner(.failure(.modelNotReady)), bundleID: "com.apple.mail")
        #expect(rules.route == .rules)
        #expect(rules.text.contains("Hi Jon,\n\n"))
        #expect(rules.text.hasSuffix("Thanks,\nCameron"))
    }

    @Test func lowercaseSentenceStartsReachTheEmailBody() async {
        settings.setLowercase(true, for: .email)
        let fake = FakeCleaner(.text("Hi Jon, Can you send the deck? It is long. Thanks, Cameron"))
        let cleaned = await run(
            "hi jon can you send the deck it is long thanks cameron", fake: fake, bundleID: "com.apple.mail")
        #expect(cleaned.text == "hi Jon,\n\ncan you send the deck? it is long.\n\nthanks,\nCameron")
    }

    @Test func noEmailLayoutOutsideEmail() async {
        let fake = FakeCleaner(.text("Hi Jon, can you send the deck? Thanks, Cameron"))
        let cleaned = await run("hi jon can you send the deck thanks cameron", fake: fake, bundleID: Self.notes)
        #expect(!cleaned.text.contains("\n"))
    }

    @Test func aNonEnglishEmailIsNotLaidOut() async {
        let fake = FakeCleaner(.failure(.modelNotReady))
        let cleaned = await run(
            "Hallo Jon komma kannst du das Deck schicken", fake: fake, language: .de, bundleID: "com.apple.mail")
        #expect(!cleaned.text.contains("\n"))
    }
}
