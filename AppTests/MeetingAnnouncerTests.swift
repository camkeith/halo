import HaloCore
import HaloUI
import Testing

@testable import Halo

/// VoiceOver announcements for meetings (add-meeting-capture D15, spec "Meeting announcements").
@MainActor @Suite struct MeetingAnnouncerTests {
    private final class Posts {
        var items: [(text: String, priority: MeetingAnnouncer.Priority)] = []
    }

    @Test func everyStringWithItsPriority() {
        let posts = Posts()
        let announcer = MeetingAnnouncer { posts.items.append(($0, $1)) }
        announcer.announce(.started)
        announcer.announce(.paused)
        let notices: [MeetingNotice] = [
            .stopped(.callEnded, nobodySpoke: false), .stopped(.diskFull, nobodySpoke: false), .othersSilent,
            .offer(appName: "Zoom"), .othersUnavailable, .diskLow(freeBytes: 1_500_000_000), .diskTooLow,
        ]
        for notice in notices { posts.items.append(MeetingAnnouncer.announcement(for: notice)) }
        let expected: [(String, MeetingAnnouncer.Priority)] = [
            ("Recording started", .medium),
            ("Recording paused", .medium),
            ("Recording stopped: the call ended. Resume is available for 2 minutes.", .high),
            ("Recording stopped: your Mac is almost out of space.", .high),
            ("Halo can't hear the call.", .high),
            ("Zoom is using your mic. Record from the Halo menu or press Option-Command-R.", .medium),
            ("Halo lost the call audio. Your side is still recording.", .medium),
            ("Only 1.5 GB free. Halo stops recording at 1 GB.", .medium),
            ("Not enough space to record. Free up space and try again.", .medium),
        ]
        #expect(posts.items.count == expected.count)
        for (post, want) in zip(posts.items, expected) {
            #expect(post.text == want.0)
            #expect(post.priority == want.1)
        }
    }

    @Test func liveCaptionsPostNothing() async throws {
        let rig = try await MeetingRig()
        defer { rig.remove() }
        rig.settings.consentReminder = false
        rig.speech.script { state in
            state.live[.me] = [
                2: [LiveTranscriptSegmentFixture.make("first words")],
                3: [LiveTranscriptSegmentFixture.make("second words")],
            ]
        }
        await rig.coordinator.start(source: .manual)
        let before = rig.announcements.count
        await rig.tick(5)
        #expect(rig.announcements.count == before)
        await rig.coordinator.stop(reason: .owner)
        _ = await rig.until { rig.coordinator.postPass.isIdle }
        #expect(rig.announcements.map(\.text) == ["Recording started"])
    }
}

enum LiveTranscriptSegmentFixture {
    static func make(_ text: String) -> HaloCore.LiveTranscriptSegment {
        HaloCore.LiveTranscriptSegment(startMilliseconds: 0, endMilliseconds: 800, text: text)
    }
}
