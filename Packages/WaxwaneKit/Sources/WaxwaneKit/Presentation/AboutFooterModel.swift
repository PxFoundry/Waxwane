import Foundation

/// The bottom of the Settings window: the app's version and who made it.
public struct AboutFooterModel: Equatable, Sendable {
    public static let studioName = "Pixel Foundry"
    public static let studioURL = URL(string: "https://pxfoundry.app")!

    /// "Version 0.1.0", with the build number when it says more; nil when the bundle has no version.
    public var versionText: String?
    /// "Developed by Pixel Foundry", with only the studio name linked to its site.
    public var credit: AttributedString

    /// - Parameter infoDictionary: The app bundle's Info.plist values, such as `Bundle.main.infoDictionary`.
    public init(infoDictionary: [String: Any]?) {
        func value(_ key: String) -> String? {
            let text = (infoDictionary?[key] as? String)?.trimmingCharacters(in: .whitespaces)
            return text?.isEmpty == false ? text : nil
        }
        if let version = value("CFBundleShortVersionString") {
            if let build = value("CFBundleVersion"), build != version {
                versionText = "Version \(version) (\(build))"
            } else {
                versionText = "Version \(version)"
            }
        } else {
            versionText = nil
        }

        var studio = AttributedString(Self.studioName)
        studio.link = Self.studioURL
        credit = AttributedString("Developed by ") + studio
    }
}
