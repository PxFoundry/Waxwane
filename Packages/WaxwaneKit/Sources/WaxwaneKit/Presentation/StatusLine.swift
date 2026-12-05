/// The one-line status under the Orbit panel header.
public struct StatusLine: Equatable, Sendable {
    public var text: String
    public var action: StatusAction?
    public var isAttention: Bool

    public init(text: String, action: StatusAction?, isAttention: Bool) {
        self.text = text
        self.action = action
        self.isAttention = isAttention
    }

    /// The most important status, or nil when there is nothing to say.
    ///
    /// Claude errors other than an unsupported schema show on the account rows instead.
    public static func make(
        autoSwitch: AutoSwitchHost.State,
        claudeSwap: ClaudeSwapInstallState?,
        claudeError: WaxwaneError?
    ) -> StatusLine? {
        switch claudeSwap {
        case .missing:
            return StatusLine(text: "claude-swap not installed — Set up", action: .setUpClaudeSwap, isAttention: false)
        case .broken:
            return StatusLine(text: "claude-swap isn't working — Set up", action: .setUpClaudeSwap, isAttention: false)
        case .installed, nil:
            break
        }
        if case .unsupportedSchema = claudeError {
            return StatusLine(text: "claude-swap version not supported", action: nil, isAttention: false)
        }
        switch autoSwitch {
        case .stopped:
            return StatusLine(text: "⚠ Auto-switch stopped — Restart", action: .restartAutoSwitch, isAttention: true)
        case .blocked(AutoSwitchBlockReason.checking):
            return StatusLine(text: "Checking claude-swap…", action: nil, isAttention: false)
        case .blocked(AutoSwitchBlockReason.unchecked):
            return StatusLine(
                text: "Auto-switch waiting: couldn't check claude-swap's menu bar", action: .openSettings,
                isAttention: false)
        case .blocked:
            return StatusLine(
                text: "Auto-switch waiting: turn off claude-swap's menu bar", action: .openSettings, isAttention: false)
        case .running:
            return StatusLine(text: "Auto-switch running", action: nil, isAttention: false)
        case .off, .starting:
            return nil
        }
    }
}

public enum StatusAction: Equatable, Sendable {
    case setUpClaudeSwap, restartAutoSwitch, openSettings
}
