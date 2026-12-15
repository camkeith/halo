import Testing

@testable import HaloUI

@Suite struct DatePickerMotionTests {
    @Test func monthChangeSlidesAndFades() {
        let motion = DatePickerMotion.monthChange(reduceMotion: false)
        #expect(motion.slide == 12)
        #expect(motion.duration == HaloTokens.Motion.snap)
    }

    @Test func reduceMotionFadesOnly() {
        let motion = DatePickerMotion.monthChange(reduceMotion: true)
        #expect(motion.slide == 0)
        #expect(motion.duration == 0.12)
        #expect(DatePickerMotion.hover(reduceMotion: true) == nil)
    }

    @Test func quietHover() {
        let hover = DatePickerMotion.hover(reduceMotion: false)
        #expect(hover?.fadeIn == 0.11)
        #expect(hover?.fadeOut == 0.16)
    }
}
