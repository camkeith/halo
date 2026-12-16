import Foundation
import HaloUI
import Testing

@Suite struct IslandTokenTests {
    @Test func motionIslandTokensMatchSpec() {
        #expect(HaloTokens.Motion.detent == 0.16)
        #expect(HaloTokens.Motion.retract == 0.22)
        #expect(HaloTokens.Motion.wind == 0.12)
        #expect(HaloTokens.Motion.hold == 0.24)
        #expect(HaloTokens.Motion.lead == 0.06)
        #expect(HaloTokens.Motion.contentOut == 0.1)
        #expect(HaloTokens.Motion.unfold == 0.32)
    }

    @Test func notchV2GeometryTokensMatchSpec() {
        #expect(HaloTokens.Island.wingNotice == 40)
        #expect(HaloTokens.Island.expandedWidth == 320)
        #expect(HaloTokens.Island.expandedMaxWidth == 400)
        #expect(HaloTokens.Island.noticeBody == 56)
        #expect(HaloTokens.Island.dialBody == 138)
        #expect(HaloTokens.Island.dialBodyShort == 72)
        #expect(HaloTokens.Island.shelfRow == 28)
        #expect(HaloTokens.Island.depthCap == 280)
        #expect(HaloTokens.Island.earOpen == 5)
        #expect(HaloTokens.Island.hoverLeanNotice == 6)
        #expect(HaloTokens.Island.hoverDeepenCapture == 6)
        #expect(HaloTokens.Island.aware == 10)
    }

    @Test func islandGeometryTokensMatchSpec() {
        #expect(HaloTokens.Island.wingCapturing == 56)
        #expect(HaloTokens.Island.wingMeeting == 72)
        #expect(HaloTokens.Island.wingAlwaysOn == 40)
        #expect(HaloTokens.Island.wingBadge == 24)
        #expect(HaloTokens.Island.ghostOpacity == 0.45)
        #expect(HaloTokens.Island.badge == 11)
        #expect(HaloTokens.Island.ear == 5)
        #expect(HaloTokens.Island.wingRadius == 10)
        #expect(HaloTokens.Island.bodyRadiusOpen == 12)
        #expect(HaloTokens.Island.overdraw == 1)
        #expect(HaloTokens.Island.contentRise == 2)
        #expect(HaloTokens.Island.peekExitGraceMs == 100)
        #expect(HaloTokens.Island.openExitGraceMs == 240)
        #expect(HaloTokens.Island.dwellMs == 300)
        #expect(HaloTokens.Island.cooldownMs == 400)
        #expect(HaloTokens.Island.axMessagingTimeoutSeconds == 0.1)
    }

    /// add-notch-membrane M17: the owner-approved mockup's numbers (2026-12-14).
    @Test func membraneTokensMatchSpec() {
        #expect(HaloTokens.Motion.membrane == 0.24)
        #expect(IslandSpring.membrane == IslandSpring(duration: 0.24, bounce: 0))
        #expect(IslandMovement.overshootFraction(spring: .membrane) == 0)
        #expect(HaloTokens.Island.membraneBand == 72)
        #expect(HaloTokens.Island.membraneSwell == 7)
        #expect(HaloTokens.Island.membraneSigma == 26)
        #expect(HaloTokens.Island.membraneLeanNear == 4)
        #expect(HaloTokens.Island.membraneLeanFar == 1)
        #expect(HaloTokens.Island.membraneCornerFrom == 8)
        #expect(HaloTokens.Island.membraneSwellFloor == 0.35)
        #expect(HaloTokens.Island.membraneRampStart == 0.4)
        #expect(HaloTokens.Island.membraneRampSpan == 0.8)
        #expect(HaloTokens.Island.membraneCentreInset == 10)
        #expect(HaloTokens.Island.membraneCentreSigma == 0.6)
        #expect(HaloTokens.Island.membraneTaper == 18)
        #expect(HaloTokens.Island.membraneEdgeFull == 1)
    }

    @Test func islandHullIsOpaqueBlack() {
        #expect(HaloTokens.Color.islandHull.light == 0x000000)
        #expect(HaloTokens.Color.islandHull.dark == 0x000000)
    }

