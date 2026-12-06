import HaloUI
import Testing

@Suite struct ChamberFillTests {
    @Test func levelAtOneFiftyMilliseconds() {
        let fill = ChamberFill(estimateSeconds: 1.0)
        let level = fill.level(elapsed: 0.150)
        #expect(abs(level - 0.150 * 0.95) <= 0.001)
    }

    @Test func linearProgressThenHold() {
        let fill = ChamberFill(estimateSeconds: 2.0)
        #expect(abs(fill.level(elapsed: 1.0) - 0.475) <= 0.001)
        #expect(fill.level(elapsed: 2.0) == 0.95)
        #expect(fill.level(elapsed: 5.0) == 0.95)
    }

    @Test func neverResets() {
        let fill = ChamberFill(estimateSeconds: 1.0)
        let a = fill.level(elapsed: 0.5)
        let b = fill.level(elapsed: 0.8)
        #expect(b > a)
        #expect(fill.level(elapsed: 0.8) == b)
    }
}
