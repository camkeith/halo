import Foundation
import Testing

@testable import HaloCore

/// The one routing decision (add-model-self-test D9) as a table: each row names the rule it expects. Then the whole
/// product of inputs is held to the rules' invariants, so a combination no row names still cannot break them.
@Suite struct SpeechRouteTests {
    /// Where a Parakeet model stands in the service.
    enum Load: CaseIterable, Sendable {
        case missing, loading, ready, broken

        var state: SpeechEngineState {
            switch self {
            case .missing: .notInstalled
            case .loading: .loading
            case .ready: .ready
            case .broken: .failed(description: "load")
            }
        }
    }

    /// A model's check as the app stores it.
    enum Check: CaseIterable, Sendable {
        case passed, failed, timedOut, stale, never

        /// A stale result counts as none: the new macOS, Halo or model may have fixed it.
        func value(for load: Load) -> SpeechEngineCheck? {
            switch self {
            case .passed: .passed
            case .failed: .failed(.transcriptMismatch)
            case .timedOut: .failed(.loadTimedOut)
            case .stale, .never: load == .missing ? nil : .waiting
            }
        }
    }

    enum Apple: CaseIterable, Sendable {
        /// The language is not installed; it is and was never checked; its English check passed; that check failed.
        case none, unchecked, passed, failed

        var check: SpeechEngineCheck? {
            switch self {
            case .none, .unchecked: nil
            case .passed: .passed
            case .failed: .failed(.transcriptMismatch)
            }
        }
    }

    enum Rule: String, Sendable {
        case choice = "the user's choice serves, whatever its check says"
        case choiceLoading = "the choice still loads: Automatic serves now, and the choice is asked for again"
        case choiceCannotServe = "the choice cannot serve this language here: Automatic"
        case table = "Automatic: the first engine that serves, with no failure before it"
        case passedReplaces = "English: the next engine that passed replaces the failed one"
        case passedStillLoads = "English: the replacement still loads, so another engine serves until it is ready"
        case appleReplaces = "other languages: Apple Speech replaces a failed Ultra unchecked"
        case notLasting = "other languages: a load that timed out counts only until Ultra is ready"
        case nothingReplaces = "nothing replaces the failed engine: dictation is never blocked"
        case noEngine = "no engine can serve"
    }

    struct Row: Sendable, CustomTestStringConvertible {
        var language: DictationLanguage
        var choice: SpeechEngineID?
        var ultra: (Load, Check)
        var v2: (Load, Check)
        var apple: Apple
        var rule: Rule
        var engine: SpeechEngineID?
        var asks: SpeechEngineID?
        var around: SpeechEngineID?

        init(
            _ language: DictationLanguage, _ choice: SpeechEngineID?, ultra: (Load, Check), v2: (Load, Check),
            apple: Apple, _ rule: Rule, _ engine: SpeechEngineID?, asks: SpeechEngineID? = nil,
            around: SpeechEngineID? = nil
        ) {
            (self.language, self.choice, self.ultra, self.v2) = (language, choice, ultra, v2)
            (self.apple, self.rule, self.engine, self.asks, self.around) = (apple, rule, engine, asks, around)
        }

        var testDescription: String {
            "\(language.rawValue) choice=\(choice?.rawValue ?? "automatic") ultra=\(ultra) v2=\(v2) apple=\(apple): "
                + rule.rawValue
        }

        var status: SpeechServiceStatus {
            SpeechServiceStatus(
                engines: [.ultra: ultra.0.state, .parakeetV2: v2.0.state],
                appleLanguages: apple == .none ? [] : [language])
        }

        var checks: [SpeechEngineID: SpeechEngineCheck] {
            var checks: [SpeechEngineID: SpeechEngineCheck] = [:]
            checks[.ultra] = ultra.1.value(for: ultra.0)
            checks[.parakeetV2] = v2.1.value(for: v2.0)
            checks[.appleSpeech] = apple.check
            return checks
        }

        var route: SpeechRoute { SpeechRoute(language: language, choice: choice, status: status, checks: checks) }
    }

