import HaloUI
import SwiftUI

/// The meeting player sits below the scrolling transcript. It shares the contour, playhead and speed chip with dictations.
struct MeetingReplayBar: View {
    let playback: MeetingPlaybackController
    @State private var showVolumes = false
    @State private var showChapters: Bool

    /// `showsChapters` opens the Chapters list at once, for the snapshot fixtures.
    init(playback: MeetingPlaybackController, showsChapters: Bool = false) {
        self.playback = playback
        _showChapters = State(initialValue: showsChapters)
    }

    var body: some View {
        Group {
            if let state = playback.state {
                VStack(alignment: .leading, spacing: HaloTokens.Spacing.xs) {
                    TranscriptPlayerRow(
                        state: state, actions: playback.actions, source: playback, onFrame: playback.frame
                    )
                    .frame(height: TranscriptPlayerView.meetingHeight)
                    HStack(spacing: HaloTokens.Spacing.md) {
                        Button {
                            playback.skip(by: -15)
                        } label: {
                            Label("Back 15 seconds", systemImage: "gobackward.15")
                        }
                        Button {
                            playback.skip(by: 30)
                        } label: {
                            Label("Forward 30 seconds", systemImage: "goforward.30")
                        }
                        // Hidden, not disabled, with fewer than two chapters.
                        if !playback.shownChapters.isEmpty {
                            Button {
                                showChapters.toggle()
                            } label: {
                                Label(ChapterListView.title, systemImage: PlayerSymbols.chapters)
                            }
                            .help(ChapterListView.title)
                            .popover(isPresented: $showChapters, arrowEdge: .bottom) {
                                ChapterListView(
                                    chapters: playback.shownChapters, currentID: playback.currentChapter?.id,
                                    play: { playback.playChapter($0) }, close: { showChapters = false })
                            }
                        }
                        if !playback.silences.gaps.isEmpty {
                            Toggle(
                                playback.silences.label,
                                isOn: Binding(
                                    get: { playback.skipSilences }, set: { playback.setSkipSilences($0) })
                            )
                            .toggleStyle(.checkbox)
                            .labelStyle(.titleOnly)
                        }
                        Button {
                            showVolumes.toggle()
                        } label: {
                            Label("Volume", systemImage: "speaker.wave.2")
                        }
                        .popover(isPresented: $showVolumes, arrowEdge: .bottom) {
                            VStack(alignment: .leading, spacing: HaloTokens.Spacing.md) {
                                Slider(
                                    value: Binding(
                                        get: { playback.volumeMe }, set: { playback.setVolume($0, for: .me) }),
                                    in: 0...1, label: { Text("Me") })
                                Slider(
                                    value: Binding(
                                        get: { playback.volumeOthers }, set: { playback.setVolume($0, for: .others) }),
                                    in: 0...1, label: { Text("Others") })
                            }
                            .padding(HaloTokens.Spacing.lg)
                            .frame(width: 230)
                        }
                        JumpToPlayingButton(replay: playback.reader)
                    }
                    // The button's height, so the page stays where it is when the button comes.
                    .frame(height: 22)
                    .labelStyle(.iconOnly)
                    .buttonStyle(.borderless)
                    .disabled(!playback.ready)
                }
                .padding(.horizontal, HaloTokens.Spacing.lg)
                .padding(.vertical, HaloTokens.Spacing.sm)
            } else if playback.unavailable {
                HStack(spacing: HaloTokens.Spacing.md) {
                    Text("Couldn’t load meeting audio.")
                        .font(.callout)
                        .foregroundStyle(HaloTokens.Color.ink2.color)
                    Button("Try Again") { playback.retry() }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(HaloTokens.Spacing.lg)
            }
        }
        .background(HaloTokens.Color.ground.color)
    }
}
