#if DEBUG
    import Foundation

    /// What one `make g0` run does (add-dictation-cleanup design.md D13), read from the absolute path after `-HaloG0`.
    /// `fixtures` are absolute paths of 16 kHz mono WAV files, used in turn by pair; `load` names the load condition
    /// (`spin`, `meeting` for a meeting recording with live captions (add-meeting-capture D20), `notes` for the notes
    /// index (add-notes-editor D22), or `idle` for an idle-against-idle control run); `output` is the absolute JSON
    /// lines path.
    struct G0Plan: Codable, Equatable {
        var fixtures: [String]
        var pairs: Int
        var load: String
        var gapMilliseconds: Int
        var output: String

        static func read(_ data: Data) throws -> G0Plan {
            let plan = try JSONDecoder().decode(G0Plan.self, from: data)
            guard !plan.fixtures.isEmpty, plan.pairs > 0, plan.gapMilliseconds >= 0, loads.contains(plan.load)
            else { throw G0PlanError.invalid }
            return plan
        }

        static let loads: Set<String> = ["spin", "notes", "idle", "meeting", LLMConditionLoad.askTwoStreams]

        /// The load for a plan's `load` name; nil for an unknown name, or `meeting` without a service. `meeting`
        /// records over `speech` with `fixture` on both tracks.
        static func makeLoad(
            _ name: String, speech: (any MeetingSpeech)? = nil, fixture: [Float] = []
        ) -> (any G0Load)? {
            switch name {
            case "spin": SpinLoad()
            case "notes": NotesIndexLoad()
            case "idle": IdleLoad(name: "control")
            case "meeting": speech.map { MeetingLoad(speech: $0, fixture: fixture) }
            case LLMConditionLoad.askTwoStreams: LLMConditionLoad(condition: LLMConditionLoad.askTwoStreams)
            default: nil
            }
        }
    }

    enum G0PlanError: Error {
        case invalid
    }

    /// One trial of the run: its pair, whether it runs under the load, and its fixture's index.
    struct G0Trial: Equatable {
        var pair: Int
        var underLoad: Bool
        var fixture: Int
    }

    extension G0Plan {
        /// Pairs in ABBA order (D13): idle then load for an even pair, load then idle for an odd one, so drift over
        /// the run falls evenly on both conditions. A pair's two trials play the same fixture.
        var trials: [G0Trial] {
            (0..<pairs).flatMap { pair in
                let order = pair.isMultiple(of: 2) ? [false, true] : [true, false]
                return order.map { G0Trial(pair: pair, underLoad: $0, fixture: pair % fixtures.count) }
            }
        }
    }

    /// The JSON lines `g0.py report` reads: one per trial and one per background load step.
    enum G0Line {
        struct Trial: Codable, Equatable {
            var pair: Int
            var condition: String
            var fixture: String
            var endToInsertMs: Int?
            var outcome: String
            var cleanup: String?
        }

        struct Step: Codable, Equatable {
            var condition: String
            var stepMs: Double
        }

        static func encode(_ value: some Encodable) -> String {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
            // Plain value types never fail to encode.
            let data = (try? encoder.encode(value)) ?? Data()
            return String(decoding: data, as: UTF8.self) + "\n"
        }
    }
#endif
