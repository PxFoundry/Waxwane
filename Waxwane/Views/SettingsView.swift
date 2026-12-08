import AppKit
import SwiftUI
import WaxwaneKit

/// The Settings window (spec §8). Changes save as they're made, except executable paths, which save
/// when the field is committed.
struct SettingsView: View {
    var model: SettingsViewModel
    var claudeSwap: ClaudeSwapStatusViewModel
    var appUpdate: AppUpdateStatus

    @State private var confirmingRecovery = false
    @State private var confirmingDiscard = false
    @State private var removing: CodexHome?
    /// The removal alert's title, set when it's presented and kept while it animates away.
    @State private var removingTitle = ""
    @State private var renaming: CodexHome?
    @State private var renameText = ""

    private let about = AboutFooterModel(infoDictionary: Bundle.main.infoDictionary)

    var body: some View {
        Form {
            menuBarSection
            refreshSection
            autoSwitchSection
            generalSection
            waxwaneSection
            Section("claude-swap") { ClaudeSwapSetupView(model: claudeSwap) }
            codexSection
            advancedSection
            Section {
                Button("Quit Waxwane") { NSApplication.shared.terminate(nil) }
            }
            if let message = model.errorMessage {
                Section { Text(message).foregroundStyle(Theme.attention) }
            }
        }
        .formStyle(.grouped)
        .scrollContentBackground(.hidden)
        .safeAreaInset(edge: .bottom, spacing: 0) { aboutFooter }
        .background(Theme.panelBackground)
        .preferredColorScheme(.dark)
        .frame(width: 480, height: 640)
        .task { await model.reload() }
        // Coming back from System Settings, where the login item may just have been allowed.
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            model.reconcileStartAtLogin()
        }
        .alert(
            removingTitle, isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } }),
            presenting: removing
        ) { home in
            Button("Remove", role: .destructive) { Task { await model.removeCodex(id: home.id, expected: home) } }
            Button("Cancel", role: .cancel) {}
        } message: { _ in
            Text("Its private sign-in is deleted from Waxwane.")
        }
        .alert("Recover Codex switch?", isPresented: $confirmingRecovery) {
            Button("Recover") { Task { await model.recoverCodexSwitch() } }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Quit Codex and close all Codex terminal and editor sessions before recovery. A running session can refresh a login during recovery and sign an account out. Reopen Codex after recovery finishes.")
        }
        .alert("Discard recovery data?", isPresented: $confirmingDiscard) {
            Button("Discard", role: .destructive) { Task { await model.discardCodexRecovery() } }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Keeps the Codex sign-ins as they are now and deletes Waxwane's copy of the credentials from before the switch. Use this when recovery can't restore the switch. Check both Codex accounts afterwards.")
        }
        .alert(
            "Rename account", isPresented: Binding(get: { renaming != nil }, set: { if !$0 { renaming = nil } }),
            presenting: renaming
        ) { home in
            TextField("Name", text: $renameText)
            Button("Rename") { Task { await model.renameCodex(id: home.id, to: renameText, expected: home) } }
            Button("Cancel", role: .cancel) {}
        }
    }

    private func name(_ home: CodexHome) -> String { home.displayName ?? "Codex account" }

    /// A binding to one field of the settings, changed through `update`, which applies it at once.
    private func binding<Value>(_ keyPath: WritableKeyPath<WaxwaneSettings, Value>) -> Binding<Value> {
        Binding(
            get: { model.settings[keyPath: keyPath] },
            set: { value in model.update { $0[keyPath: keyPath] = value } })
    }

    // MARK: Sections

    private var menuBarSection: some View {
        Section("Menu bar") {
            Picker("Mode", selection: binding(\.menuBarMode)) {
                Text("Active Claude account").tag(MenuBarMode.activeClaude)
                Text("One per agent").tag(MenuBarMode.perAgent)
            }
            Picker("Numbers", selection: binding(\.menuBarNumbers)) {
                Text("5-hour").tag(MenuBarNumbers.fiveHour)
                Text("Weekly").tag(MenuBarNumbers.weekly)
                Text("Both").tag(MenuBarNumbers.both)
            }
            Picker("Display", selection: binding(\.displayMode)) {
                Text("Used").tag(DisplayMode.used)
                Text("Remaining").tag(DisplayMode.remaining)
            }
        }
    }

    private var refreshSection: some View {
        Section("Refresh") {
            Picker("Refresh every", selection: binding(\.refreshInterval)) {
                Text("30 seconds").tag(RefreshInterval.thirty)
                Text("60 seconds").tag(RefreshInterval.sixty)
                Text("5 minutes").tag(RefreshInterval.fiveMinutes)
            }
        }
    }

    private var autoSwitchSection: some View {
        Section("Auto-switch") {
            Toggle("Switch accounts automatically", isOn: binding(\.autoSwitchEnabled))
            // claude-swap keeps the threshold; until it's read there's none to show.
            Picker(selection: Binding(
                get: { model.threshold },
                set: { value in
                    guard let value else { return }
                    Task { await model.setThreshold(value) }
                })
            ) {
                if model.threshold == nil {
                    Text(UsageFormatter.missingValue).tag(Int?.none)
                }
                ForEach(SettingsViewModel.thresholds, id: \.self) { Text("\($0)%").tag(Int?.some($0)) }
            } label: {
                Text("Threshold")
                if let note = model.thresholdNote {
                    Text(note)
                }
            }
            .disabled(model.threshold == nil)
        }
    }

    /// Waxwane's own version and updates, through Sparkle.
    private var waxwaneSection: some View {
        Section("Waxwane") {
            if let version = about.versionText {
                Text(version)
            }
            if let update = appUpdate.updateText {
                HStack {
                    Text(update)
                        .foregroundStyle(Theme.accent)
                    Spacer()
                    Button("Install") { appUpdate.checkForUpdates() }
                }
            }
            Button("Check for Updates") { appUpdate.checkForUpdates() }
                .disabled(!appUpdate.canCheck)
            Toggle(
                "Check for updates automatically",
                isOn: Binding(get: { appUpdate.automaticallyChecks }, set: { appUpdate.setAutomaticallyChecks($0) }))
                .disabled(!appUpdate.isEnabled)
            if let note = appUpdate.disabledNote {
                Text(note)
                    .foregroundStyle(Theme.textSecondary)
            }
        }
    }

    private var generalSection: some View {
        Section("General") {
            Toggle("Start at login", isOn: binding(\.startAtLogin))
            if model.loginItemNeedsApproval {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Approve Waxwane in System Settings → General → Login Items.")
                        .font(Theme.caption)
                        .foregroundStyle(Theme.attention)
                    Button("Open Login Items") { model.openLoginItemsSettings() }
                }
            }
            Toggle("Notifications", isOn: binding(\.notificationsEnabled))
        }
    }

    private var codexSection: some View {
        Section("Codex accounts") {
            if model.codexRecoveryNeeded {
                Text("An interrupted Codex switch needs recovery.").foregroundStyle(Theme.attention)
                HStack {
                    Button("Recover switch…") { confirmingRecovery = true }
                    Button("Discard recovery data…") { confirmingDiscard = true }
                }
            }
            let extras = model.codexHomes.filter { !$0.isMain }
            if extras.isEmpty {
                Text("No extra Codex accounts").foregroundStyle(Theme.textSecondary)
            }
            ForEach(extras) { home in
                HStack {
                    Text(name(home))
                    Spacer()
                    Button("Rename") {
                        renameText = home.displayName ?? ""
                        renaming = home
                    }
                    Button("Remove", role: .destructive) {
                        removingTitle = "Remove \(name(home))?"
                        removing = home
                    }
                }
            }
        }
    }

    /// Pinned under the form, so it stays at the bottom of the window while the settings scroll.
    private var aboutFooter: some View {
        VStack(spacing: 3) {
            if let version = about.versionText {
                Text(version)
            }
            Text(about.credit)
                .tint(Theme.accent)
        }
        .font(Theme.caption)
        .foregroundStyle(Theme.textTertiary)
        .frame(maxWidth: .infinity)
        .padding(.vertical, 10)
        .background(Theme.panelBackground)
        .overlay(alignment: .top) { Theme.divider.frame(height: 1) }
    }

    private var advancedSection: some View {
        Section("Advanced") {
            ForEach(Tool.allCases, id: \.self) { tool in
                ExecutableOverrideField(tool: tool, saved: model.settings.executableOverrides[tool.rawValue] ?? "") { path in
                    model.update { $0.executableOverrides[tool.rawValue] = path.isEmpty ? nil : path }
                }
            }
        }
    }
}

/// A path field that saves when submitted or when it loses focus, not on every keystroke.
private struct ExecutableOverrideField: View {
    let tool: Tool
    let saved: String
    let commit: (String) -> Void

    @State private var text = ""
    /// The last path this field saved, so Return followed by losing focus saves once.
    @State private var lastCommitted: String?
    @FocusState private var focused: Bool

    var body: some View {
        TextField("\(tool.rawValue) path", text: $text, prompt: Text("Automatic"))
            .focused($focused)
            .onAppear { text = saved }
            // Once a save lands, `saved` is the reference again.
            .onChange(of: saved) { lastCommitted = nil }
            .onSubmit(save)
            .onChange(of: focused) { _, isFocused in
                if !isFocused { save() }
            }
    }

    private func save() {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed != (lastCommitted ?? saved) else { return }
        lastCommitted = trimmed
        commit(trimmed)
    }
}
