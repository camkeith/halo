import HaloCore
import HaloSpeechEngine
import Testing

@Suite struct LinkTests {
    @Test func speechEngineTestsLinkHaloCore() {
        #expect(HaloLog.subsystem == "io.github.camkeith.halo")
    }
}
