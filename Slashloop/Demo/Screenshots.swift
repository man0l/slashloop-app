import Foundation

/// Launch arguments the App Store screenshot run uses (.github/workflows/screenshots.yml):
/// `-demo YES` signs into the sample reels, `-demoScreen detail|posted` opens a screen.
@MainActor
enum Screenshots {
    static var screen: String? { UserDefaults.standard.string(forKey: "demoScreen") }
    static var isRunning: Bool { screen != nil }

    private static var opened = false

    /// Opens the requested screen once, after the first load.
    static func open(model: QueueModel, filter: inout QueueModel.Filter, path: inout [PostGroup]) {
        guard !opened else { return }
        opened = true
        switch screen {
        case "detail":
            if let first = model.items(for: .toPost).first { path = [first] }
        case "posted":
            filter = .posted
        default:
            break
        }
    }
}