    private static let gone: (Load, Check) = (.missing, .never)
    private static let good: (Load, Check) = (.ready, .passed)
    private static let bad: (Load, Check) = (.ready, .failed)

    static let english: [Row] = [
        // Automatic, nothing failed.
        Row(.en, nil, ultra: good, v2: good, apple: .unchecked, .table, .ultra),
        Row(.en, nil, ultra: (.ready, .never), v2: good, apple: .passed, .table, .ultra),
        Row(.en, nil, ultra: (.ready, .stale), v2: good, apple: .passed, .table, .ultra),
        Row(.en, nil, ultra: (.loading, .passed), v2: good, apple: .unchecked, .table, .parakeetV2),
        Row(.en, nil, ultra: (.loading, .never), v2: gone, apple: .unchecked, .table, .appleSpeech),
        Row(.en, nil, ultra: (.loading, .never), v2: gone, apple: .none, .noEngine, nil),
        Row(.en, nil, ultra: gone, v2: (.ready, .never), apple: .passed, .table, .parakeetV2),
        Row(.en, nil, ultra: gone, v2: gone, apple: .unchecked, .table, .appleSpeech),
        Row(.en, nil, ultra: gone, v2: gone, apple: .none, .noEngine, nil),
        // Automatic, Parakeet Ultra failed.
        Row(
            .en, nil, ultra: bad, v2: good, apple: .none, .passedReplaces, .parakeetV2, asks: .parakeetV2,
            around: .ultra),
        // The first later engine that passed and serves, Parakeet TDT v2, comes before Apple Speech.
        Row(
            .en, nil, ultra: bad, v2: good, apple: .passed, .passedReplaces, .parakeetV2, asks: .parakeetV2,
            around: .ultra),
        Row(
            .en, nil, ultra: (.ready, .timedOut), v2: good, apple: .none, .passedReplaces, .parakeetV2,
            asks: .parakeetV2, around: .ultra),
        Row(
            .en, nil, ultra: (.broken, .failed), v2: good, apple: .none, .passedReplaces, .parakeetV2,
            asks: .parakeetV2, around: .ultra),
        Row(
            .en, nil, ultra: bad, v2: gone, apple: .passed, .passedReplaces, .appleSpeech, asks: .appleSpeech,
            around: .ultra),
        Row(
            .en, nil, ultra: bad, v2: bad, apple: .passed, .passedReplaces, .appleSpeech, asks: .appleSpeech,
            around: .ultra),
        Row(
            .en, nil, ultra: bad, v2: (.broken, .passed), apple: .passed, .passedReplaces, .appleSpeech,
            asks: .appleSpeech, around: .ultra),
        Row(
            .en, nil, ultra: bad, v2: (.loading, .passed), apple: .passed, .passedReplaces, .appleSpeech,
            asks: .appleSpeech, around: .ultra),
        Row(
            .en, nil, ultra: (.loading, .failed), v2: (.loading, .passed), apple: .unchecked, .passedStillLoads,
            .appleSpeech, asks: .parakeetV2, around: .ultra),
        Row(
            .en, nil, ultra: bad, v2: (.loading, .passed), apple: .none, .passedStillLoads, .ultra,
            asks: .parakeetV2, around: .ultra),
        Row(.en, nil, ultra: bad, v2: (.ready, .never), apple: .unchecked, .nothingReplaces, .ultra),
        Row(.en, nil, ultra: bad, v2: (.ready, .stale), apple: .unchecked, .nothingReplaces, .ultra),
        Row(.en, nil, ultra: bad, v2: gone, apple: .failed, .nothingReplaces, .ultra),
        Row(.en, nil, ultra: bad, v2: gone, apple: .none, .nothingReplaces, .ultra),
        Row(.en, nil, ultra: (.broken, .failed), v2: bad, apple: .none, .nothingReplaces, .parakeetV2),
        Row(.en, nil, ultra: (.broken, .failed), v2: gone, apple: .failed, .nothingReplaces, .appleSpeech),
        Row(.en, nil, ultra: (.broken, .failed), v2: gone, apple: .none, .noEngine, nil),
        // Automatic, Parakeet TDT v2 failed.
        Row(.en, nil, ultra: good, v2: bad, apple: .passed, .table, .ultra),
        Row(
            .en, nil, ultra: gone, v2: bad, apple: .passed, .passedReplaces, .appleSpeech, asks: .appleSpeech,
            around: .parakeetV2),
        Row(
            .en, nil, ultra: (.loading, .passed), v2: bad, apple: .passed, .passedReplaces, .appleSpeech,
            asks: .appleSpeech, around: .parakeetV2),
        Row(.en, nil, ultra: gone, v2: bad, apple: .unchecked, .nothingReplaces, .parakeetV2),
        // Parakeet Ultra chosen.
        Row(.en, .ultra, ultra: bad, v2: good, apple: .passed, .choice, .ultra, asks: .ultra),
        Row(.en, .ultra, ultra: (.ready, .stale), v2: good, apple: .none, .choice, .ultra, asks: .ultra),
        Row(.en, .ultra, ultra: (.loading, .passed), v2: good, apple: .none, .choiceLoading, .parakeetV2, asks: .ultra),
        Row(.en, .ultra, ultra: gone, v2: good, apple: .none, .choiceCannotServe, .parakeetV2),
        Row(
            .en, .ultra, ultra: (.broken, .failed), v2: bad, apple: .passed, .passedReplaces, .appleSpeech,
            asks: .appleSpeech, around: .ultra),
        // Parakeet TDT v2 chosen.
        Row(.en, .parakeetV2, ultra: good, v2: bad, apple: .passed, .choice, .parakeetV2, asks: .parakeetV2),
        Row(
            .en, .parakeetV2, ultra: good, v2: (.loading, .never), apple: .none, .choiceLoading, .ultra,
            asks: .parakeetV2),
        Row(.en, .parakeetV2, ultra: good, v2: gone, apple: .none, .choiceCannotServe, .ultra),
        Row(
            .en, .parakeetV2, ultra: bad, v2: (.broken, .failed), apple: .passed, .passedReplaces, .appleSpeech,
            asks: .appleSpeech, around: .ultra),
        // Apple Speech chosen.
        Row(.en, .appleSpeech, ultra: good, v2: good, apple: .unchecked, .choice, .appleSpeech, asks: .appleSpeech),
        Row(.en, .appleSpeech, ultra: good, v2: good, apple: .failed, .choice, .appleSpeech, asks: .appleSpeech),
        Row(.en, .appleSpeech, ultra: good, v2: good, apple: .none, .choiceCannotServe, .ultra),
        Row(
            .en, .appleSpeech, ultra: bad, v2: good, apple: .none, .passedReplaces, .parakeetV2, asks: .parakeetV2,
            around: .ultra),
    ]

