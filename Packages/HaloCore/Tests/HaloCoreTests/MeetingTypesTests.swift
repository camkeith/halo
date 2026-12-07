import Foundation
import HaloCore
import Testing

@Suite struct MeetingTypesTests {
    private static func roundTrip<T: Codable & Equatable & RawRepresentable>(_ value: T, raw: T.RawValue) throws
    where T.RawValue: Equatable {
        #expect(value.rawValue == raw)
        #expect(T(rawValue: raw) == value)
        let decoded = try JSONDecoder().decode(T.self, from: JSONEncoder().encode(value))
        #expect(decoded == value)
    }

    @Test func rawValuesRoundTrip() throws {
        try Self.roundTrip(MeetingTrack.me, raw: "me")
        try Self.roundTrip(MeetingTrack.others, raw: "others")
        try Self.roundTrip(TranscriptPass.live, raw: "live")
        try Self.roundTrip(TranscriptPass.final, raw: "final")
        try Self.roundTrip(SegmentTaint.firstParty, raw: "first-party")
        try Self.roundTrip(SegmentTaint.mixed, raw: "mixed")
    }

    @Test func eachEnumHasExactlyItsCases() {
        #expect(MeetingTrack.allCases == [.me, .others])
        #expect(TranscriptPass.allCases == [.live, .final])
        #expect(SegmentTaint.allCases == [.firstParty, .mixed])
    }

    @Test func unknownRawValuesAreRejected() {
        #expect(MeetingTrack(rawValue: "them") == nil)
        #expect(SegmentTaint(rawValue: "firstParty") == nil)
        #expect(throws: DecodingError.self) {
            try JSONDecoder().decode(TranscriptPass.self, from: Data("\"draft\"".utf8))
        }
    }
}
