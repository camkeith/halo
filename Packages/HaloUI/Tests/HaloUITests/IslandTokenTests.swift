import HaloUI
import Testing

@Suite struct IslandTokenTests {
    @Test func motionIslandTokensMatchSpec() {
        #expect(HaloTokens.Motion.detent == 0.16)
        #expect(HaloTokens.Motion.retract == 0.22)
        #expect(HaloTokens.Motion.wingsLead == 0.24)
        #expect(HaloTokens.Motion.wind == 0.12)
        #expect(HaloTokens.Motion.hold == 0.24)
        #expect(HaloTokens.Motion.lead == 0.06)
        #expect(HaloTokens.Motion.contentOut == 0.1)
    }

    @Test func islandGeometryTokensMatchSpec() {
        #expect(HaloTokens.Island.wingCapturing == 56)
        #expect(HaloTokens.Island.wingMeeting == 72)
        #expect(HaloTokens.Island.wingAlwaysOn == 40)
        #expect(HaloTokens.Island.wingBadge == 24)
        #expect(HaloTokens.Island.ghostOpacity == 0.45)
        #expect(HaloTokens.Island.processingRibbonMarkLight == 0.6)
        #expect(HaloTokens.Island.processingRibbonMarkShadow == 0.72)
        #expect(HaloTokens.Island.badge == 9)
        #expect(HaloTokens.Island.ear == 5)
        #expect(HaloTokens.Island.wingRadius == 10)
        #expect(HaloTokens.Island.shoulder == 6)
        #expect(HaloTokens.Island.bodyRadiusRest == 8)
        #expect(HaloTokens.Island.bodyRadiusOpen == 12)
        #expect(HaloTokens.Island.overdraw == 1)
        #expect(HaloTokens.Island.peek == 4)
        #expect(HaloTokens.Island.contentRise == 2)
        #expect(HaloTokens.Island.peekExitGraceMs == 100)
        #expect(HaloTokens.Island.openExitGraceMs == 240)
        #expect(HaloTokens.Island.dwellMs == 300)
        #expect(HaloTokens.Island.cooldownMs == 400)
        #expect(HaloTokens.Island.axMessagingTimeoutSeconds == 0.1)
    }

    @Test func islandHullIsOpaqueBlack() {
        #expect(HaloTokens.Color.islandHull.light == 0x000000)
        #expect(HaloTokens.Color.islandHull.dark == 0x000000)
    }
}
