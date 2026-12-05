import Foundation

/// How long ago something happened: "just now", "5m ago", "2h ago" or "3d ago".
enum AgeText {
    static func ago(_ age: TimeInterval) -> String {
        let minutes = Int(age / 60)
        if minutes < 1 { return "just now" }
        if minutes < 60 { return "\(minutes)m ago" }
        if minutes < 24 * 60 { return "\(minutes / 60)h ago" }
        return "\(minutes / (24 * 60))d ago"
    }
}
