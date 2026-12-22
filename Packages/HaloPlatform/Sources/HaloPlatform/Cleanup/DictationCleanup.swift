import Foundation
import HaloCore
import os

/// Cleans one dictation (add-dictation-cleanup D8, D9): the route, the control line, `CleanupPipeline.run` with the
/// model call raced against the deadline, then the casing and spacing pass. The controller, the Debug transcribe
/// trigger, onboarding's Try it and history's Retry call it.
public enum DictationCleanup {
    /// The app waits this much past the service's deadline for a reply, then uses the rules.
    public static let replyGrace: Duration = .milliseconds(50)

    /// - Parameters:
    ///   - bundleID: the target app, for the rules-only list, the terminal rule and the kind of writing.
    ///   - kind: the kind of writing, when the caller knows it; nil takes it from `bundleID`
    ///     (add-writing-styles-and-languages D4).
    ///   - context: the caret context read at key-down, nil when none was read or it belongs to another element. The
    ///     controller may have put a "." back at the end of `before` for the period repair (D4), so the casing pass
    ///     and the style finisher see the text as it will read.
    ///   - lowPower: Low Power Mode is on.
    ///   - glossary: the dictation's glossary, for snap 2, the glossary lock and the casing pass (add-personalization
    ///     D7). It stays in the app: the model's request never carries it.
    ///   - commonWords: the common-word answers snap 2 uses.
    @MainActor public static func run(
        text: String, language: DictationLanguage, bundleID: String?, kind: WritingKind? = nil,
        context: CaretContext?,
        settings: CleanupSettings, cleaner: DictationCleaner, lowPower: Bool, clock: any InsertionClock,
        glossary: Glossary = .empty, commonWords: CommonWords = CommonWords()
    ) async -> CleanedTranscript {
        let raw = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let rulesOnlyApp = CleanupRouting.isRulesOnly(bundleID: bundleID, effectiveList: settings.effectiveRulesOnly)
        let terminal = bundleID.map(CleanupRouting.terminalBundleIDs.contains) ?? false
        let (route, reason) = CleanupRouting.route(
            enabled: settings.enabled, language: language, rulesOnlyApp: rulesOnlyApp, lowPower: lowPower,
            words: CleanupRouting.wordCount(raw))
        // Step 1: the kind decides the preset the model is told about and the email context. The request's shape does
        // not change, so nothing new crosses XPC.
        let kind = kind ?? settings.writingKind(bundleID: bundleID)
        let writing = settings.writingStyle(for: kind)
        let style = writing.preset
        // An app in Keep my wording in gets no style at all, so the pipeline's own Very casual finish does nothing
        // there either (D4).
        let control = CleanupControl(
            style: rulesOnlyApp ? .standard : style, lists: settings.lists, email: kind == .email)
        let signposter = HaloLog.signposter
        let interval = signposter.beginInterval("cleanup", id: signposter.makeSignpostID())
        let start = clock.now
        let thrown = OSAllocatedUnfairLock(initialState: false)
        var outcome = await CleanupPipeline.run(
            transcript: raw, language: language, route: route, reason: reason, control: control, terminal: terminal,
            glossary: glossary, commonWords: commonWords
        ) { request in
            await reply(to: request, cleaner: cleaner, clock: clock, thrown: thrown)
        }
        if outcome.reason == .modelFailed, thrown.withLock({ $0 }) { outcome.reason = .serviceUnavailable }
        let elapsed = clock.now - start
        var cleaned = outcome.text.trimmingCharacters(in: .whitespaces)
        // The rule route's text of the same input, which a swallowed snippet trigger expands instead
        // (add-personalization D14).
        var ruleText =
            outcome.route == .model
            ? CleanupRules.finishStyle(CleanupRules.apply(raw, language: language, terminal: terminal), style: style)
                .trimmingCharacters(in: .whitespaces)
            : cleaned
        // With cleanup off the words stay as spoken, apart from the line commands. A rules-only app has no caret
        // read and keeps the text as cleaned, French spacing included (D5). Glossary words keep their case.
        var droppedFinalPeriod = outcome.droppedFinalPeriod
        if route != .none, reason != .rulesOnlyApp {
            let protected = glossary.casingWords
            // Step 2: an English email gets its greeting and sign-off on their own lines, on both routes (D5).
            if kind == .email {
                cleaned = EmailLayout.apply(
                    cleaned, language: language, caretBefore: context?.before, caretAfter: context?.after,
                    lowercase: writing.lowercase, protected: protected)
                ruleText = EmailLayout.apply(
                    ruleText, language: language, caretBefore: context?.before, caretAfter: context?.after,
                    lowercase: writing.lowercase, protected: protected)
            }
            // Step 3: the casing pass reads lowercase sentence starts as Very casual, whatever the preset.
            let casing = writing.lowercase ? CleanupStyle.veryCasual : style
            cleaned = CasingPass.apply(
                cleaned, context: context, language: language, style: casing, protected: protected)
            ruleText = CasingPass.apply(
                ruleText, context: context, language: language, style: casing, protected: protected)
            // Step 4: the kind's own finish. The pipeline's Very casual strip already reported its own period. A signed
            // name stands on its own line but starts no sentence, so it keeps its capital.
            let names = kind == .email ? EmailLayout.signedNames(in: cleaned, language: language) : []
            let finished = StyleFinisher.finish(
                cleaned, style: writing, after: context?.after, protected: protected.union(names))
            cleaned = finished.text
            droppedFinalPeriod = droppedFinalPeriod || finished.droppedFinalPeriod
            ruleText =
                StyleFinisher.finish(
                    ruleText, style: writing, after: context?.after, protected: protected.union(names)
                ).text
        }
        signposter.endInterval("cleanup", interval)
        return CleanedTranscript(
            transcript: raw, text: cleaned, ruleText: ruleText, route: outcome.route, reason: outcome.reason,
            trip: outcome.trip,
            modelID: outcome.route == .model ? ModelRegistry.s1MiniQ4KM.id : nil,
            milliseconds: route == .none ? nil : milliseconds(elapsed), kind: kind,
            droppedFinalPeriod: droppedFinalPeriod)
    }

