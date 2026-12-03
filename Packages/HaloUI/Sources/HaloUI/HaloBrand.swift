import AppKit

/// The brand marks, loaded as vector images from byte copies of `Design/Brand/logo/` (lint guard 7).
public enum HaloBrand {
    /// The glossy mark, for the always-dark onboarding plate only (DESIGN.md "Renditions").
    public static var glossyMark: NSImage? { image(named: "halo-mark") }

    /// The matte small master for 14 to 32 pt marks: `dark` picks the rendition for a dark ground.
    public static func smallMark(dark: Bool) -> NSImage? {
        image(named: dark ? "halo-mark-small" : "halo-mark-small-on-light")
    }

    private static func image(named name: String) -> NSImage? {
        guard let url = Bundle.module.url(forResource: name, withExtension: "svg", subdirectory: "Brand") else {
            return nil
        }
        return NSImage(contentsOf: url)
    }
}