    static let german: [Row] = [
        Row(.de, nil, ultra: good, v2: good, apple: .unchecked, .table, .ultra),
        Row(.de, nil, ultra: (.ready, .stale), v2: good, apple: .unchecked, .table, .ultra),
        Row(.de, nil, ultra: (.loading, .passed), v2: good, apple: .unchecked, .table, .appleSpeech),
        Row(.de, nil, ultra: (.loading, .never), v2: good, apple: .none, .noEngine, nil),
        Row(.de, nil, ultra: gone, v2: good, apple: .unchecked, .table, .appleSpeech),
        Row(.de, nil, ultra: gone, v2: good, apple: .none, .noEngine, nil),
        Row(.de, nil, ultra: good, v2: bad, apple: .unchecked, .table, .ultra),
        Row(
            .de, nil, ultra: bad, v2: good, apple: .unchecked, .appleReplaces, .appleSpeech, asks: .appleSpeech,
            around: .ultra),
        Row(
            .de, nil, ultra: (.broken, .failed), v2: good, apple: .passed, .appleReplaces, .appleSpeech,
            asks: .appleSpeech, around: .ultra),
        Row(
            .de, nil, ultra: (.loading, .timedOut), v2: gone, apple: .unchecked, .appleReplaces, .appleSpeech,
            asks: .appleSpeech, around: .ultra),
        Row(.de, nil, ultra: (.ready, .timedOut), v2: gone, apple: .unchecked, .notLasting, .ultra),
        Row(.de, nil, ultra: bad, v2: good, apple: .none, .nothingReplaces, .ultra),
        Row(.de, nil, ultra: bad, v2: good, apple: .failed, .nothingReplaces, .ultra),
        Row(.de, nil, ultra: (.broken, .failed), v2: good, apple: .failed, .nothingReplaces, .appleSpeech),
        Row(.de, nil, ultra: (.broken, .failed), v2: good, apple: .none, .noEngine, nil),
        Row(.de, .ultra, ultra: bad, v2: good, apple: .unchecked, .choice, .ultra, asks: .ultra),
        Row(
            .de, .ultra, ultra: (.loading, .passed), v2: good, apple: .unchecked, .choiceLoading, .appleSpeech,
            asks: .ultra),
        Row(.de, .ultra, ultra: gone, v2: good, apple: .unchecked, .choiceCannotServe, .appleSpeech),
        Row(.de, .parakeetV2, ultra: good, v2: good, apple: .unchecked, .choiceCannotServe, .ultra),
        Row(
            .de, .parakeetV2, ultra: bad, v2: good, apple: .unchecked, .appleReplaces, .appleSpeech,
            asks: .appleSpeech, around: .ultra),
        Row(.de, .appleSpeech, ultra: bad, v2: good, apple: .unchecked, .choice, .appleSpeech, asks: .appleSpeech),
        Row(.de, .appleSpeech, ultra: good, v2: good, apple: .none, .choiceCannotServe, .ultra),
    ]

