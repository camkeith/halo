import Testing

@testable import HaloData

/// The Redo mapping of add-meeting-speakers D8, without a store.
@Suite struct MeetingSpeakerMapTests {
    typealias Old = MeetingSpeakerMap.OldLine
    typealias New = MeetingSpeakerMap.NewLine

    private func speakers(
        _ old: [Old], _ new: [New], ordinals: [String: Int] = ["a": 1, "b": 2, "c": 3]
    ) -> [MeetingSpeakerMap.Speaker?] {
        MeetingSpeakerMap.assign(old: old, new: new, ordinals: ordinals).map(\.speaker)
    }

    @Test func aFirstPassAddsEverySpeaker() {
        let new = [New(startMs: 0, endMs: 1_000, speaker: 0), New(startMs: 1_000, endMs: 2_000, speaker: 1)]
        #expect(speakers([], new) == [.new(0), .new(1)])
    }

    @Test func speakersMatchByTotalOverlapEvenWhenThePassNumbersThemTheOtherWay() {
        let old = [
            Old(startMs: 0, endMs: 3_000, speakerID: "a", moved: false),
            Old(startMs: 3_000, endMs: 5_000, speakerID: "b", moved: false),
        ]
        let new = [
            New(startMs: 0, endMs: 2_900, speaker: 1), New(startMs: 2_900, endMs: 5_200, speaker: 0),
            New(startMs: 5_200, endMs: 6_000, speaker: 2),
        ]
        #expect(speakers(old, new) == [.existing("a"), .existing("b"), .new(2)])
    }

    @Test func matchingIsOneToOneWithTheGreatestOverlapFirst() {
        // Both new speakers overlap "a" most; the larger overlap takes it and the other falls to "b".
        let old = [
            Old(startMs: 0, endMs: 4_000, speakerID: "a", moved: false),
            Old(startMs: 4_000, endMs: 5_000, speakerID: "b", moved: false),
        ]
        let new = [
            New(startMs: 0, endMs: 3_000, speaker: 0), New(startMs: 3_000, endMs: 4_000, speaker: 1),
            New(startMs: 4_000, endMs: 4_500, speaker: 1),
        ]
        #expect(speakers(old, new) == [.existing("a"), .existing("b"), .existing("b")])
    }

    @Test func aTieGoesToTheLowerOrdinal() {
        let old = [
            Old(startMs: 0, endMs: 1_000, speakerID: "b", moved: false),
            Old(startMs: 1_000, endMs: 2_000, speakerID: "a", moved: false),
        ]
        #expect(speakers(old, [New(startMs: 0, endMs: 2_000, speaker: 0)]) == [.existing("a")])
    }

    @Test func aMovedLineTakesBackWhatItCoversByAtLeastHalf() {
        let old = [
            Old(startMs: 0, endMs: 4_000, speakerID: "a", moved: false),
            Old(startMs: 1_000, endMs: 2_000, speakerID: "c", moved: true),
        ]
        let new = [
            New(startMs: 0, endMs: 1_000, speaker: 0), New(startMs: 1_000, endMs: 1_800, speaker: 0),
            New(startMs: 1_800, endMs: 2_200, speaker: 0), New(startMs: 1_900, endMs: 2_400, speaker: 0),
        ]
        let result = MeetingSpeakerMap.assign(old: old, new: new, ordinals: ["a": 1, "c": 3])
        #expect(result.map(\.speaker) == [.existing("a"), .existing("c"), .existing("c"), .existing("a")])
        #expect(result.map(\.moved) == [false, true, true, false])
    }

    @Test func aMovedLineDoesNotCountTowardTheMatch() {
        // Counting the moved line, "c" would win speaker 0 and take the first line too.
        let old = [
            Old(startMs: 0, endMs: 1_000, speakerID: "a", moved: false),
            Old(startMs: 1_000, endMs: 5_000, speakerID: "c", moved: true),
        ]
        let new = [New(startMs: 0, endMs: 1_000, speaker: 0), New(startMs: 1_000, endMs: 5_000, speaker: 0)]
        let result = MeetingSpeakerMap.assign(old: old, new: new, ordinals: ["a": 1, "c": 3])
        #expect(result == [.init(speaker: .existing("a"), moved: false), .init(speaker: .existing("c"), moved: true)])
    }

    @Test func withoutSpeakersALineKeepsTheOneCoveringAtLeastHalfOfIt() {
        let old = [
            Old(startMs: 0, endMs: 1_000, speakerID: "a", moved: false),
            Old(startMs: 1_000, endMs: 2_000, speakerID: "b", moved: false),
            Old(startMs: 2_000, endMs: 3_000, speakerID: nil, moved: false),
        ]
        let new = [
            New(startMs: 0, endMs: 900, speaker: nil), New(startMs: 600, endMs: 1_400, speaker: nil),
            New(startMs: 1_500, endMs: 2_500, speaker: nil), New(startMs: 1_800, endMs: 3_000, speaker: nil),
            New(startMs: 5_000, endMs: 6_000, speaker: nil),
        ]
        // 600 to 1,400 ties 400 to 400 and goes to the lower ordinal; 1,500 to 2,500 is exactly half on "b".
        #expect(speakers(old, new) == [.existing("a"), .existing("a"), .existing("b"), nil, nil])
    }

    @Test func aZeroLengthLineCountsWhereItsMomentFalls() {
        let old = [
            Old(startMs: 0, endMs: 1_000, speakerID: "a", moved: false),
            Old(startMs: 1_000, endMs: 1_000, speakerID: "b", moved: false),
        ]
        let new = [
            New(startMs: 500, endMs: 500, speaker: nil), New(startMs: 1_000, endMs: 1_000, speaker: nil),
            New(startMs: 1_001, endMs: 1_001, speaker: nil),
        ]
        #expect(speakers(old, new) == [.existing("a"), .existing("b"), nil])
    }

    @Test func aPassThatPlacedSomeLinesLeavesTheRestWithoutASpeaker() {
        let old = [Old(startMs: 0, endMs: 2_000, speakerID: "a", moved: false)]
        let new = [New(startMs: 0, endMs: 1_000, speaker: 0), New(startMs: 1_000, endMs: 2_000, speaker: nil)]
        #expect(speakers(old, new) == [.existing("a"), nil])
    }

    @Test func manyLinesStayQuick() {
        let old = (0..<5_000).map { Old(startMs: $0 * 1_000, endMs: $0 * 1_000 + 900, speakerID: "a", moved: false) }
        let new = (0..<5_000).map { New(startMs: $0 * 1_000 + 50, endMs: $0 * 1_000 + 950, speaker: $0 % 3) }
        let result = speakers(old, new)
        #expect(result.count == 5_000)
        #expect(Set(result.compactMap { $0 }) == [.existing("a"), .new(1), .new(2)])
    }
}
