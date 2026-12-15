/// What one speech engine's self-test says now (add-model-self-test D9). An engine with no entry has no check to wait
/// for: it is not on this Mac, or it is Apple Speech, which is checked only as a fallback.
public enum SpeechEngineCheck: Sendable, Equatable {
    /// On this Mac with no result that counts: never checked, a stale result, or its first check still running.
    case waiting
    case passed
    case failed(ModelSelfTestFailure)
}

/// Which engine dictation uses, from four facts: the dictation language, the engine the user chose in Settings, the
/// service's latest status and the engines' checks (add-model-self-test D9). Dictation, Try it, the fallback button,
/// the status menu, Settings and Diagnostics all read it, so they cannot disagree. Pure.
///
/// The rules, in order:
/// 1. The user's choice, when it can serve the language now, whatever its check says. Until the service answers it
///    counts as able to.
/// 2. Automatic: the first engine in the service's table order (Ultra, v2, Apple Speech) that can serve now.
/// 3. When that engine, or one before it, failed its check, the next engine after the failed one that replaces it. In
///    English that is one whose check passed. The checks speak English, so in another language it is Apple Speech
///    when it has the language and did not fail its own check, and only after a failure that says something lasting
///    about Ultra or while Ultra cannot serve.
/// 4. Nothing replaces it: the engine of rule 2, failed or not. A failed check never leaves dictation without an engine.
public struct SpeechRoute: Sendable, Equatable {
    /// The engine a session starting now gets; nil until the service answers and while no engine can serve.
    public let engine: SpeechEngineID?
    /// What a session asks the service for; nil leaves the choice to the service's own table. The service ignores an
    /// engine that cannot serve when the session starts.
    public let preferred: SpeechEngineID?
    /// The engine whose failed check `preferred` goes around; nil when Automatic needs no way around, or the user's
    /// choice serves.
    public let around: SpeechEngineID?
    /// The engine dictation uses once the loads in progress end: `preferred`, else the first engine in the table that
    /// takes the language and serves or is loading. Nil while no engine may serve. The bar's "Getting ready after the
    /// macOS update" waits on this engine only (D16).
    public let usual: SpeechEngineID?

    public init(
        language: DictationLanguage, choice: SpeechEngineID?, status: SpeechServiceStatus?,
        checks: [SpeechEngineID: SpeechEngineCheck]
    ) {
        let facts = Facts(language: language, status: status, checks: checks)
        if let choice, facts.covers(choice), status == nil || facts.serves(choice) {
            preferred = choice
            around = nil
        } else if let (failed, replacement) = facts.wayAround {
            preferred = replacement
            around = failed
        } else {
            // A chosen engine that still loads is asked for again, so it serves from its first ready moment.
            preferred = choice.flatMap { facts.mayServe($0) ? $0 : nil }
            around = nil
        }
        engine = status?.engine(for: language, preferred: preferred)
        usual = preferred ?? facts.order.first(where: facts.mayServe)
    }

    /// The engine the fallback button offers for `failed`, whose check failed: nil when a later engine passed and can
    /// serve, since rule 3 already uses it. Parakeet TDT v2 while its own check waits, else Apple Speech when it has
    /// English and did not fail. Only for English, which is all those checks can prove.
    public static func offer(
        for failed: SpeechEngineID, language: DictationLanguage, status: SpeechServiceStatus?,
        checks: [SpeechEngineID: SpeechEngineCheck]
    ) -> SpeechEngineID? {
        let facts = Facts(language: language, status: status, checks: checks)
        let later = facts.after(failed)
        guard language == .en, !later.contains(where: { facts.replaces($0) && facts.mayServe($0) }) else { return nil }
        if later.contains(.parakeetV2), checks[.parakeetV2] == .waiting { return .parakeetV2 }
        if later.contains(.appleSpeech), facts.serves(.appleSpeech), !facts.failed(.appleSpeech) { return .appleSpeech }
        return nil
    }

    private struct Facts {
        let language: DictationLanguage
        let status: SpeechServiceStatus?
        let checks: [SpeechEngineID: SpeechEngineCheck]

        /// The engines that take the language, in the order of the service's table.
        var order: [SpeechEngineID] { [.ultra, .parakeetV2, .appleSpeech].filter(covers) }

        func after(_ engine: SpeechEngineID) -> [SpeechEngineID] {
            Array(order.drop { $0 != engine }.dropFirst())
        }

        func covers(_ engine: SpeechEngineID) -> Bool {
            switch engine {
            case .ultra: language.isUltraLanguage
            case .parakeetV2: language == .en
            case .appleSpeech: true
            }
        }

        /// Takes a session in the language now.
        func serves(_ engine: SpeechEngineID) -> Bool {
            guard let status else { return false }
            return SpeechServiceStatus.canServe(
                engine, language: language, ultra: status.engines[.ultra] ?? .notInstalled,
                v2: status.engines[.parakeetV2] ?? .notInstalled, appleLanguages: Set(status.appleLanguages))
        }

        /// Serves now or once its load ends. Until the service answers, the checks say which engines are on this Mac.
        func mayServe(_ engine: SpeechEngineID) -> Bool {
            guard covers(engine) else { return false }
            guard let status else { return engine == .appleSpeech || checks[engine] != nil }
            return serves(engine) || status.engines[engine] == .loading
        }

        /// The check failed, and that says dictation should not use the engine (rule 3).
        func failed(_ engine: SpeechEngineID) -> Bool {
            guard case .failed(let failure)? = checks[engine] else { return false }
            return language == .en || failure.isLasting || !serves(engine)
        }

        /// Good enough to take over from an engine that failed (rule 3).
        func replaces(_ engine: SpeechEngineID) -> Bool {
            if language == .en { return checks[engine] == .passed }
            if case .failed? = checks[engine] { return false }
            return true
        }

        /// The failed engine and its replacement (rules 2 and 3); an engine that serves now comes before one that loads.
        var wayAround: (failed: SpeechEngineID, replacement: SpeechEngineID)? {
            let candidates = order.filter(serves) + order.filter(mayServe)
            guard let usual = candidates.first, let failed = order.first(where: failed),
                !after(usual).contains(failed),
                let replacement = candidates.first(where: { after(failed).contains($0) && replaces($0) })
            else { return nil }
            return (failed, replacement)
        }
    }
}
