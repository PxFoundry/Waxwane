import Foundation

/// One line of `cswap auto --json` output (claude-swap schema 1).
public enum AutoSwitchEvent: Equatable, Sendable {
    case switched(trigger: String, fromNumber: Int?, toNumber: Int?, toEmail: String?, dryRun: Bool)
    case quarantined(number: Int?, email: String?, reason: String?)
    case allExhausted(earliestResetAt: String?)
    case configWarning(message: String)
    case error(message: String)
    /// Any other event kind, such as `poll` or `sleep`.
    case other(String)

    /// Decodes a line of output; returns nil for anything that isn't a JSON object with an `event`.
    public static func decode(line: String) -> AutoSwitchEvent? {
        guard
            let object = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any],
            let kind = object["event"] as? String
        else { return nil }

        switch kind {
        case "switch":
            let from = object["from"] as? [String: Any]
            let to = object["to"] as? [String: Any]
            return .switched(
                trigger: object["trigger"] as? String ?? "",
                fromNumber: from?["number"] as? Int,
                toNumber: to?["number"] as? Int,
                toEmail: nonEmpty(to?["email"]),
                dryRun: object["dryRun"] as? Bool ?? false)
        case "account-quarantined":
            return .quarantined(
                number: object["number"] as? Int,
                email: nonEmpty(object["email"]),
                reason: object["reason"] as? String)
        case "all-exhausted":
            return .allExhausted(earliestResetAt: object["earliestResetAt"] as? String)
        case "config-warning":
            return .configWarning(message: object["message"] as? String ?? "")
        case "error":
            return .error(message: object["message"] as? String ?? "")
        default:
            return .other(kind)
        }
    }

    /// A string value, with an empty one treated as missing.
    private static func nonEmpty(_ value: Any?) -> String? {
        guard let string = value as? String, !string.isEmpty else { return nil }
        return string
    }
}
