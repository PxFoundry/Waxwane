import Foundation

/// Carries a few preferences over from claude-swap's `menubar_settings.json`.
public enum LegacyCarryOver {
    private struct Legacy: Decodable {
        var autoSwitchEnabled: Bool?
        var refreshInterval: Int?
        var titlePct: String?

        enum CodingKeys: String, CodingKey {
            case autoSwitchEnabled = "auto_switch_enabled"
            case refreshInterval = "refresh_interval"
            case titlePct = "title_pct"
        }

        /// Each key decodes on its own, so a value of the wrong type costs only that preference.
        init(from decoder: any Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            autoSwitchEnabled = (try? c.decodeIfPresent(Bool.self, forKey: .autoSwitchEnabled)) ?? nil
            refreshInterval = (try? c.decodeIfPresent(Int.self, forKey: .refreshInterval)) ?? nil
            titlePct = (try? c.decodeIfPresent(String.self, forKey: .titlePct)) ?? nil
        }
    }

    public static func apply(fileAt url: URL, to s: inout WaxwaneSettings) {
        guard let data = try? Data(contentsOf: url),
              let legacy = try? JSONDecoder().decode(Legacy.self, from: data) else { return }
        if let auto = legacy.autoSwitchEnabled {
            s.autoSwitchEnabled = auto
        }
        if let raw = legacy.refreshInterval, let interval = RefreshInterval(rawValue: raw) {
            s.refreshInterval = interval
        }
        switch legacy.titlePct {
        case "5h": s.menuBarNumbers = .fiveHour
        case "7d": s.menuBarNumbers = .weekly
        case "both", "off": s.menuBarNumbers = .both
        default: break
        }
    }
}
