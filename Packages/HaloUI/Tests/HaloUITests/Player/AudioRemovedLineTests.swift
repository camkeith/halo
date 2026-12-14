import Foundation
import Testing

@testable import HaloUI

/// The removed-audio line with its date (add-transcript-player D7).
@Suite struct AudioRemovedLineTests {
    func clock(_ identifier: String) -> DictationsClock {
        let zone = TimeZone(identifier: "UTC")!
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = zone
        let now = calendar.date(from: DateComponents(year: 2026, month: 12, day: 13, hour: 12))!
        return DictationsClock(now: now, locale: Locale(identifier: identifier), timeZone: zone, calendar: calendar)
    }

    func date(_ year: Int, _ month: Int, _ day: Int) -> Date {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        return calendar.date(from: DateComponents(year: year, month: month, day: day, hour: 9))!
    }

    @Test func theLineNamesTheDayAndTheWindow() {
        let us = clock("en_US")
        #expect(
            DictationsCopy.audioRemoved(.deletedAfter("7 days"), on: date(2026, 12, 8), clock: us)
                == "Audio removed on December 8, after 7 days. The transcript stays.")
        #expect(
            DictationsCopy.audioRemoved(.deletedWhenTranscribed, on: date(2026, 12, 1), clock: us)
                == "Audio removed after transcription on December 1. The transcript stays.")
        let gb = clock("en_GB")
        #expect(
            DictationsCopy.audioRemoved(.deletedAfter("24 hours"), on: date(2025, 12, 30), clock: gb)
                == "Audio removed on 30 December 2025, after 24 hours. The transcript stays.")
        #expect(
            DictationsCopy.audioRemoved(.deletedAfter("24 hours"), on: date(2025, 12, 30), clock: us)
                == "Audio removed on December 30, 2025, after 24 hours. The transcript stays.")
    }

    @Test func withoutADateTheUndatedLineStaysAndUnreadableHasNone() {
        let us = clock("en_US")
        #expect(
            DictationsCopy.audioRemoved(.deletedAfter("7 days"), on: nil, clock: us)
                == DictationsCopy.audioDeleted(.deletedAfter("7 days")))
        #expect(DictationsCopy.audioRemoved(.unreadable, on: date(2026, 1, 1), clock: us) == nil)
    }
}

/// The player on the detail state (add-transcript-player D7, A6.1).
@Suite struct DetailPlayerStateTests {
    let clock = DictationsClock(
        now: Date(timeIntervalSince1970: 1_800_000_000), locale: Locale(identifier: "en_US"), timeZone: .gmt)

    func detail(
        status: DictationItemStatus = .done, audio: DictationAudio = .available, removedOn: Date? = nil
    ) -> DictationDetailState? {
        let input = DictationDetailInput(
            id: "a", createdAt: Date(timeIntervalSince1970: 1_799_990_000), rawText: status == .done ? "Hello." : "",
            status: status, audioMilliseconds: 3_000, audio: audio,
            player: TranscriptPlayerState(id: "a", duration: 3), audioRemovedOn: removedOn)
        let row = DictationRowInput(
            id: "a", createdAt: input.createdAt, preview: input.shownText, status: status,
            canPlay: audio == .available)
        return DictationsViewState.build(rows: [row], selection: "a", detail: input, clock: clock).detail
    }

    @Test func readableAudioHasAPlayerAndTheUntranscribedOneToo() {
        #expect(detail()?.player?.id == "a")
        #expect(detail(status: .untranscribed)?.player?.id == "a")
    }

    @Test func removedOrUnreadableAudioHasNoPlayerAndSaysSo() {
        let removed = detail(audio: .deletedAfter("7 days"), removedOn: Date(timeIntervalSince1970: 1_799_000_000))
        #expect(removed?.player == nil)
        #expect(removed?.notices.contains { $0.hasPrefix("Audio removed on ") } == true)
        let unreadable = detail(audio: .unreadable)
        #expect(unreadable?.player == nil)
    }
}
