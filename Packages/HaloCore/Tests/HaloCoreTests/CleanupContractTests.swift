import Foundation
import HaloCore
import Testing

@Suite struct CleanupContractTests {
    private static func roundTrip<T: Codable & Equatable>(_ value: T) throws {
        let decoded = try JSONDecoder().decode(T.self, from: JSONEncoder().encode(value))
        #expect(decoded == value)
    }

    @Test func everyTypeRoundTripsThroughJSON() throws {
        for style in CleanupStyle.allCases { try Self.roundTrip(style) }
        let control = CleanupControl(style: .casual, lists: false, email: true)
        try Self.roundTrip(control)
        let request = CleanupModelRequest(text: "so we ship it", control: control, deadlineMilliseconds: 250)
        try Self.roundTrip(request)
        #expect(try CleanupModelRequest(jsonData: request.jsonData()) == request)
        for failure in [CleanupModelFailure.modelNotReady, .tooLong, .deadline, .modelFailed] {
            try Self.roundTrip(failure)
            let reply = CleanupModelReply(text: nil, failure: failure, modelMilliseconds: nil)
            #expect(try CleanupModelReply(jsonData: reply.jsonData()) == reply)
        }
        let ok = CleanupModelReply(text: "So we ship it.", failure: nil, modelMilliseconds: 84)
        #expect(try CleanupModelReply(jsonData: ok.jsonData()) == ok)
        for route in [CleanupRoute.model, .rules, .none] { try Self.roundTrip(route) }
        let reasons: [CleanupReason] = [
            .none, .off, .rulesOnlyApp, .lowPower, .language, .tooLong, .modelNotReady, .guardTripped, .deadline,
            .modelFailed, .serviceUnavailable,
        ]
        for reason in reasons { try Self.roundTrip(reason) }
        let trips: [CleanupGuardTrip] = [
            .novelWord, .lostIdentifier, .markdownEscape, .lengthRatio, .emptyOutput, .lostWord, .unappliedCorrection,
        ]
        for trip in trips { try Self.roundTrip(trip) }
        try Self.roundTrip(
            CleanupOutcome(text: "x", route: .rules, reason: .guardTripped, trip: .novelWord, modelMilliseconds: 90))
        try Self.roundTrip(CleanupOutcome(text: "x", route: .model, reason: .none, trip: nil, modelMilliseconds: nil))
    }

    @Test func controlLineRendersExactly() {
        #expect(
            CleanupControl(style: .standard, lists: true, email: false).controlLine
                == "[Styling: semi-formal] [Structure: lists] [Context: general]")
        #expect(
            CleanupControl(style: .veryCasual, lists: false, email: false).controlLine
                == "[Styling: casual] [Structure: prose] [Context: general]")
        #expect(
            CleanupControl(style: .casual, lists: true, email: true).controlLine
                == "[Styling: semi-casual] [Structure: lists] [Context: email]")
    }

    @Test func styleControlValues() {
        #expect(CleanupStyle.standard.controlValue == "semi-formal")
        #expect(CleanupStyle.casual.controlValue == "semi-casual")
        #expect(CleanupStyle.veryCasual.controlValue == "casual")
    }
}
