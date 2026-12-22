/// One SF Symbol per player concept (ICONS AND LABELS): player controls are icon only, with a tooltip and an
/// accessibility label. Icons are ink or on-graphite, never gold.
public enum PlayerSymbols {
    public static let play = "play.fill"
    public static let pause = "pause.fill"
    public static let skipBack = "gobackward.5"
    public static let skipForward = "goforward.5"
    public static let jumpToPlaying = "arrow.down.to.line"
    public static let removedAudio = "info.circle"
    /// The meeting player's Chapters list (`list.bullet` already means Show work in Ask).
    public static let chapters = "list.number"

    /// Every symbol, for the uniqueness test.
    public static let all = [play, pause, skipBack, skipForward, jumpToPlaying, removedAudio, chapters]
}