    static let japanese: [Row] = [
        Row(.ja, nil, ultra: good, v2: good, apple: .unchecked, .table, .appleSpeech),
        Row(.ja, nil, ultra: bad, v2: bad, apple: .unchecked, .table, .appleSpeech),
        Row(.ja, nil, ultra: gone, v2: gone, apple: .unchecked, .table, .appleSpeech),
        Row(.ja, nil, ultra: good, v2: good, apple: .failed, .nothingReplaces, .appleSpeech),
        Row(.ja, nil, ultra: good, v2: good, apple: .none, .noEngine, nil),
        Row(.ja, .ultra, ultra: good, v2: good, apple: .unchecked, .choiceCannotServe, .appleSpeech),
        Row(.ja, .parakeetV2, ultra: bad, v2: good, apple: .unchecked, .choiceCannotServe, .appleSpeech),
        Row(.ja, .ultra, ultra: good, v2: good, apple: .none, .noEngine, nil),
        Row(.ja, .appleSpeech, ultra: good, v2: good, apple: .failed, .choice, .appleSpeech, asks: .appleSpeech),
        Row(.ja, .appleSpeech, ultra: good, v2: good, apple: .none, .noEngine, nil),
    ]

    @Test(arguments: english + german + japanese) func table(_ row: Row) {
        let route = row.route
        #expect(route.engine == row.engine)
        #expect(route.preferred == row.asks)
        #expect(route.around == row.around)
    }

    /// Every language group, choice (Automatic and each engine), load, check and Apple state: 3 x 4 x 20 x 20 x 4
    /// combinations.
    @Test func everyCombinationKeepsTheRules() {
        var count = 0
        for language in [DictationLanguage.en, .de, .ja] {
            for choice in [SpeechEngineID?.none, .ultra, .parakeetV2, .appleSpeech] {
                for ultra in Self.models {
                    for v2 in Self.models {
                        for apple in Apple.allCases {
                            count += 1
                            Self.hold(
                                Row(language, choice, ultra: ultra, v2: v2, apple: apple, .table, nil))
                        }
                    }
                }
            }
        }
        #expect(count == 19_200)
    }

    /// Whether an engine writes the language at all, whatever is installed.
    private static func takes(_ engine: SpeechEngineID, _ language: DictationLanguage) -> Bool {
        switch engine {
        case .ultra: language != .ja && language != .zh
        case .parakeetV2: language == .en
        case .appleSpeech: true
        }
    }

    private static let models = Load.allCases.flatMap { load in Check.allCases.map { (load, $0) } }

