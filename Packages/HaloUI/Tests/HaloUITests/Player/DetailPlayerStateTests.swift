import Foundation
import Testing

@testable import HaloUI

/// The player on the detail state (add-transcript-player D7, A6.1).
@Suite struct DetailPlayerStateTests {
    let clock = DictationsClock(
        now: Date(timeIntervalSince1970: 1_800_000_000), locale: Locale(identifier: "en_US"), timeZone: .gmt)

    func detail(status: DictationItemStatus = .done, audio: DictationAudio = .available) -> DictationDetailState? {
        let input = DictationDetailInput(
            id: "a", createdAt: Date(timeIntervalSince1970: 1_799_990_000), rawText: status == .done ? "Hello." : "",
            status: status, audioMilliseconds: 3_000, audio: audio,
            player: TranscriptPlayerState(id: "a", duration: 3))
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
        let removed = detail(audio: .deleted)
        #expect(removed?.player == nil)
        #expect(removed?.notices.contains("Audio deleted. The text stays.") == true)
        let unreadable = detail(audio: .unreadable)
        #expect(unreadable?.player == nil)
        #expect(unreadable?.notices.contains(DictationsCopy.audioUnreadable) == true)
    }
}
