import AppKit

/// Reduce Motion stills, byte copies of `Design/Brand/Glyphs`. The live ribbon is drawn separately.
public enum FloatingBarGlyph {
    /// The resource name, or nil when this state has no still (notices use a status glyph).
    public static func name(for kind: FloatingBarKind, dark: Bool) -> String? {
        let base: String?
        switch kind.glyphKind {
        case .listening: base = "halo-listening"
        case .writing, .ready: base = "halo-processing"
        case .paused: base = "halo-paused"
        case .notice, .hidden, .meeting, .meetingNotice: base = nil
        }
        guard let base else { return nil }
        return dark ? base : base + "-on-light"
    }

    public static func image(for kind: FloatingBarKind, dark: Bool) -> NSImage? {
        guard let name = name(for: kind, dark: dark),
            let url = Bundle.module.url(forResource: name, withExtension: "svg", subdirectory: "Glyphs")
        else { return nil }
        return NSImage(contentsOf: url)
    }
}
