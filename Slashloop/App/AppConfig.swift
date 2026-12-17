import Foundation

enum AppConfig {
    static let urlScheme = "slashloop"
    static let defaultAPIBase = "https://mcp.slashloop.dev"
    private static let apiBaseOverrideKey = "apiBaseOverride"

    /// The Slashloop server. Info.plist `SlashloopAPIBase`, unless overridden in Settings.
    static var apiBase: URL {
        get {
            let raw = UserDefaults.standard.string(forKey: apiBaseOverrideKey)
                ?? info("SlashloopAPIBase")
                ?? defaultAPIBase
            return URL(string: raw.trimmingCharacters(in: CharacterSet(charactersIn: "/ "))) ?? URL(string: defaultAPIBase)!
        }
        set {
            let value = newValue.absoluteString
            if value == (info("SlashloopAPIBase") ?? defaultAPIBase) {
                UserDefaults.standard.removeObject(forKey: apiBaseOverrideKey)
            } else {
                UserDefaults.standard.set(value, forKey: apiBaseOverrideKey)
            }
        }
    }

    /// Meta app id Instagram's "Share to Reels" requires on the pasteboard.
    static var facebookAppID: String { info("FacebookAppID") ?? "1817307489408008" }

    private static func info(_ key: String) -> String? {
        guard let value = Bundle.main.object(forInfoDictionaryKey: key) as? String, !value.isEmpty else { return nil }
        return value
    }
}
