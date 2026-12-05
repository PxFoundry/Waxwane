import AppKit
import SwiftUI
import WaxwaneKit

/// The Settings window (spec §8). Changes save as they're made, except executable paths, which save
/// when the field is committed.
struct SettingsView: View {
    var model: SettingsViewModel
    var claudeSwap: ClaudeSwapStatusViewModel

    @State private var removing: CodexHome?
    @State private var renaming: CodexHome?
    @State private var renameText = ""

    var body: some View {
        Form {
            menuBarSection
            refreshSection
            autoSwitchSection
            generalSection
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
        .background(Theme.panelBackground)
        .preferredColorScheme(.dark)
        .frame(width: 480, height: 640)
        .task { await model.reload() }
        .alert(
            "Remove \(removing.map(name) ?? "")?", isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } }),
            presenting: removing
        ) { home in
            Button("Remove", role: .destructive) { Task { await model.removeCodex(id: home.id) } }
            Button("Cancel", role: .cancel) {}
        } message: { _ in
            Text("Its private sign-in is deleted from Waxwane.")
        }
        .alert(
            "Rename account", isPresented: Binding(get: { renaming != nil }, set: { if !$0 { renaming = nil } }),
            presenting: renaming
        ) { home in
            TextField("Name", text: $renameText)
            Button("Rename") { Task { await model.renameCodex(id: home.id, to: renameText) } }
            Button("Cancel", role: .cancel) {}
        }
    }

    private func name(_ home: CodexHome) -> String { home.displayName ?? "Codex account" }

    /// A binding to one field of the settings, saved through `update`.
    private func binding<Value>(_ keyPath: WritableKeyPath<WaxwaneSettings, Value>) -> Binding<Value> {
        Binding(
            get: { model.settings[keyPath: keyPath] },
            set: { value in
                var new = model.settings
                new[keyPath: keyPath] = value
                Task { await model.update(new) }
            })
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
            Picker("Refresh every", selection: Binding(
                get: { model.settings.refreshInterval },
                set: { value in Task { await model.setRefreshInterval(value) } })
            ) {
                Text("30 seconds").tag(RefreshInterval.thirty)
                Text("60 seconds").tag(RefreshInterval.sixty)
                Text("5 minutes").tag(RefreshInterval.fiveMinutes)
            }
        }
    }

    private var autoSwitchSection: some View {
        Section("Auto-switch") {
            Toggle("Switch accounts automatically", isOn: Binding(
                get: { model.settings.autoSwitchEnabled },
                set: { value in Task { await model.setAutoSwitchEnabled(value) } }))
            Picker("Threshold", selection: Binding(
                get: { model.threshold ?? SettingsViewModel.thresholds[1] },
                set: { value in Task { await model.setThreshold(value) } })
            ) {
                ForEach(SettingsViewModel.thresholds, id: \.self) { Text("\($0)%").tag($0) }
            }
            .disabled(model.threshold == nil)
        }
    }

    private var generalSection: some View {
        Section("General") {
            Toggle("Start at login", isOn: Binding(
                get: { model.settings.startAtLogin },
                set: { value in Task { await model.setStartAtLogin(value) } }))
            Toggle("Notifications", isOn: binding(\.notificationsEnabled))
        }
    }

    private var codexSection: some View {
        Section("Codex accounts") {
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
                    Button("Remove", role: .destructive) { removing = home }
                }
            }
        }
    }

    private var advancedSection: some View {
        Section("Advanced") {
            ForEach(Tool.allCases, id: \.self) { tool in
                ExecutableOverrideField(tool: tool, saved: model.settings.executableOverrides[tool.rawValue] ?? "") { path in
                    var new = model.settings
                    if path.isEmpty {
                        new.executableOverrides[tool.rawValue] = nil
                    } else {
                        new.executableOverrides[tool.rawValue] = path
                    }
                    Task { await model.update(new) }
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
    @FocusState private var focused: Bool

    var body: some View {
        TextField("\(tool.rawValue) path", text: $text, prompt: Text("Automatic"))
            .focused($focused)
            .onAppear { text = saved }
            .onSubmit(save)
            .onChange(of: focused) { _, isFocused in
                if !isFocused { save() }
            }
    }

    private func save() {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed != saved else { return }
        commit(trimmed)
    }
}
