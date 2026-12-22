import Foundation
import HaloCore
import HaloPlatform
import HaloUI

/// The learned habits of writing style on the main actor (add-writing-styles-and-languages D8): puts what the store
/// computed in use, says once when a habit changes how Halo writes, and undoes one. The owner's own choice always wins,
/// here and in `WritingStyle.resolve`.
@MainActor final class StyleNotice {
    struct Dependencies {
        var cleanup: CleanupSettings
        /// Nil until the library opens.
        var store: @MainActor () -> PersonalizationStore?
        var post: @MainActor (NoticeCenter.FeatureToast) -> Void
        var retire: @MainActor (String) -> Void
        /// Opens a kind's Writing style sheet in Settings.
        var show: @MainActor (WritingKind) -> Void
        var log: @MainActor (String) -> Void = { HaloLog.app.notice("\($0, privacy: .public)") }
    }

    private let deps: Dependencies

    init(_ deps: Dependencies) { self.deps = deps }

    static func key(_ kind: WritingKind, _ trait: StyleTrait) -> String { "style.\(kind.rawValue).\(trait.rawValue)" }

    /// What Halo will do from now on, named for the trait that changed. Nil for `longer`, which is only ever a default.
    static func message(_ kind: WritingKind, _ trait: StyleTrait, _ style: WritingStyle) -> String? {
        switch trait {
        case .finalPeriod:
            switch style.finalPeriod {
            case .never: "Halo will leave out the final period in \(kind.sentenceName)."
            case .keep: "Halo will keep the final period in \(kind.sentenceName)."
            case .longer: nil
            }
        case .lowercase:
            style.lowercase
                ? "Halo will start sentences in lowercase in \(kind.sentenceName)."
                : "Halo will start sentences with a capital in \(kind.sentenceName)."
        }
    }

    /// Uses `habits` from the next dictation. With `announces`, each trait whose style in use a habit just changed
    /// posts one toast with Undo and Show. A habit that ended leaves no toast behind.
    func publish(_ habits: StyleHabits, announces: Bool) {
        let cleanup = deps.cleanup
        let before = WritingKind.learning.map { ($0, cleanup.writingStyle(for: $0)) }
        cleanup.habits = habits
        for (kind, old) in before {
            let new = cleanup.writingStyle(for: kind)
            let inUse = Set(cleanup.habitsInUse(for: kind).map(\.trait))
            for trait in StyleTrait.allCases {
                guard Self.differs(trait, old, new) else { continue }
                guard inUse.contains(trait), let message = Self.message(kind, trait, new) else {
                    deps.retire(Self.key(kind, trait))
                    continue
                }
                if let value = habits.habit(kind, trait)?.value {
                    deps.log(PersonalizationLogLine.styleHabit(kind, StyleSign(trait: trait, value: value)))
                }
                guard announces else { continue }
                deps.post(
                    NoticeCenter.FeatureToast(
                        key: Self.key(kind, trait), title: message,
                        primary: .init("Undo", hint: "Writes as before and forgets this habit.") { [weak self] in
                            self?.undo(kind, trait, back: old) ?? false
                        },
                        secondary: .init("Show", hint: "Opens this style in Settings.") { [weak self] in
                            self?.deps.show(kind)
                            return true
                        }))
            }
        }
    }

    /// Makes the earlier style the owner's choice and forgets the signs behind the habit, so it does not come back by
    /// itself, not even after Reset Settings. False when the habit no longer decides that style.
    @discardableResult
    func undo(_ kind: WritingKind, _ trait: StyleTrait, back style: WritingStyle? = nil) -> Bool {
        let cleanup = deps.cleanup
        guard cleanup.habitsInUse(for: kind).contains(where: { $0.trait == trait }) else { return false }
        cleanup.choose(trait, from: style ?? .defaults(for: kind), for: kind)
        deps.retire(Self.key(kind, trait))
        if let store = deps.store() { Task { await store.forgetStyle(kind, trait: trait) } }
        return true
    }

    /// Restore Defaults: the kind's style and apps go back, and so do the habits learned for it.
    func restoreDefaults(_ kind: WritingKind) {
        deps.cleanup.restoreDefaults(for: kind)
        for trait in StyleTrait.allCases { deps.retire(Self.key(kind, trait)) }
        if let store = deps.store() { Task { await store.forgetStyle(kind) } }
    }

    private static func differs(_ trait: StyleTrait, _ old: WritingStyle, _ new: WritingStyle) -> Bool {
        switch trait {
        case .finalPeriod: old.finalPeriod != new.finalPeriod
        case .lowercase: old.lowercase != new.lowercase
        }
    }
}