    private static func hold(_ row: Row) {
        let (status, checks, route) = (row.status, row.checks, row.route)
        let serving = SpeechEngineID.allCases.filter {
            SpeechServiceStatus.canServe(
                $0, language: row.language, ultra: row.ultra.0.state, v2: row.v2.0.state,
                appleLanguages: Set(status.appleLanguages))
        }
        let name = Comment(rawValue: row.testDescription)
        // Dictation is never blocked while any engine can serve, and never sent to one that cannot.
        #expect((route.engine == nil) == serving.isEmpty, name)
        if let engine = route.engine { #expect(serving.contains(engine), name) }
        // The engine asked for serves the session when it can; otherwise the service's own table does.
        if let preferred = route.preferred, serving.contains(preferred) {
            #expect(route.engine == preferred, name)
        } else {
            #expect(route.engine == status.engine(for: row.language), name)
        }
        // The engine dictation settles on is the one asked for, else the first that takes the language and serves or
        // loads; it exists whenever an engine serves.
        if let preferred = route.preferred {
            #expect(route.usual == preferred, name)
        } else if let usual = route.usual {
            let first = SpeechEngineID.allCases.first {
                serving.contains($0) || (status.engines[$0] == .loading && takes($0, row.language))
            }
            #expect(usual == first, name)
        }
        if route.engine != nil { #expect(route.usual != nil, name) }
        if let choice = row.choice, serving.contains(choice) {
            #expect(route.engine == choice, name)
            #expect(route.around == nil, name)
            return
        }
        // With no failed check, Automatic is the service's table.
        let failures = checks.values.contains { if case .failed = $0 { true } else { false } }
        if !failures {
            #expect(route.around == nil, name)
            #expect(route.engine == status.engine(for: row.language), name)
        }
        // A failed engine serves only when no later engine that could replace it can serve.
        if let engine = route.engine, case .failed(let failure)? = checks[engine] {
            let later = serving.filter {
                SpeechEngineID.allCases.firstIndex(of: $0)! > SpeechEngineID.allCases.firstIndex(of: engine)!
            }
            if row.language == .en {
                #expect(!later.contains { checks[$0] == .passed }, name)
            } else if failure.isLasting {
                #expect(!later.contains { checks[$0] == nil || checks[$0] == .passed }, name)
            }
        }
        // What it goes around did fail, and what it asks for instead did not.
        if let around = route.around {
            guard case .failed? = checks[around], let preferred = route.preferred else {
                Issue.record("\(row.testDescription) goes around \(around)")
                return
            }
            if case .failed? = checks[preferred] { Issue.record("\(row.testDescription) asks for a failed engine") }
            // It asks for the first engine after the failed one, in table order, that can replace it and serves; one
            // that only loads ranks after every one that serves.
            let table = SpeechEngineID.allCases
            let later = table.filter {
                takes($0, row.language) && table.firstIndex(of: $0)! > table.firstIndex(of: around)!
            }
            let replacing = later.filter { engine in
                if row.language == .en { return checks[engine] == .passed }
                if case .failed? = checks[engine] { return false }
                return true
            }
            let loading = replacing.filter { status.engines[$0] == .loading }
            let first = replacing.first(where: serving.contains) ?? loading.first
            #expect(preferred == first, name)
        }
    }

    // MARK: The engine dictation settles on (D16)

    /// What the bar's "Getting ready after the macOS update" waits on: only an engine that takes the language.
    @Test func theUsualEngineTakesTheLanguage() {
        func usual(_ language: DictationLanguage, ultra: Load, v2: Load, choice: SpeechEngineID? = nil)
            -> SpeechEngineID?
        {
            let row = Row(language, choice, ultra: (ultra, .stale), v2: (v2, .stale), apple: .unchecked, .table, nil)
            return row.route.usual
        }
        #expect(usual(.en, ultra: .loading, v2: .ready) == .ultra)
        #expect(usual(.en, ultra: .missing, v2: .loading) == .parakeetV2)
        #expect(usual(.ja, ultra: .loading, v2: .ready) == .appleSpeech)
        #expect(usual(.zh, ultra: .loading, v2: .loading) == .appleSpeech)
        #expect(usual(.de, ultra: .missing, v2: .loading) == .appleSpeech)
        #expect(usual(.de, ultra: .loading, v2: .ready) == .ultra)
        #expect(usual(.en, ultra: .loading, v2: .ready, choice: .appleSpeech) == .appleSpeech)
        // Before the service answers, the checks say which engines are on this Mac.
        #expect(SpeechRoute(language: .en, choice: nil, status: nil, checks: [.ultra: .waiting]).usual == .ultra)
        #expect(SpeechRoute(language: .ja, choice: nil, status: nil, checks: [.ultra: .waiting]).usual == .appleSpeech)
    }

    // MARK: Before the service answers

    /// The stored results alone decide until the first status, and the service ignores an engine that cannot serve.
    @Test func withNoStatusTheStoredChecksDecide() {
        func asks(
            _ language: DictationLanguage, choice: SpeechEngineID? = nil,
            _ checks: [SpeechEngineID: SpeechEngineCheck]
        ) -> SpeechEngineID? {
            let route = SpeechRoute(language: language, choice: choice, status: nil, checks: checks)
            #expect(route.engine == nil)
            return route.preferred
        }
        let failed = SpeechEngineCheck.failed(.transcriptMismatch)
        #expect(asks(.en, [:]) == nil)
        #expect(asks(.en, [.ultra: .passed, .parakeetV2: failed, .appleSpeech: .passed]) == nil)
        #expect(asks(.en, [.ultra: failed, .parakeetV2: .passed]) == .parakeetV2)
        #expect(asks(.en, [.ultra: failed]) == nil)
        // Only Parakeet TDT v2 is on this Mac.
        #expect(asks(.en, [.parakeetV2: failed, .appleSpeech: .passed]) == .appleSpeech)
        #expect(asks(.de, [.ultra: failed]) == .appleSpeech)
        #expect(asks(.ja, [.ultra: failed]) == nil)
        #expect(asks(.en, choice: .ultra, [.ultra: failed, .parakeetV2: .passed]) == .ultra)
        #expect(asks(.de, choice: .parakeetV2, [.ultra: failed]) == .appleSpeech)
    }

    // MARK: The fallback button

    @Test func theButtonOffersWhatTheRouteDoesNotUse() {
        func offer(
            for failed: SpeechEngineID = .ultra, _ language: DictationLanguage = .en, v2: (Load, Check), apple: Apple
        ) -> SpeechEngineID? {
            let row = Row(language, nil, ultra: Self.bad, v2: v2, apple: apple, .table, nil)
            return SpeechRoute.offer(for: failed, language: language, status: row.status, checks: row.checks)
        }
        // Installed and not checked yet, or with a stale result.
        #expect(offer(v2: (.ready, .never), apple: .unchecked) == .parakeetV2)
        #expect(offer(v2: (.loading, .stale), apple: .unchecked) == .parakeetV2)
        // `prepare` reads a model that is not installed as loading for a moment; it has no check, so it is not offered.
        #expect(
            SpeechRoute.offer(
                for: .ultra, language: .en,
                status: SpeechServiceStatus(engines: [.ultra: .ready, .parakeetV2: .loading], appleLanguages: []),
                checks: [.ultra: .failed(.transcriptMismatch)]) == nil)
        #expect(offer(v2: Self.gone, apple: .unchecked) == .appleSpeech)
        #expect(offer(v2: Self.bad, apple: .unchecked) == .appleSpeech)
        #expect(offer(for: .parakeetV2, v2: Self.bad, apple: .unchecked) == .appleSpeech)
        #expect(offer(v2: Self.gone, apple: .failed) == nil)
        #expect(offer(v2: Self.gone, apple: .none) == nil)
        // A later engine passed and serves, or will once it loaded: the route uses it.
        #expect(offer(v2: Self.good, apple: .unchecked) == nil)
        #expect(offer(v2: (.loading, .passed), apple: .unchecked) == nil)
        // It passed once, but its load failed this time.
        #expect(offer(v2: (.broken, .passed), apple: .unchecked) == .appleSpeech)
        // The checks speak English, so a button could prove nothing for German.
        #expect(offer(.de, v2: (.ready, .never), apple: .unchecked) == nil)
    }
}
