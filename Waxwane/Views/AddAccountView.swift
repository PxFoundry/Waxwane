import SwiftUI
import WaxwaneKit

/// The Add Account window, one screen per `AddAccountViewModel.Step`.
struct AddAccountView: View {
    @Bindable var model: AddAccountViewModel
    /// Dismisses the window; the app wires this up.
    var onClose: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            switch model.step {
            case .chooseAgent: chooseAgent
            case .claudeInstructions: claudeInstructions
            case .claudeToken: claudeToken
            case .codexSignIn: codexSignIn
            case .working(let message): working(message)
            case .done(let message): done(message)
            case .failed(let message): failed(message)
            }
        }
        .padding(24)
        .frame(width: 420, alignment: .topLeading)
        .background(Theme.panelBackground)
        .foregroundStyle(Theme.textPrimary)
        .preferredColorScheme(.dark)
    }

    private func heading(_ text: String) -> some View {
        Text(text).font(Theme.title)
    }

    private func back(to step: AddAccountViewModel.Step) -> some View {
        Button("Back") { model.step = step }
    }

    private var chooseAgent: some View {
        VStack(alignment: .leading, spacing: 16) {
            heading("Add an account")
            Button("Claude") { model.step = .claudeInstructions }
                .controlSize(.large)
            Button("Codex") { model.step = .codexSignIn }
                .controlSize(.large)
        }
    }

    private var claudeInstructions: some View {
        VStack(alignment: .leading, spacing: 16) {
            heading("Add a Claude account")
            VStack(alignment: .leading, spacing: 8) {
                Text("1. In Claude Code, run /login and sign in to the account you want to add.")
                Text("2. Then click Add.")
            }
            .font(Theme.body)
            Button("Use a setup token instead") { model.step = .claudeToken }
                .buttonStyle(.link)
            HStack {
                back(to: .chooseAgent)
                Spacer()
                Button("Add") { Task { await model.addClaudeCurrentLogin() } }
                    .keyboardShortcut(.defaultAction)
            }
        }
    }

    private var claudeToken: some View {
        VStack(alignment: .leading, spacing: 16) {
            heading("Add with a setup token")
            SecureField("Setup token", text: $model.tokenText)
                .textFieldStyle(.roundedBorder)
            TextField("Email (optional)", text: $model.tokenEmail)
                .textFieldStyle(.roundedBorder)
            HStack {
                back(to: .claudeInstructions)
                Spacer()
                Button("Add") { Task { await model.addClaudeToken() } }
                    .keyboardShortcut(.defaultAction)
                    .disabled(!model.canSubmitToken)
            }
        }
    }

    private var codexSignIn: some View {
        VStack(alignment: .leading, spacing: 16) {
            heading("Add a Codex account")
            TextField("Display name (optional)", text: $model.codexName)
                .textFieldStyle(.roundedBorder)
            HStack {
                back(to: .chooseAgent)
                Spacer()
                Button("Sign in with ChatGPT") { Task { await model.signInCodex() } }
                    .keyboardShortcut(.defaultAction)
            }
        }
    }

    private func working(_ message: String) -> some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 10) {
                ProgressView().controlSize(.small)
                Text(message)
            }
            if model.canCancelSignIn {
                HStack {
                    Spacer()
                    Button("Cancel", action: model.cancelSignIn)
                        .keyboardShortcut(.cancelAction)
                }
            }
        }
    }

    private func done(_ message: String) -> some View {
        VStack(alignment: .leading, spacing: 16) {
            Label(message, systemImage: "checkmark.circle.fill")
            HStack {
                Spacer()
                Button("Done", action: onClose)
                    .keyboardShortcut(.defaultAction)
            }
        }
    }

    private func failed(_ message: String) -> some View {
        VStack(alignment: .leading, spacing: 16) {
            Label(message, systemImage: "exclamationmark.triangle.fill")
                .foregroundStyle(Theme.attention)
            HStack {
                Spacer()
                Button("Try again") { model.step = .chooseAgent }
                    .keyboardShortcut(.defaultAction)
            }
        }
    }
}
