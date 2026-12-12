import AppKit

/// The brand marks, loaded as vector images from byte copies of `Design/Brand/logo/` (lint guard 7).
public enum HaloBrand {
    /// The thick hourglass for a dark ground at 24 pt or larger (the app icon ribbon). The onboarding plate is
    /// always dark and draws this at 96 pt.
    public static var glossyMark: NSImage? { image(named: "halo-mark-thick") }

    /// The glossy thick mark's ribbon height, measured in the plate's 96 pt frame (its ink spans 10.5 to 85.5 pt
    /// down). The plate's live mark draws its ribbon at this height, so swapping glossy and live keeps the silhouette.
    public static let plateMarkRibbonHeight: CGFloat = 75

    /// The thick hourglass at 24 pt or larger. `dark` picks the rendition for a dark ground.
    public static func largeMark(dark: Bool) -> NSImage? {
        image(named: dark ? "halo-mark-thick" : "halo-mark-thick-on-light")
    }

    /// The matte small master for marks under 24 pt: `dark` picks the rendition for a dark ground.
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