    /// The notch v2 pairs of tokens.json contrastTests (D24, report 17 6.1), measured in the dark appearance
    /// with the WCAG 2.x relative-luminance formula. Start and Insert use `text_on_graphite_4.5`. The floor is the number at the end of the pair's name.
    @Test(arguments: [
        "hallmark_on_sunken_dark_4.5", "badge_on_island_hull_3", "text_on_graphite_4.5", "notch_edges_on_island_hull_3",
    ])
    func notchV2ContrastPairsHoldInDark(name: String) throws {
        let tests = try Self.contrastTests()
        let pair = try #require(tests[name] as? [String: Any])
        let floor = try #require(name.split(separator: "_").last.flatMap { Double($0) })
        let foregrounds = try #require(pair["fg"] as? [String])
        let backgrounds = try #require(pair["bg"] as? [String])
        #expect(!foregrounds.isEmpty && !backgrounds.isEmpty)
        for fg in foregrounds {
            for bg in backgrounds {
                let fgValue = try #require(Self.dark[fg])
                let bgValue = try #require(Self.dark[bg])
                let ratio = Self.ratio(fgValue, bgValue)
                #expect(ratio >= floor, "\(fg) on \(bg): \(ratio) < \(floor)")
            }
        }
    }

    @Test func notchEdgesMeasureAsReport17States() {
        #expect(Self.ratio(HaloTokens.Color.border.dark, 0x000000) >= 3)
        #expect(Self.ratio(0x8c928f, 0x000000) >= 3)
        #expect(HaloTokens.Color.border.darkHC == 0x8c928f)
        #expect(Self.ratio(HaloTokens.Color.rule.dark, 0x000000) < 3)
    }

    @Test func ruleIsInNoIslandPair() throws {
        for (name, value) in try Self.contrastTests() {
            guard let pair = value as? [String: Any] else { continue }
            let names =
                (pair["fg"] as? [String] ?? []) + (pair["bg"] as? [String] ?? [])
                + (pair["pair"] as? [String] ?? [])
            guard names.contains("island-hull") || name.contains("island") || name.contains("notch") else { continue }
            #expect(!names.contains("rule"), "\(name) pairs rule with the island")
        }
    }

    /// Dark values by tokens.json name; border-hc is border's dark High Contrast slot (DESIGN.md border-hc-dark).
    private static let dark: [String: UInt32] = [
        "gold-ink": HaloTokens.Color.goldInk.dark,
        "sunken": HaloTokens.Color.sunken.dark,
        "warning": HaloTokens.Color.warning.dark,
        "error": HaloTokens.Color.error.dark,
        "info": HaloTokens.Color.info.dark,
        "island-hull": HaloTokens.Color.islandHull.dark,
        "on-graphite": HaloTokens.Color.onGraphite.dark,
        "graphite": HaloTokens.Color.graphite.dark,
        "graphite-hover": HaloTokens.Color.graphiteHover.dark,
        "graphite-pressed": HaloTokens.Color.graphitePressed.dark,
        "border": HaloTokens.Color.border.dark,
        "border-hc": HaloTokens.Color.border.darkHC ?? HaloTokens.Color.border.dark,
    ]

    private static func contrastTests() throws -> [String: Any] {
        let root = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let data = try Data(contentsOf: root.appending(path: "Design/System/tokens.json"))
        let json = try JSONSerialization.jsonObject(with: data)
        let tokens = try #require(json as? [String: Any])
        return try #require(tokens["contrastTests"] as? [String: Any])
    }

    private static func ratio(_ a: UInt32, _ b: UInt32) -> Double {
        func luminance(_ rgb: UInt32) -> Double {
            func linear(_ shift: UInt32) -> Double {
                let channel = Double((rgb >> shift) & 0xff) / 255
                return channel <= 0.04045 ? channel / 12.92 : pow((channel + 0.055) / 1.055, 2.4)
            }
            return 0.2126 * linear(16) + 0.7152 * linear(8) + 0.0722 * linear(0)
        }
        let l1 = luminance(a)
        let l2 = luminance(b)
        return (max(l1, l2) + 0.05) / (min(l1, l2) + 0.05)
    }
}
