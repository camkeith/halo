import HaloCore
import HaloModels
import HaloPlatform
import HaloUI

/// Maps the App's facts to `NoticeCatalog` rows (improve-notch-island D16, D25). Pure: names, model names and
/// failure sentences reach HaloUI as plain strings, so HaloUI imports nothing new.
enum NoticeMapping {
    /// What the speech engine's absence means for B4 and B5.
    enum Speech: Equatable {
        /// The model is downloading (`percent`) or not downloaded (nil).
        case notReady(modelName: String, percent: Int?)
        /// The service crashed or could not start.
        case serviceFailed
    }

    /// The facts a failure's row needs besides the failure itself.
    struct Context: Equatable {
        /// The settled session has a committed transcript in Dictations.
        var saved = false
        /// A dictation with no text field also went into today's note (add-notes-editor D17).
        var savedToToday = false
        /// Microphone access is granted; without it a lost microphone is B1, not B2.
        var microphoneAllowed = true
        /// The input's name for B2.
        var device = "The microphone"
        var speech = Speech.serviceFailed
        /// The dictation's audio was kept, so Retry can run (D10); otherwise D11.
        var audioKept = false
        /// The store edition still says where a pasted dictation's words are (add-macos-testflight D3).
        var pasteNoticeDue = false

        init(
            saved: Bool = false, savedToToday: Bool = false, microphoneAllowed: Bool = true,
            device: String = "The microphone", speech: Speech = .serviceFailed, audioKept: Bool = false
        ) {
            self.saved = saved
            self.savedToToday = savedToToday
            self.microphoneAllowed = microphoneAllowed
            self.device = device
            self.speech = speech
            self.audioKept = audioKept
        }
    }

    /// The row for how a dictation ended; nil for an insert, a cancel, a discard or a command. The store edition cannot see
    /// whether a paste landed, so there the first few say where the words are (add-macos-testflight D3).
    static func notice(for outcome: DictationOutcome, context: Context = Context()) -> HaloNotice? {
        switch outcome {
        case .inserted(.unverified) where context.pasteNoticeDue: NoticeCatalog.pasteSent(saved: context.saved)
        case .inserted, .cancelled, .discarded, .command: nil
        case .failed(let failure): notice(for: failure, context: context)
        }
    }

    /// The row for every `DictationFailure` case (D1 to D12, B1, B2, B4, B5).
    static func notice(for failure: DictationFailure, context: Context = Context()) -> HaloNotice {
        switch failure {
        case .copiedInstead(.couldNotType, let app): NoticeCatalog.d1(app: app ?? Self.unknownApp)
        case .copiedInstead(.noTextField, _):
            NoticeCatalog.noField(
                savedTo: NoFieldDestinations(rawValue: 0).union(context.saved ? .dictations : [])
                    .union(context.savedToToday ? .today : []))
        case .copiedInstead(.typingOff, _): NoticeCatalog.d4()
        case .copiedInstead(.appNotAllowed, let app): NoticeCatalog.d5(app: app ?? Self.unknownApp)
        case .notInserted(.focusChanged, _): NoticeCatalog.d6()
        case .notInserted(.pausedTooLong, _): NoticeCatalog.d7()
        case .notInserted(.interrupted, _): NoticeCatalog.d8()
        case .notInserted(.secureField, _): NoticeCatalog.d9()
        case .notInserted(.pasteboardRejected, _): NoticeCatalog.pasteboardRejected()
        case .notInserted(.quitting, _): NoticeCatalog.quitting()
        case .microphoneUnavailable:
            context.microphoneAllowed ? NoticeCatalog.b2(device: context.device) : NoticeCatalog.b1()
        case .noSpeechEngine:
            switch context.speech {
            case .notReady(let name, let percent): NoticeCatalog.b4(modelName: name, percent: percent)
            case .serviceFailed: NoticeCatalog.b5()
            }
        case .transcriptionFailed: context.audioKept ? NoticeCatalog.d10() : NoticeCatalog.d11()
        case .nothingHeard: NoticeCatalog.d12()
        }
    }

    /// A notice as one line of text: the status item's notice line.
    static func line(_ notice: HaloNotice) -> String {
        [notice.title, notice.detail].compactMap { $0 }.joined(separator: " ")
    }

    /// "the app" when the destination is unknown.
    static let unknownApp = "the app"

    // MARK: Health (H1 to H4)

    /// The health facts the P2 rows read.
    struct Health: Equatable {
        var microphone: MicrophoneAccess
        /// The Fn listener's permission is needed and missing.
        var hotkeyMissing: Bool
        var typingOff: Bool
        /// The key listener failed while its permission reads granted: a relaunch retries (H4).
        var listenerFailed: Bool

