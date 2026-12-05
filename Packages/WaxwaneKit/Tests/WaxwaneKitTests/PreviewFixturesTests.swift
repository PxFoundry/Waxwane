import Foundation
import Testing
@testable import WaxwaneKit

@MainActor
@Suite(.timeLimit(.minutes(1))) struct PreviewFixturesTests {
    private let now = Date(timeIntervalSince1970: 1_780_000_000)

    @Test func orbitViewModelShowsTheFixtureSnapshot() async {
        let model = await PreviewFixtures.loadedOrbitViewModel(now: now)

        #expect(model.hero?.name == "Personal")
        #expect(model.hero?.ringText == "38%")
        #expect(model.hero?.weeklyText == "62%")
        #expect(model.rows.map(\.title) == ["Claude · Work", "Codex · Personal"])
        #expect(model.footer.updatedText == "Updated just now")
        #expect(model.statusLine == nil)
    }

    @Test func orbitViewModelTogglesDisplayModeInMemory() async {
        let model = await PreviewFixtures.loadedOrbitViewModel(now: now)

        model.toggleDisplayMode()

        #expect(model.hero?.ringCaption == "5h left")
        #expect(model.footer.displayLabel == "Display: Remaining")
    }

    @Test func orbitViewModelHasNoClaudeActions() async {
        let model = await PreviewFixtures.loadedOrbitViewModel(now: now)

        await model.switchTo(.claude(number: 2, email: "work@example.com"))

        #expect(model.actionError == "claude-swap isn't set up")
    }
}
