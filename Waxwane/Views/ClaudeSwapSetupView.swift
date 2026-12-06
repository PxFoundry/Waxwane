import AppKit
import SwiftUI
import WaxwaneKit

/// Install state, install and update actions, and the handover from claude-swap's own menu bar app.
struct ClaudeSwapSetupView: View {
    var model: ClaudeSwapStatusViewModel
    @State private var confirmingTurnOff = false

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            statusLine
            actions
            if model.busy {
                ProgressView().controlSize(.small)
            }
            if let warning = model.updateCheckWarning {
                Text(warning)
                    .font(Theme.caption)
                    .foregroundStyle(Theme.attention)
            }
            if case .installed(running: _, autoSwitchOn: _)? = model.legacy {
                legacyNotice
            }
            if let output = model.lastOutput, !output.isEmpty {
                ScrollView {
                    Text(output)
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundStyle(Theme.textSecondary)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(8)
                }
                .frame(height: 90)
                .background(Theme.panelBackground, in: RoundedRectangle(cornerRadius: 6))
            }
        }
        .task { await model.refresh(force: false) }
        .alert("Turn off claude-swap's menu bar?", isPresented: $confirmingTurnOff) {
            Button("Turn off") { Task { await model.turnOffLegacyMenuBar() } }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("This stops claude-swap's own menu bar app and its auto-switch, so Waxwane can run auto-switch instead.")
        }
    }

    @ViewBuilder private var statusLine: some View {
        switch model.installState {
        case .installed(let version)?:
            Label("claude-swap \(version) is installed", systemImage: "checkmark.circle.fill")
        case .missing?:
            Label("claude-swap isn't installed", systemImage: "exclamationmark.circle")
        case .broken(let message)?:
            Label("claude-swap isn't working: \(message)", systemImage: "exclamationmark.triangle.fill")
                .foregroundStyle(Theme.attention)
        case nil:
            Label("Checking claude-swap…", systemImage: "ellipsis.circle")
        }
    }

    @ViewBuilder private var actions: some View {
        if case .missing(let uvAvailable)? = model.installState {
            if uvAvailable {
                Button("Install claude-swap") { Task { await model.install() } }
                    .disabled(model.busy)
            } else {
                Text("Waxwane installs claude-swap with uv, which isn't installed. Run these in Terminal:")
                    .font(Theme.caption)
                    .foregroundStyle(Theme.textSecondary)
                ForEach(Array(model.uvInstallSteps.enumerated()), id: \.offset) { index, step in
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Text("\(index + 1).").foregroundStyle(Theme.textSecondary)
                        Text(step)
                            .font(.system(size: 11, design: .monospaced))
                            .textSelection(.enabled)
                        Spacer(minLength: 4)
                        Button {
                            NSPasteboard.general.clearContents()
                            NSPasteboard.general.setString(step, forType: .string)
                        } label: {
                            Image(systemName: "doc.on.doc")
                        }
                        .buttonStyle(.borderless)
                        .accessibilityLabel("Copy step \(index + 1)")
                    }
                }
                Button("Check again") { Task { await model.checkAgain() } }
                    .disabled(model.busy)
            }
        }
        if case .installed? = model.installState {
            HStack {
                if let update = model.updateAvailable {
                    Button("Update to \(update)") { Task { await model.upgrade() } }
                }
                Button("Check for updates") { Task { await model.checkForUpdates() } }
            }
            .disabled(model.busy)
        }
    }

    private var legacyNotice: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("claude-swap's own menu bar app is installed. Waxwane's auto-switch stays off while it runs.")
                .font(Theme.caption)
                .foregroundStyle(Theme.textSecondary)
            Button("Turn off claude-swap's menu bar") { confirmingTurnOff = true }
                .disabled(model.busy)
        }
    }
}
