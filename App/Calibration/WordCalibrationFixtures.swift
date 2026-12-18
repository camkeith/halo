#if DEBUG
    import AppKit
    import HaloUI

    /// Every state of the Teach Halo Your Words window for `WindowSnapshot` (add-word-calibration).
    @MainActor enum WordCalibrationFixtures {
        private typealias S = WordCalibrationViewState

        static let entries: [(name: String, make: @MainActor () -> NSWindow)] = [
            ("calibration-words", { window(.words(.init(fields: ["", "", "", "", ""]))) }),
            (
                "calibration-words-typed",
                { window(.words(.init(fields: ["Siobhan", "Kvistad Labs", "kubectl", "", ""]))) }
            ),
            (
                "calibration-words-invalid",
                {
                    window(
                        .words(
                            .init(
                                fields: ["Siobhan", "siobhan", "!!!", "", ""],
                                notes: [1: S.Words.repeatedNote, 2: S.Words.invalidNote])))
                }
            ),
            ("calibration-read", { read(.ready) }),
            ("calibration-read-word", { window(.read(.init(pieces: [word("Siobhan")], count: 2, stage: .ready))) }),
            ("calibration-listening", { read(.listening) }),
            ("calibration-writing", { read(.writing) }),
            ("calibration-microphone", { read(.blocked(.microphone(denied: false))) }),
            ("calibration-microphone-denied", { read(.blocked(.microphone(denied: true))) }),
            ("calibration-model-loading", { read(.blocked(.modelLoading)) }),
            ("calibration-model-missing", { read(.blocked(.modelMissing)) }),
            ("calibration-library-closed", { read(.blocked(.libraryClosed)) }),
            ("calibration-dictating", { read(.blocked(.dictating)) }),
            ("calibration-nothing-heard", { read(.problem(.nothingHeard)) }),
            ("calibration-too-loud", { read(.problem(.tooLoud)) }),
            ("calibration-interrupted", { read(.problem(.interrupted)) }),
            ("calibration-no-input", { read(.problem(.noInputDevice)) }),
            ("calibration-failed", { read(.problem(.failed)) }),
            (
                "calibration-review",
                {
                    review([
                        finding("Siobhan", .misheard("Shevonne"), isOn: true),
                        finding("kubectl", .misheard("cube cuttle"), isOn: true),
                        finding("Priya", .common("pre")), finding("Kvistad", .right), finding("Oyelaran", .unclear),
                    ])
                }
            ),
            ("calibration-review-common", { review([finding("Priya", .common("pre"))]) }),
            ("calibration-review-common-on", { review([finding("Priya", .common("pre"), isOn: true)]) }),
            (
                "calibration-review-nothing-to-save",
                {
                    review([
                        finding("Siobhan", .saved("Shevonne")), finding("Nguyen", .undone("Nuwin")),
                        finding("Shevaun", .otherWord("Siobhan")), finding("Xiomara", .unreadable("Сиомара")),
                        finding("Oyelaran", .missing),
                    ])
                }
            ),
            ("calibration-review-right", { review([finding("Siobhan", .right)]) }),
            ("calibration-review-right-new", { review([finding("Siobhan", .right)], newWords: 1) }),
            (
                "calibration-review-save-failed",
                { review([finding("Siobhan", .misheard("Shevonne"), isOn: true)], failed: true) }
            ),
            ("calibration-check", { read(.ready, isCheck: true) }),
            (
                "calibration-outcome-right",
                {
                    outcome(
                        [("Siobhan", true), ("kubectl", true)],
                        "I was reading about Siobhan and then kubectl this morning.")
                }
            ),
            (
                "calibration-outcome-more",
                {
                    outcome(
                        [("Siobhan", true), ("kubectl", true)],
                        "I was reading about Siobhan and then kubectl this morning.", unchecked: 2)
                }
            ),
            (
                "calibration-outcome-wrong",
                {
                    outcome(
                        [("Siobhan", true), ("kubectl", false)],
                        "I was reading about Siobhan and then cubicle this morning.")
                }
            ),
            (
                "calibration-outcome-boosting",
                { outcome([("kubectl", false)], "I was reading about cubicle this morning.", boosting: true) }
            ),
            ("calibration-added", { window(.finish(.added(2))) }),
            ("calibration-undone", { window(.finish(.undone)) }),
            ("calibration-undo-failed", { window(.finish(.undoFailed)) }),
        ]

        private static func window(_ screen: S.Screen) -> NSWindow {
            WordCalibrationWindowController.makeWindow(state: S(screen), level: { -22 })
        }

        private static func word(_ text: String) -> S.Piece { S.Piece(text, isWord: true) }

        private static func read(_ stage: S.Stage, isCheck: Bool = false) -> NSWindow {
            window(
                .read(
                    .init(
                        pieces: [
                            .init(isCheck ? "I was reading about " : "Please put "), word("Siobhan"),
                            .init(" and then "),
                            word("kubectl"), .init(isCheck ? " this morning." : " on the list."),
                        ], number: 1, count: isCheck ? 1 : 3, isCheck: isCheck, stage: stage, saved: isCheck ? 2 : 0)))
        }

        private static func finding(_ word: String, _ result: S.Result, isOn: Bool = false) -> S.Finding {
            S.Finding(id: word, word: word, result: result, isOn: isOn)
        }

        private static func review(_ findings: [S.Finding], newWords: Int = 0, failed: Bool = false) -> NSWindow {
            window(.review(.init(findings: findings, newWords: newWords, failed: failed)))
        }

        private static func outcome(
            _ checked: [(String, Bool)], _ wrote: String, unchecked: Int = 0, boosting: Bool = false
        ) -> NSWindow {
            window(
                .outcome(
                    .init(
                        checked: checked.map { .init(word: $0.0, isRight: $0.1) }, wrote: wrote, unchecked: unchecked,
                        offersBoosting: boosting)))
        }
    }
#endif
