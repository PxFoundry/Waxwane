import SwiftUI

@main
struct WaxwaneApp: App {
    var body: some Scene {
        MenuBarExtra("Waxwane", systemImage: "moon.circle") {
            Text("Waxwane")
        }
        .menuBarExtraStyle(.window)
    }
}