    /// The model's reply, or `deadline` once the deadline plus `replyGrace` passes on `clock`. The race is
    /// unstructured: `XPCConnection.call` ignores cancellation, so a task group would wait for a hung call. One
    /// continuation is resumed by whichever task finishes first; the other is cancelled and its result ignored. A
    /// thrown call sets `thrown` and answers `modelFailed`, which the caller reports as `serviceUnavailable`.
    static func reply(
        to request: CleanupModelRequest, cleaner: DictationCleaner, clock: any InsertionClock,
        thrown: OSAllocatedUnfairLock<Bool>
    ) async -> CleanupModelReply {
        let wait = Duration.milliseconds(request.deadlineMilliseconds) + replyGrace
        let slot = OSAllocatedUnfairLock<CheckedContinuation<CleanupModelReply, Never>?>(initialState: nil)
        let finish: @Sendable (CleanupModelReply) -> Void = { reply in
            let continuation = slot.withLock { slot in
                defer { slot = nil }
                return slot
            }
            continuation?.resume(returning: reply)
        }
        var racers: [Task<Void, Never>] = []
        let reply = await withCheckedContinuation { (continuation: CheckedContinuation<CleanupModelReply, Never>) in
            slot.withLock { $0 = continuation }
            racers.append(
                Task {
                    do {
                        finish(try await cleaner.generate(request))
                    } catch {
                        thrown.withLock { $0 = true }
                        finish(CleanupModelReply(text: nil, failure: .modelFailed, modelMilliseconds: nil))
                    }
                })
            racers.append(
                Task {
                    await clock.sleep(for: wait)
                    finish(CleanupModelReply(text: nil, failure: .deadline, modelMilliseconds: nil))
                })
        }
        for racer in racers { racer.cancel() }
        return reply
    }

    private static func milliseconds(_ duration: Duration) -> Int {
        let parts = duration.components
        return max(0, Int((Double(parts.seconds) * 1_000 + Double(parts.attoseconds) / 1e15).rounded()))
    }
}
