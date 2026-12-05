import Testing
@testable import WaxwaneKit

@Suite struct SmokeTests {
    @Test func versionIsSet() {
        #expect(WaxwaneKit.version == "0.1.0")
    }
}
