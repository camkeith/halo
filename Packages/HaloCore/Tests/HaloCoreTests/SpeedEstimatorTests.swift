import Foundation
import HaloCore
import Testing

@Suite struct SpeedEstimatorTests {
    // Fixture geometry. decodeBytesPerToken is the 4B's safetensors bytes (D14) and the 35B-A3B's computed active
    // bytes per token; the other fields only matter for memory.
    static let geometry4B = ModelGeometry(
        textWeightBytes: 2_367_000_000, decodeBytesPerToken: 3_034_300_695, kvBytesPerToken: 32_768,
        fixedStateBytes: 50_000_000, maxContext: 262_144)
    static let geometry35B = ModelGeometry(
        textWeightBytes: 19_500_000_000, decodeBytesPerToken: 1_640_000_000, kvBytesPerToken: 20_480,
        fixedStateBytes: 60_000_000, maxContext: 262_144)

    private static func measurement(_ model: String, chip: String, prefill: Double, decode: Double)
        -> SpeedMeasurement
    {
        SpeedMeasurement(
            modelID: model, chip: chip, memoryGB: 48, onCharger: true, lowPower: false, loadSeconds: 1,
            loadBytesPerSecond: 2e9, prefillTokPerSec: prefill, decodeTokPerSec: decode, spreadPercent: 1,
            peakBytes: 3_000_000_000, date: Date(timeIntervalSinceReferenceDate: 0))
    }

    @Test func measuredHereWins() {
        let measured = Self.measurement(HardwareModelTiers.qwen4B, chip: "Apple M4", prefill: 400, decode: 30)
        let estimate = SpeedEstimator.rates(
            model: HardwareModelTiers.qwen4B, geometry: Self.geometry4B, architecture: .dense, chip: .m4,
            measured: measured, lab: nil)
        #expect(estimate == SpeedEstimate(prefillTokPerSec: 400, decodeTokPerSec: 30, source: .here))
        let answer = SpeedEstimator.secondsPerAnswer(
            model: HardwareModelTiers.qwen4B, geometry: Self.geometry4B, architecture: .dense, chip: .m4,
            measured: measured, lab: nil)
        #expect(answer.source == .here)
        #expect(abs(answer.seconds - (2_000.0 / 400 + 300.0 / 30)) < 1e-9)
    }

    @Test func denseBandwidthRuleOnTheM4Max() {
        let estimate = SpeedEstimator.rates(
            model: HardwareModelTiers.qwen4B, geometry: Self.geometry4B, architecture: .dense, chip: .m4Max,
            measured: nil, lab: nil)
        #expect(estimate.source == .estimate)
        #expect(abs(estimate.decodeTokPerSec - 119) / 119 < 0.10)
    }

    @Test func moeBandwidthRuleOnTheM4Max() {
        let estimate = SpeedEstimator.rates(
            model: HardwareModelTiers.qwen35B, geometry: Self.geometry35B, architecture: .moe, chip: .m4Max,
            measured: nil, lab: nil)
        #expect(estimate.source == .estimate)
        #expect(abs(estimate.decodeTokPerSec - 110) / 110 < 0.10)
    }

    @Test func labFigureIsScaledByTheChipRatios() {
        let lab = Self.measurement(HardwareModelTiers.qwen4B, chip: "Apple M4 Max", prefill: 1_800, decode: 119)
        let estimate = SpeedEstimator.rates(
            model: HardwareModelTiers.qwen4B, geometry: Self.geometry4B, architecture: .dense, chip: .m4,
            measured: nil, lab: lab)
        #expect(estimate.source == .estimate)
        #expect(abs(estimate.prefillTokPerSec - 1_800 / 4.0) < 1e-9)
        #expect(abs(estimate.decodeTokPerSec - 119 / 3.4) < 1e-9)
    }

    @Test func exactlyOneEstimatePerModelAndChip() {
        for chip in ChipProfile.table {
            for (model, geometry, architecture) in [
                (HardwareModelTiers.qwen4B, Self.geometry4B, ModelArchitectureClass.dense),
                (HardwareModelTiers.qwen35B, Self.geometry35B, .moe),
            ] {
                let first = SpeedEstimator.secondsPerAnswer(
                    model: model, geometry: geometry, architecture: architecture, chip: chip, measured: nil, lab: nil)
                let second = SpeedEstimator.secondsPerAnswer(
                    model: model, geometry: geometry, architecture: architecture, chip: chip, measured: nil, lab: nil)
                #expect(first.seconds == second.seconds)
                #expect(first.source == .estimate)
                #expect(first.seconds.isFinite && first.seconds > 0)
            }
        }
    }

    @Test func loadAndCheckSecondsNeedAMeasuredRate() {
        let rates = SpeedEstimate(prefillTokPerSec: 1_800, decodeTokPerSec: 119, source: .estimate)
        #expect(SpeedEstimator.loadSeconds(textWeightBytes: 2_367_000_000, measuredRate: nil) == nil)
        #expect(SpeedEstimator.checkSeconds(kind: .quick, loadSeconds: nil, rates: rates) == nil)
        #expect(SpeedEstimator.checkSeconds(kind: .speed, loadSeconds: nil, rates: rates) == nil)

        let load = SpeedEstimator.loadSeconds(textWeightBytes: 2_367_000_000, measuredRate: 2e9)
        #expect(load.map { abs($0 - 1.1835) < 1e-9 } == true)
        let quick = SpeedEstimator.checkSeconds(kind: .quick, loadSeconds: load, rates: rates)
        let speed = SpeedEstimator.checkSeconds(kind: .speed, loadSeconds: load, rates: rates)
        #expect(quick.map { $0 > 0 } == true)
        #expect(speed.map { $0 > (quick ?? .infinity) } == true)
        if let load, let speed {
            #expect(abs(speed - (load + 3 * (2_048.0 / 1_800 + 128.0 / 119))) < 1e-9)
        }
    }
}
