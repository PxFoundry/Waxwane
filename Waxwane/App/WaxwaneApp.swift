import SwiftUI
import WaxwaneKit

@main
struct WaxwaneApp: App {
    // Temporary fixture-backed wiring; Task 19 replaces it with the real composition.
    @State private var orbit = PreviewFixtures.orbitViewModel(now: .now)

    var body: some Scene {
        MenuBarExtra {
            OrbitPanel(model: orbit, openSettings: {}, openAddAccount: {})
        } label: {
            MenuBarLabel(presentation: orbit.menuBar)
        }
        .menuBarExtraStyle(.window)

        #if DEBUG
        // Launch with `-WaxwaneOrbitPreview YES` to see the panel in an ordinary window.
        Window("Orbit Preview", id: "orbit-preview") {
            OrbitPanel(model: orbit, openSettings: {}, openAddAccount: {})
        }
        .windowStyle(.plain)
        .windowResizability(.contentSize)
        .restorationBehavior(.disabled)
        .defaultLaunchBehavior(UserDefaults.standard.bool(forKey: "WaxwaneOrbitPreview") ? .presented : .suppressed)
        #endif
    }
}
