import AppKit
import HaloCore

/// Every notice Halo shows, one factory per row of report 17 §5.2 plus D16's additions (D13, T1, C2).
///
/// Names and sentences arrive as plain `String`s (D25): the App passes app and device names, the model or
/// engine display name and `ModelStoreFailure.sentence`, so HaloUI imports nothing new. Lives follow D16's
/// rule: P0 8 s, a P1 with an action 6 s and without one 4 s, P2 6 s, P3 4 s, C2 1.5 s.
public enum NoticeCatalog {
    private typealias Action = HaloNotice.Action

    // MARK: Actions

    private static let openPrivacy = Action(
        symbol: "arrow.up.forward.app", verb: "Open Privacy & Security", effect: .openPrivacy,
        activates: .systemSettings)
    private static var typingAccess: Action {
        if #available(macOS 27.3, *) {
            return Action(
                symbol: "character.cursor.ibeam", verb: "Choose an App…", effect: .openPrivacy, activates: .halo)
        }
        return openPrivacy
    }
    private static let openModels = Action(
        symbol: "arrow.down.circle", verb: "Open Models in Settings", effect: .openModels, activates: .halo)
    private static let chooseMicrophone = Action(
        symbol: "mic.and.signal.meter", verb: "Choose a microphone", effect: .chooseMicrophone, activates: .none)
    private static let openInDictations = Action(
        symbol: "tray.full", verb: "Open in Dictations", effect: .openLastDictation, activates: .halo)
    private static let openTodayNote = Action(
        symbol: "note.text", verb: "Open Today", effect: .openToday, activates: .halo)
    private static let pasteIntoCurrentApp = Action(
        symbol: "text.insert", verb: "Paste into the current app", effect: .pasteLast, activates: .none)

    private static func pasteInto(_ app: String) -> Action {
        var action = Action(symbol: "text.insert", verb: "Paste into \(app)", effect: .pasteLast, activates: .none)
        let name = fittedName(app, width: 160, font: .systemFont(ofSize: 11))
        if name != app { action.shortVerb = "Paste into \(name)" }
        return action
    }

    /// The queue carries only generic copy and an opaque token for Teach Halo and dictionary changes.
    public static func personal(id: UUID, confirmation: Bool, actionable: Bool) -> HaloNotice {
        let title = confirmation ? "Teach Halo needs confirmation." : "Dictionary update."
        let action =
            actionable
            ? Action(
                symbol: confirmation ? "plus" : "arrow.uturn.backward", verb: confirmation ? "Add" : "Undo",
                effect: .personal, activates: .none) : nil
        var notice = make(.personal, key: "personal", .p1, .info, nil, title, nil, action, home: .none)
        notice.personalID = id
        return notice
    }

    public enum LibraryOutcome: Hashable, Sendable {
        public enum Refusal: String, Sendable {
            case tagExists = "Another tag already has one of the new names."
            case invalidFolder = "Another folder in the same place already has that name, or the folder is gone."
            case invalidTag = "Tags use letters, digits, _ and -, with / between levels."
            case failed = "Halo couldn't save the change to your library."
            /// A note's edits could not be saved (add-notes-editor D7).
            case notesNotSaved = "Halo couldn't save your edits. Reopen the note to retry."
        }

        public enum UndoFailure: Sendable { case erased, expired, inMemory, failed }

        public enum Revert: String, Sendable {
            case undo = "Undo"
            case redo = "Redo"

            var past: String { self == .undo ? "undone" : "redone" }
        }

        case changeNotMade(Refusal)
        case revertUnavailable(Revert, UndoFailure, partial: Bool)
        case keptLaterChange(Revert)
        case dictationDeleteRefused(session: UUID?)
        case dictationCleanupIncomplete
        /// Forget on a person or company erased nothing.
        case forgetRefused
        /// The record is gone, but the library file could not be cleaned after it.
        case forgetIncomplete
        /// An erase that stopped partway, after something was erased for good.
        case erasureIncomplete(Erasure)

        public enum Erasure: String, Sendable {
            case item = "The item was erased. Halo will finish cleaning up."
            case selection = "Some items may already be erased. Anything left was kept. Halo will finish cleaning up."
            case trash =
                "Some items may already be erased. Anything left is still in Trash. Halo will finish cleaning up."
        }
    }

    public static func library(_ outcome: LibraryOutcome) -> HaloNotice {
        let copy: (key: String, title: String, detail: String)
        switch outcome {
        case .changeNotMade(let reason):
            copy = ("library.write", "This change wasn't made", reason.rawValue)
        case .revertUnavailable(let operation, let reason, let partial):
            let verb = operation.rawValue.lowercased()
            let detail: String
            let subject = partial ? "Part of this change" : "This change"
            switch reason {
            case .erased: detail = "\(subject) can't be \(operation.past) because a note in it was erased."
            case .inMemory: detail = "\(subject) can't be \(operation.past) because another memory already says it."
            case .expired: detail = "\(subject) is too old to \(verb)."
            case .failed:
                let inverse = operation == .undo ? "Redo" : "Undo"
                let message =
                    partial
                    ? "\(inverse) is available for the steps Halo completed."
                    : "This attempt added no \(inverse) command."
                return operationResult(key: "library.\(verb)", title: "\(operation.rawValue) stopped", detail: message)
            }
            let title = partial ? "Part of this change was \(operation.past)" : "Nothing was \(operation.past)"
            copy = ("library.\(verb)", title, detail)
        case .keptLaterChange(let operation):
            copy = (
                "library.\(operation.rawValue.lowercased())", "Part of this change was kept",
                "It changed again afterward, so \(operation.rawValue) left the newer version."
            )
        case .dictationDeleteRefused(let session):
            var notice = operationResult(
                key: "library.erasure", title: "Couldn't delete this dictation", detail: "The dictation was kept.")
            notice.sourceSessionID = session
            return notice
        case .dictationCleanupIncomplete:
            copy = ("library.erasure", "Erasure incomplete", "Dictation removed. Some data could not be erased.")
        case .forgetRefused:
            copy = ("library.forget", "Couldn't forget this record", "Nothing was erased. Try Forget again.")
        case .forgetIncomplete:
            copy = ("library.forget", "Erasure incomplete", "Record removed. Some data could not be erased.")
        case .erasureIncomplete(let erasure):
            // The bar and the notch have room for one sentence; the toast and VoiceOver get all of it.
            return make(
                .operationResult, key: "library.erasure", .p1, .warning, nil, "Erasure incomplete",
                "Halo will finish cleaning up.", nil, home: .none, fullDetail: erasure.rawValue)
        }
        return operationResult(key: copy.key, title: copy.title, detail: copy.detail)
    }

    public static func operationResult(key: String, title: String, detail: String?) -> HaloNotice {
        make(.operationResult, key: key, .p1, .warning, nil, title, detail, nil, home: .none)
    }

    /// The key prefix that keeps feature toasts apart from the catalog's own keys.
    public static let featureKeyPrefix = "feature."

    /// A toast another feature posts through `NoticeCenter.postToast` (Ask answers, meeting stops and recoveries).
    /// The words are the feature's predefined copy and counts, never transcript text, a file path or clipboard
    /// contents. `actionVerb` names the primary action; its effect runs only through the live toast. P0 is
    /// reserved for the dictation hotkey, so a feature toast is P1 at most. `announcement` replaces the spoken
    /// text when the feature has its own sentence for VoiceOver (the call offer names its chord, D10); the
    /// priority stays the one the tier and role give.
    public static func feature(
        id: UUID, key: String, title: String, detail: String?, tier: HaloNotice.Tier = .p1,
        role: HaloNotice.Role = .info, actionVerb: String? = nil, life: TimeInterval? = nil,
        announcement: String? = nil
    ) -> HaloNotice {
        let action = actionVerb.map { Action(symbol: "arrow.up.right", verb: $0, effect: .feature, activates: .none) }
        var notice = make(
            .operationResult, key: featureKeyPrefix + key, max(tier, .p1), role, nil, title, detail, action,
            home: .none)
        if let life, life > 0 { notice.life = life }
        if let announcement, !announcement.isEmpty { notice.announce.text = announcement }
        notice.featureID = id
        return notice
    }

    // MARK: P0, blockers at the hotkey

    /// B1: the hotkey with Microphone not granted.
    public static func b1() -> HaloNotice {
        make(
            .b1, key: "blocker", .p0, .error, .symbol("mic.slash"), "Halo can't hear you yet.",
            "Allow the microphone.", openPrivacy, home: .attention)
    }

    /// B2: the capture device failed or vanished.
    public static func b2(device: String) -> HaloNotice {
        let name = fittedName(device, width: 160, font: .systemFont(ofSize: 12))
        return make(
            .b2, key: "blocker", .p0, .error, .symbol("mic.slash"), "Microphone unavailable.", "\(name) stopped.",
            chooseMicrophone, home: .menuLine, fullDetail: name == device ? nil : "\(device) stopped.")
    }

    /// B4: no usable engine. `percent` is the download's progress, nil when nothing is downloading.
    public static func b4(modelName: String, percent: Int?) -> HaloNotice {
        let trailing: HaloNotice.Trailing = percent.map { .figure("\($0)%") } ?? .symbol("arrow.down.circle")
        let detail = percent.map { "\(modelName) \($0)% downloaded." } ?? "Not downloaded."
        return make(
            .b4, key: "blocker", .p0, .warning, trailing, "The speech model isn't ready.", detail, openModels,
            home: .models)
    }

    /// B5: the speech service crashed or could not start.
    public static func b5() -> HaloNotice {
        make(
            .b5, key: "blocker", .p0, .error, .symbol("arrow.clockwise"), "Speech couldn't start.",
            "Halo is restarting it.",
            Action(symbol: "arrow.clockwise", verb: "Try again", effect: .restartSpeech, activates: .none),
            home: .diagnostics)
    }

    // MARK: P1, dictation outcomes

    /// D1: `copiedInstead(.couldNotType, app)`.
    public static func d1(app: String) -> HaloNotice {
        let name = fittedName(app, width: appNameWidth, font: .systemFont(ofSize: 13, weight: .medium))
        return make(
            .d1, key: "outcome", .p1, .warning, .symbol("doc.on.clipboard"), "Couldn't type into \(name).",
            "Copied. Press \u{2318}V to paste.", pasteInto(app), home: .menuLine,
            fullTitle: name == app ? nil : "Couldn't type into \(app).")
    }

    /// D2: no text field, and the dictation is kept in Dictations.
    public static func d2() -> HaloNotice {
        make(
            .d2, key: "outcome", .p1, .info, .symbol("tray.and.arrow.down"), "No text field.",
            "Saved to Dictations.", openInDictations, home: .dictations)
    }

    /// D3: no text field, and the dictation is not kept (history off, the library closed, the journal failed).
    public static func d3() -> HaloNotice {
        make(
            .d3, key: "outcome", .p1, .info, .symbol("doc.on.clipboard"), "No text field.",
            "Copied. Press \u{2318}V to paste.", nil, home: .menuLine)
    }

    /// D2 or D3 by where a dictation with no text field was kept (add-notes-editor D17). Today's note, alone or with
    /// Dictations, says so, and Open shows today's note.
    public static func noField(savedTo: NoFieldDestinations) -> HaloNotice {
        switch (savedTo.contains(.dictations), savedTo.contains(.today)) {
        case (true, false): d2()
        case (false, false): d3()
        case (let dictations, true):
            make(
                .d2, key: "outcome", .p1, .info, .symbol("tray.and.arrow.down"), "No text field.",
                dictations ? "Saved to Dictations and Today." : "Saved to Today.", openTodayNote,
                home: dictations ? .dictations : .menuLine)
        }
    }

    /// The store edition's paste (add-macos-testflight D3). Nothing there can tell whether a text field took it. The
    /// words were copied first, so they are still on the clipboard. `saved` is false when Dictations keeps nothing.
    public static func pasteSent(saved: Bool) -> HaloNotice {
        make(
            saved ? .d2 : .d3, key: "outcome", .p1, .info, .symbol("doc.on.clipboard"), "Paste sent.",
            saved
                ? "Not there? Press \u{2318}V, or see Dictations."
                : "Not there? Press \u{2318}V, or use Paste Last Transcript.",
            nil, home: saved ? .dictations : .menuLine)
    }

    /// The pasteboard rejected the payload before Halo could send the paste shortcut.
    public static func pasteboardRejected() -> HaloNotice {
        make(
            .pasteboardRejected, key: "outcome", .p1, .warning, nil, "Not inserted.",
            "Couldn't write to the clipboard.", pasteIntoCurrentApp, home: .menuLine)
    }

    /// `notInserted(.quitting)`: a dictation's or Paste Last's turn came while Halo was quitting, and the quit was then
    /// cancelled. Shown only after that cancel, never while Halo saves notes or asks its quit questions
    /// (add-voice-commands round 7, notes audit 1).
    public static func quitting() -> HaloNotice {
        make(
            .quitting, key: "outcome", .p1, .info, nil, "Not inserted.", "Halo was quitting.", pasteIntoCurrentApp,
            home: .menuLine)
    }

    /// D4: `copiedInstead(.typingOff)`.
    public static func d4() -> HaloNotice {
        if HaloEdition.isAppStore {
            // Copying is how the store edition works without the paste permission, so nothing is wrong.
            return make(
                .d4, key: "outcome", .p1, .info, .symbol("doc.on.clipboard"), "Copied.", "Press \u{2318}V to paste.",
                nil, home: .menuLine)
        }
        return make(
            .d4, key: "outcome", .p1, .warning, .symbol("doc.on.clipboard"), "Halo can't type yet.",
            "Copied. Press ⌘V to paste.", typingAccess, home: .attention)
    }

    /// D5: `copiedInstead(.appNotAllowed, app)`.
    public static func d5(app: String) -> HaloNotice {
        let name = fittedName(app, width: appNameWidth, font: .systemFont(ofSize: 13, weight: .medium))
        return make(
            .d5, key: "outcome", .p1, .warning, .symbol("doc.on.clipboard"), "Halo can't type into \(name).",
            "Copied. Press ⌘V to paste.", typingAccess, home: .diagnostics,
            fullTitle: name == app ? nil : "Halo can't type into \(app).")
    }

    /// D6: `notInserted(.focusChanged)`.
    public static func d6() -> HaloNotice {
        make(
            .d6, key: "outcome", .p1, .warning, nil, "Not inserted.", "You switched apps.", pasteIntoCurrentApp,
            home: .menuLine)
    }

    /// D7: `notInserted(.pausedTooLong)`.
    public static func d7() -> HaloNotice {
        make(
            .d7, key: "outcome", .p1, .warning, nil, "Not inserted.", "Paused too long.", pasteIntoCurrentApp,
            home: .menuLine)
    }

    /// D8: `notInserted(.interrupted)`; `NoticeQueue` keeps it through the lock and shows it once after unlock.
    public static func d8() -> HaloNotice {
        make(
            .d8, key: "outcome", .p1, .info, nil, "Not inserted.", "Interrupted by sleep.", pasteIntoCurrentApp,
            home: .menuLine)
    }

    /// D9: `notInserted(.secureField)`. Never offers Paste: the words were not kept (fix-secure-field-history D5).
    public static func d9() -> HaloNotice {
        make(
            .d9, key: "outcome", .p1, .info, nil, "Not typed into a password field, and not kept.", nil, nil,
            home: .menuLine)
    }

    /// D10: transcription failed with the audio kept. Retry runs in place; after a failed retry (`retried`)
    /// the action opens the dictation in Dictations instead.
    public static func d10(retried: Bool = false) -> HaloNotice {
        let action =
            retried
            ? openInDictations
            : Action(symbol: "arrow.clockwise", verb: "Retry", effect: .retryTranscription, activates: .none)
        return make(
            .d10, key: "outcome", .p1, .error, nil, "Couldn't transcribe.", "Audio kept.", action,
            home: .dictations)
    }

    /// D11: transcription failed with no audio kept.
    public static func d11() -> HaloNotice {
        make(.d11, key: "outcome", .p1, .error, nil, "Couldn't transcribe that.", nil, nil, home: .menuLine)
    }

    /// D12: nothing heard. Its home is the notice line with Choose a microphone and the status figure.
    public static func d12() -> HaloNotice {
        make(
            .d12, key: "outcome", .p1, .info, .symbol("mic.slash"), "Halo heard nothing.", "Check the microphone.",
            chooseMicrophone, home: .menuLine)
    }

    /// D13: an in-place retry succeeded.
    public static func d13(app: String) -> HaloNotice {
        make(
            .d13, key: "outcome", .p1, .info, .symbol("checkmark"), "Transcribed.", nil, pasteInto(app), home: .menuLine
        )
    }

    /// C1: Hide for 1 hour, or until Halo relaunches. Never posted for Hide While Presenting.
    public static func c1(untilRelaunch: Bool) -> HaloNotice {
        make(
            .c1, key: "hidden", .p1, .info, .symbol("eye.slash"),
            untilRelaunch ? "Halo is hidden until Halo relaunches." : "Halo is hidden for 1 hour.", nil,
            Action(symbol: "eye", verb: "Show Halo", effect: .showHalo, activates: .none), home: .statusMenu)
    }

    /// T1: the one-time discovery tip. `chord` is the bound Show Halo Controls shortcut.
    public static func t1(chord: String) -> HaloNotice {
        make(
            .t1, key: "tip", .p1, .info, .symbol("hand.point.up.left"), "Point here for Paste, Copy and more.",
            "Or press \(chord).", nil, home: .none)
    }

    // MARK: P2, needs attention

    /// H1: Microphone no longer granted.
    public static func h1() -> HaloNotice {
        make(
            .h1, key: "health.microphone", .p2, .error, .symbol("mic.slash"), "Halo lost microphone access.",
            "Dictation can't start.", openPrivacy, home: .attention)
    }

    /// H2: the Fn listener is off where the flow needs it.
    public static func h2() -> HaloNotice {
        make(
            .h2, key: "health.fn", .p2, .warning, .symbol("fn"), "Halo can't hear the Fn key.",
            "Dictation won't start.", openPrivacy, home: .attention)
    }

    /// H3: the typing scope dropped.
    public static func h3() -> HaloNotice {
        make(
            .h3, key: "health.typing", .p2, .warning, .symbol("character.cursor.ibeam"), "Halo can't type into apps.",
            "Dictations will be copied.", typingAccess, home: .attention)
    }

    /// H4: a stale grant needs Quit and Reopen.
    public static func h4() -> HaloNotice {
        make(
            .h4, key: "health.reopen", .p2, .warning, .symbol("arrow.triangle.2.circlepath"),
            "Reopen Halo to finish.", nil,
            Action(
                symbol: "arrow.triangle.2.circlepath", verb: "Quit and reopen Halo", effect: .quitAndReopen,
                activates: .none),
            home: .attention)
    }

    /// H5: the library could not open.
    public static func h5() -> HaloNotice {
        make(
            .h5, key: "library", .p2, .warning, .symbol("exclamationmark.lock"), "Couldn't open your library.",
            "Dictations aren't being kept.",
            Action(symbol: "tray.full", verb: "Open Dictations", effect: .openDictations, activates: .halo),
            home: .dictations)
    }

    /// L1: launch recovery finished; coalesces under the key `recovered`.
    public static func l1(count: Int) -> HaloNotice {
        make(
            .l1, key: "recovered", .p2, .info, .symbol("tray.and.arrow.down"),
            count == 1 ? "Recovered 1 dictation." : "Recovered \(count) dictations.", nil,
            Action(symbol: "tray.full", verb: "Open in Dictations", effect: .openRecovered, activates: .halo),
            home: .dictations)
    }

    /// M3: a download failed. `failureSentence` is `ModelStoreFailure.sentence`.
    public static func m3(
        modelID: String, modelName: String, failureSentence: String, canRetry: Bool = true
    ) -> HaloNotice {
        let retry = Action(symbol: "arrow.clockwise", verb: "Try again", effect: .downloadModel, activates: .none)
        return make(
            .m3, key: modelKey(modelID), .p2, .warning, .symbol("arrow.down.circle"),
            "Couldn't download \(modelName).", failureSentence, canRetry ? retry : nil, home: .models)
    }

    /// M4: not enough space. Sizes are in GB.
    public static func m4(modelID: String, modelName: String, neededGB: Double, freeGB: Double) -> HaloNotice {
        make(
            .m4, key: modelKey(modelID), .p2, .warning, .symbol("arrow.down.circle"),
            "Not enough space for \(modelName).",
            "Needs \(gigabytes(neededGB)) GB free. \(gigabytes(freeGB)) GB is free.",
            openModels, home: .models)
    }

    /// M5: a download failed its integrity check.
    public static func m5(modelID: String, modelName: String) -> HaloNotice {
        make(
            .m5, key: modelKey(modelID), .p2, .error, .symbol("arrow.down.circle"), "\(modelName) failed its check.",
            "Halo discarded it.",
            Action(symbol: "arrow.clockwise", verb: "Download again", effect: .downloadModel, activates: .none),
            home: .models)
    }

    // MARK: P3, background

    /// M2: a user-started download became ready. Shares the model's key, so it replaces a queued M3. A language model has
    /// nothing to do with dictation, and Halo checks that it runs only now, so its notice says no more than it knows.
    public static func m2(modelID: String, modelName: String, downloadOnly: Bool = false) -> HaloNotice {
        make(
            .m2, key: modelKey(modelID), .p3, .info, .symbol("checkmark"),
            downloadOnly ? "\(modelName) is downloaded." : "\(modelName) is ready.",
            downloadOnly ? nil : "Dictation runs on this Mac.", nil, home: .models)
    }

    /// M6: several models became ready together.
    public static func m6(count: Int) -> HaloNotice {
        make(
            .m6, key: "models", .p3, .info, .symbol("checkmark"), "\(count) models are ready.", nil, nil, home: .models)
    }

    /// C2: Hide While Presenting turned off. Compact only, exempt from the P3 rate limit.
    public static func c2() -> HaloNotice {
        make(.c2, key: "hidden", .p3, .info, .symbol("eye"), "Halo is showing again.", nil, nil, home: .none)
    }

    // MARK: Rules

    /// The Standard life for a row (D16): lives follow the action, not the role.
    public static func life(row: HaloNotice.Row, tier: HaloNotice.Tier, hasAction: Bool) -> TimeInterval {
        if row == .c2 { return 1.5 }
        switch tier {
        case .p0: return 8
        case .p1: return hasAction ? 6 : 4
        case .p2: return 6
        case .p3: return 4
        }
    }

    public static func modelKey(_ modelID: String) -> String { "model.\(modelID)" }

    private static func gigabytes(_ value: Double) -> String { String(format: "%.1f", value) }

    /// The app's name in a title: with either sentence it fills the notch's 308 pt line, and the bar's card wraps it.
    /// "Visual Studio Code" takes 117 pt.
    private static let appNameWidth: CGFloat = 176

    /// Give dynamic names their own budget, so the sentence and its punctuation stay visible.
    private static func fittedName(_ name: String, width: CGFloat, font: NSFont) -> String {
        func fits(_ text: String) -> Bool {
            (text as NSString).size(withAttributes: [.font: font]).width <= width
        }
        guard !fits(name) else { return name }
        let characters = Array(name)
        var low = 0
        var high = max(0, characters.count - 1)
        var fitted = "\u{2026}"
        while low <= high {
            let count = low + (high - low) / 2
            let candidate =
                String(characters.prefix((count + 1) / 2)) + "\u{2026}" + String(characters.suffix(count / 2))
            if fits(candidate) {
                fitted = candidate
                low = count + 1
            } else {
                high = count - 1
            }
        }
        return fitted
    }

    private static func make(
        _ row: HaloNotice.Row, key: String, _ tier: HaloNotice.Tier, _ role: HaloNotice.Role,
        _ trailing: HaloNotice.Trailing?, _ title: String, _ detail: String?, _ action: Action?,
        home: HaloNotice.Home, fullTitle: String? = nil, fullDetail: String? = nil
    ) -> HaloNotice {
        let spoken = [fullTitle ?? title, fullDetail ?? detail].compactMap { $0 }.joined(separator: " ")
        let urgent = tier == .p0 || (tier == .p1 && role != .info)
        var notice = HaloNotice(
            row: row, key: key, tier: tier, role: role, trailing: trailing, title: title, detail: detail,
            action: action, life: life(row: row, tier: tier, hasAction: action != nil), home: home,
            announce: .init(text: spoken, priority: urgent ? .high : .medium))
        notice.fullTitle = fullTitle
        notice.fullDetail = fullDetail
        return notice
    }
}
