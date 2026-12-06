import AppKit
import SwiftUI
import WaxwaneKit

@main
struct WaxwaneApp: App {
    @State private var environment = AppEnvironment()

    var body: some Scene {
        MenuBarExtra {
            MenuBarPanel(environment: environment)
        } label: {
            MenuBarLabel(presentation: environment.menuBar)
        }
        .menuBarExtraStyle(.window)

        Window("Add Account", id: AddAccountWindow.id) {
            AddAccountWindow(model: environment.addAccount)
        }
        .windowResizability(.contentSize)
        .restorationBehavior(.disabled)
        .defaultLaunchBehavior(.suppressed)

        Settings {
            SettingsView(
                model: environment.settings, claudeSwap: environment.claudeSwapStatus,
                appUpdate: environment.appUpdate)
        }

        #if DEBUG
        // Launch with `-WaxwaneOrbitPreview YES` to see the panel in an ordinary window.
        Window("Orbit Preview", id: "orbit-preview") {
            MenuBarPanel(environment: environment)
        }
        .windowStyle(.plain)
        .windowResizability(.contentSize)
        .restorationBehavior(.disabled)
        .defaultLaunchBehavior(UserDefaults.standard.bool(forKey: "WaxwaneOrbitPreview") ? .presented : .suppressed)
        #endif
    }
}

/// The Orbit panel, wired to the windows it opens and refreshed in full each time it opens.
private struct MenuBarPanel: View {
    let environment: AppEnvironment

    @Environment(\.openWindow) private var openWindow
    @Environment(\.openSettings) private var openSettingsWindow
    @State private var window: NSWindow?

    var body: some View {
        OrbitPanel(
            model: environment.orbit,
            openSettings: openSettings,
            openAddAccount: openAddAccount,
            onStatusAction: handle,
            legacyHandover: legacyHandover,
            installAppUpdate: environment.appUpdate.checkForUpdates)
            .background(WindowReader { window = $0 })
            // The first opening fires both triggers below, close together; the Orbit model refreshes
            // once for them. The panel's window is kept between openings, so becoming key marks each
            // later one.
            .onAppear(perform: environment.panelOpened)
            .onReceive(NotificationCenter.default.publisher(for: NSWindow.didBecomeKeyNotification)) { note in
                guard let window, note.object as? NSWindow === window else { return }
                environment.panelOpened()
            }
    }

    private var legacyHandover: LegacyHandoverPrompt? {
        guard environment.showsLegacyHandover else { return nil }
        let claudeSwapStatus = environment.claudeSwapStatus
        // "Turn off" is the user's confirmation. Its refresh unblocks auto-switch, which then starts if
        // it's on.
        return LegacyHandoverPrompt(
            isBusy: claudeSwapStatus.busy,
            error: claudeSwapStatus.turnOffError,
            turnOff: { Task { await claudeSwapStatus.turnOffLegacyMenuBar() } },
            notNow: environment.dismissLegacyHandover)
    }

    /// Windows opened from a menu bar app come to the front only once the app is active (spec D7).
    private func openSettings() {
        NSApp.activate()
        openSettingsWindow()
    }

    /// Add Account starts over at `agent`'s first step, or at choosing an agent, even if it's already open.
    private func openAddAccount(_ agent: Agent?) {
        environment.addAccount.reset(adding: agent)
        NSApp.activate()
        openWindow(id: AddAccountWindow.id)
    }

    private func handle(_ action: StatusAction) {
        switch action {
        case .restartAutoSwitch: environment.autoSwitch.restart()
        case .openSettings, .setUpClaudeSwap: openSettings()
        }
    }
}

/// The Add Account window. The panel starts it over each time it opens it. Closing it cancels a Codex
/// sign-in in progress, so `codex login` doesn't outlive the window.
private struct AddAccountWindow: View {
    static let id = "add-account"

    let model: AddAccountViewModel
    @Environment(\.dismissWindow) private var dismissWindow

    var body: some View {
        AddAccountView(model: model, onClose: { dismissWindow(id: Self.id) })
            .onDisappear(perform: model.cancelSignIn)
    }
}

/// Reports the window its view is placed in. AppKit can move the view during a SwiftUI update, so the
/// report waits for the next turn of the main run loop rather than changing state mid-update.
private struct WindowReader: NSViewRepresentable {
    var onChange: (NSWindow?) -> Void

    func makeNSView(context: Context) -> NSView {
        let view = ReportingView()
        view.onChange = onChange
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {}

    private final class ReportingView: NSView {
        var onChange: ((NSWindow?) -> Void)?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                onChange?(window)
            }
        }
    }
}