        init(microphone: MicrophoneAccess, hotkeyMissing: Bool, typingOff: Bool, listenerFailed: Bool) {
            self.microphone = microphone
            self.hotkeyMissing = hotkeyMissing
            self.typingOff = typingOff
            self.listenerFailed = listenerFailed
        }

        /// From a report, as `needsAttention` reads it.
        init(report: HealthReport, listener: ListenerState, skipped: Set<OnboardingStep>) {
            microphone = report.microphone
            let hotkeyNeeded = HaloEdition.isAppStore || report.regime == .protectionOverride || report.scope != .full
            hotkeyMissing = hotkeyNeeded && !report.hotkeyReady && !skipped.contains(.hotkey)
            typingOff = !HaloEdition.isAppStore && report.scope == .notGranted && !skipped.contains(.typing)
            listenerFailed = report.hotkeyReady && listener == .failed
        }

        /// H1 in the words for what macOS answered, or for never having been asked.
        var microphoneNotice: HaloNotice? {
            switch microphone {
            case .granted: nil
            case .notDetermined: NoticeCatalog.h1(neverAsked: true)
            case .denied, .restricted: NoticeCatalog.h1()
            }
        }
    }

    /// What a health or readiness change posts and which keys it resolves.
    struct Diff: Equatable {
        var posts: [HaloNotice] = []
        var resolved: [String] = []
    }

    /// Diff the reports eligible for "Halo Needs Attention". Nil means no health notices are eligible.
    static func health(from old: Health?, to new: Health?) -> Diff {
        var diff = Diff()
        let microphone = new?.microphoneNotice
        if microphone != old?.microphoneNotice {
            if let microphone {
                diff.posts.append(microphone)
            } else if let old = old?.microphoneNotice {
                diff.resolved.append(old.key)
            }
        }
        let rows: [(Bool?, Bool?, HaloNotice)] = [
            (new?.hotkeyMissing, old?.hotkeyMissing, NoticeCatalog.h2()),
            (new?.typingOff, old?.typingOff, NoticeCatalog.h3()),
            (new?.listenerFailed, old?.listenerFailed, NoticeCatalog.h4()),
        ]
        for (now, before, notice) in rows {
            if now == true, before != true {
                diff.posts.append(notice)
            } else if now != true, before == true {
                diff.resolved.append(notice.key)
            }
        }
        return diff
    }

    // MARK: Readiness (M2 to M6)

    /// M2 or M6 for models a download made ready (`downloaded`: ids seen downloading this session, so a launch's
    /// verification never posts), and M3, M4 or M5 for a new failure. Leaving failure retires that notice.
    static func readiness(
        from old: [ModelSpec.ID: ModelReadiness], to new: [ModelSpec.ID: ModelReadiness], downloaded: Set<ModelSpec.ID>,
        name: (ModelSpec.ID) -> String
    ) -> Diff {
        var diff = Diff()
        var ready: [ModelSpec.ID] = []
        for id in Set(old.keys).union(new.keys).sorted() {
            guard new[id] != old[id] else { continue }
            switch new[id] {
            case .ready?:
                diff.resolved.append(NoticeCatalog.modelKey(id))
                if downloaded.contains(id) { ready.append(id) }
            case .failed(let failure)?:
                diff.posts.append(failed(id: id, name: name(id), failure: failure))
            case .missing?, .queued?, .downloading?, .paused?, .verifying?, nil:
                if case .failed? = old[id] { diff.resolved.append(NoticeCatalog.modelKey(id)) }
            }
        }
        if ready.count == 1, let id = ready.first {
            diff.posts.append(NoticeCatalog.m2(modelID: id, modelName: name(id)))
        } else if ready.count > 1 {
            diff.posts.append(NoticeCatalog.m6(count: ready.count))
        }
        return diff
    }

    private static func failed(id: ModelSpec.ID, name: String, failure: ModelStoreFailure) -> HaloNotice {
        switch failure {
        case .insufficientSpace(let required, let available):
            NoticeCatalog.m4(
                modelID: id, modelName: name, neededGB: Double(required) / 1_000_000_000,
                freeGB: Double(available) / 1_000_000_000)
        case .integrity: NoticeCatalog.m5(modelID: id, modelName: name)
        case .offline:
            NoticeCatalog.m3(modelID: id, modelName: name, failureSentence: failure.sentence, canRetry: false)
        case .download, .fileSystem: NoticeCatalog.m3(modelID: id, modelName: name, failureSentence: failure.sentence)
        }
    }
}
