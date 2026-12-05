import AppKit
import HaloUI
import Testing

@Suite struct HaloBrandTests {
    @Test(arguments: ["glossy", "large light", "small dark", "small light"])
    func loadsAsVector(_ name: String) throws {
        let image: NSImage? =
            switch name {
            case "glossy": HaloBrand.glossyMark
            case "large light": HaloBrand.largeMark(dark: false)
            case "small dark": HaloBrand.smallMark(dark: true)
            default: HaloBrand.smallMark(dark: false)
            }
        let loaded = try #require(image)
        #expect(loaded.representations.contains { String(describing: type(of: $0)).contains("SVG") })
    }
}
