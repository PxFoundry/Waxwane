import Foundation
import Testing
@testable import WaxwaneKit

@Suite struct AboutFooterTests {
    @Test func showsTheMarketingVersion() {
        let model = AboutFooterModel(infoDictionary: ["CFBundleShortVersionString": "0.1.0"])
        #expect(model.versionText == "Version 0.1.0")
    }

    @Test func addsTheBuildNumberWhenItSaysMore() {
        let info = ["CFBundleShortVersionString": "0.1.0", "CFBundleVersion": "42"]
        #expect(AboutFooterModel(infoDictionary: info).versionText == "Version 0.1.0 (42)")
        let same = ["CFBundleShortVersionString": "0.1.0", "CFBundleVersion": "0.1.0"]
        #expect(AboutFooterModel(infoDictionary: same).versionText == "Version 0.1.0")
        let blank = ["CFBundleShortVersionString": "0.1.0", "CFBundleVersion": " "]
        #expect(AboutFooterModel(infoDictionary: blank).versionText == "Version 0.1.0")
    }

    @Test func hidesTheVersionWhenTheBundleHasNone() {
        #expect(AboutFooterModel(infoDictionary: nil).versionText == nil)
        #expect(AboutFooterModel(infoDictionary: ["CFBundleShortVersionString": ""]).versionText == nil)
    }

    /// Only "Pixel Foundry" is the link, and it goes to the studio's site.
    @Test func creditLinksOnlyTheStudioName() throws {
        let credit = AboutFooterModel(infoDictionary: nil).credit
        #expect(String(credit.characters) == "Developed by Pixel Foundry")
        let linked = credit.runs.filter { $0.link != nil }
        #expect(linked.count == 1)
        let run = try #require(linked.first)
        #expect(String(credit[run.range].characters) == "Pixel Foundry")
        #expect(run.link == URL(string: "https://pxfoundry.app"))
    }
}
