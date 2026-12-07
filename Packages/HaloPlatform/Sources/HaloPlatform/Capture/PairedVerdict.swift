import Foundation

/// The gate of the paired regression check (add-capture-hub D12; spec "Dictation never gets slower" and "Warm
/// and finish limits"): nearest-rank p50 and p95 per path, condition and metric, and one pass or fail. Used by
/// `PairedCaptureCheck` (synthetic), `insbench capture --paired` (device) and `insbench capture --verdict-real-app`
/// (the real app's logs), so the three forms share one definition of the gate.
package struct PairedVerdict: Sendable {
    package enum Mode: Sendable {
        /// In process, synthetic input: p50 tolerance 0.5 ms for key-down to audio and delivery.
        case synthetic
        /// The real input device, no keys: start p95 plus 3 ms and at most 100 ms, delivery p50 below legacy.
        case device
        /// The real app's logs, cold only: `keyToAudioMs` (p50 tolerance 2 ms) and `endToInsertMs`, plus the
        /// headline end-of-speech budget.
        case realApp
    }

    package enum Path: String, Sendable, CaseIterable { case hub, old }
    package enum Condition: String, Sendable, CaseIterable { case cold, warm }
    package enum Metric: String, Sendable, CaseIterable {
        /// Key-down (or start) to the first delivered sample's host time.
        case keyToAudioMs
        /// Key-down (or start) to the arrival of the first chunk (or sample) at the consumer.
        case keyToDeliveredMs
        /// Stop to the inserter's result.
        case endToInsertMs
        /// `finishRecording(through:)` to the stream's end (hub only).
        case finishMs
    }

    package struct Key: Hashable, Sendable {
        package let path: Path
        package let condition: Condition
        package let metric: Metric

        package init(_ path: Path, _ condition: Condition, _ metric: Metric) {
            self.path = path
            self.condition = condition
            self.metric = metric
        }
    }

    package struct Summary: Sendable, Equatable {
        package let count: Int
        package let p50: Double
        package let p95: Double
    }

    package let mode: Mode
    package let summaries: [Key: Summary]
    /// The names of the rules that failed, in evaluation order; empty when the gate passes.
    package let failures: [String]

    package var passed: Bool { failures.isEmpty }

    /// Nearest-rank percentile (`p` in 0 to 100) of `values`; nil when there are none.
    package static func percentile(_ p: Double, of values: [Double]) -> Double? {
        guard !values.isEmpty else { return nil }
        let sorted = values.sorted()
        let rank = Int((p / 100 * Double(sorted.count)).rounded(.up))
        return sorted[min(max(rank, 1), sorted.count) - 1]
    }

    /// Evaluates the gate over per-path, per-condition, per-metric samples in milliseconds.
    package init(_ samples: [Key: [Double]], mode: Mode) {
        self.mode = mode
        var summaries: [Key: Summary] = [:]
        for (key, values) in samples {
            if let p50 = Self.percentile(50, of: values), let p95 = Self.percentile(95, of: values) {
                summaries[key] = Summary(count: values.count, p50: p50, p95: p95)
            }
        }
        self.summaries = summaries
        failures = Self.rules(summaries, mode: mode)
    }

    private static func rules(_ s: [Key: Summary], mode: Mode) -> [String] {
        var failed: [String] = []
        func check(_ ok: Bool, _ name: String) { if !ok { failed.append(name) } }
        // A tiny slack so a bound met exactly is not lost to floating-point rounding.
        func atMost(_ value: Double, _ bound: Double) -> Bool { value <= bound + 1e-9 }

        let conditions = Condition.allCases.filter { c in Metric.allCases.contains { s[Key(.hub, c, $0)] != nil } }
        if conditions.isEmpty { return ["noSamples"] }
        // The synthetic run measures both conditions, so a run without one of them cannot pass.
        if mode == .synthetic {
            for c in Condition.allCases where !conditions.contains(c) { failed.append("\(c.rawValue).missing") }
        }
        let compared: [Metric] =
            switch mode {
            case .synthetic: [.keyToAudioMs, .keyToDeliveredMs, .endToInsertMs]
            case .device: [.keyToAudioMs, .keyToDeliveredMs]
            case .realApp: [.keyToAudioMs, .endToInsertMs]
            }

        for c in conditions {
            let tag = c.rawValue
            for metric in compared {
                guard let hub = s[Key(.hub, c, metric)], let old = s[Key(.old, c, metric)] else {
                    failed.append("\(tag).\(metric.rawValue).missing")
                    continue
                }
                let name = "\(tag).\(metric.rawValue)"
                switch (mode, metric) {
                case (_, .endToInsertMs):
                    check(atMost(hub.p50, old.p50), "\(name).p50")
                    check(atMost(hub.p95, old.p95 + 2), "\(name).p95")
                case (.device, .keyToAudioMs):
                    check(atMost(hub.p95, old.p95 + 3), "\(name).p95")
                    check(atMost(hub.p95, 100), "\(name).limit")
                case (.device, _):
                    check(hub.p50 < old.p50, "\(name).p50")
                    check(atMost(hub.p95, old.p95 + 2), "\(name).p95")
                default:
                    let tolerance = mode == .synthetic ? 0.5 : 2
                    check(atMost(hub.p50, old.p50 + tolerance), "\(name).p50")
                    check(atMost(hub.p95, old.p95 + 2), "\(name).p95")
                }
            }
            if c == .warm {
                if let audio = s[Key(.hub, c, .keyToAudioMs)] {
                    check(atMost(audio.p95, 12), "warm.keyToAudioMs.limit")
                }
                // One 100 ms chunk plus two 10.67 ms IO cycles: the cycle that holds the chunk's last sample, and
                // the next one when the converter's look-ahead still holds that sample (D12).
                if let delivered = s[Key(.hub, c, .keyToDeliveredMs)] {
                    check(atMost(delivered.p95, 122), "warm.keyToDeliveredMs.limit")
                }
            }
            if let finish = s[Key(.hub, c, .finishMs)] {
                check(atMost(finish.p95, 25), "\(tag).finishMs.limit")
            } else if mode != .realApp {
                failed.append("\(tag).finishMs.missing")
            }
            if mode == .realApp, let end = s[Key(.hub, c, .endToInsertMs)] {
                check(atMost(end.p50, 300) && atMost(end.p95, 500), "\(tag).endToInsertMs.budget")
            }
        }
        return failed
    }

    /// The real-app verdict (D12 item 3) from each path's `log show` output: `keyToAudioMs=` from the
    /// `dictation audio` lines and `endToInsertMs=` from the `dictation done` lines (a `none` is skipped), all in
    /// the cold condition.
    package static func realApp(hubLog: String, legacyLog: String) -> PairedVerdict {
        var samples: [Key: [Double]] = [:]
        for (path, log) in [(Path.hub, hubLog), (Path.old, legacyLog)] {
            for line in log.split(whereSeparator: \.isNewline) {
                if line.contains("dictation audio "), let value = number(after: "keyToAudioMs=", in: line) {
                    samples[Key(path, .cold, .keyToAudioMs), default: []].append(value)
                }
                if line.contains("dictation done "), let value = number(after: "endToInsertMs=", in: line) {
                    samples[Key(path, .cold, .endToInsertMs), default: []].append(value)
                }
            }
        }
        return PairedVerdict(samples, mode: .realApp)
    }

    private static func number(after field: String, in line: Substring) -> Double? {
        guard let range = line.range(of: field) else { return nil }
        return Double(line[range.upperBound...].prefix { !$0.isWhitespace })
    }

    /// One JSON object: every summary as `"<path>.<condition>.<metric>":{"n":..,"p50":..,"p95":..}` (the old path
    /// is named `legacy` outside synthetic mode, as the device and real-app runs name it), then
    /// `extra` (raw JSON values), then `"verdict":"pass|fail"` and, on a fail, the first failed rule.
    package func jsonLine(extra: [(String, String)] = []) -> String {
        let sorted = summaries.sorted {
            ($0.key.path.rawValue, $0.key.condition.rawValue, $0.key.metric.rawValue)
                < ($1.key.path.rawValue, $1.key.condition.rawValue, $1.key.metric.rawValue)
        }
        var fields = sorted.map { key, s -> String in
            let p50 = String(format: "%.2f", s.p50)
            let p95 = String(format: "%.2f", s.p95)
            let path = key.path == .old && mode != .synthetic ? "legacy" : key.path.rawValue
            let name = "\(path).\(key.condition.rawValue).\(key.metric.rawValue)"
            return "\"\(name)\":{\"n\":\(s.count),\"p50\":\(p50),\"p95\":\(p95)}"
        }
        fields += extra.map { "\"\($0.0)\":\($0.1)" }
        fields.append("\"verdict\":\"\(passed ? "pass" : "fail")\"")
        if let first = failures.first { fields.append("\"failedRule\":\"\(first)\"") }
        return "{" + fields.joined(separator: ",") + "}"
    }
}
