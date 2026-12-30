import Foundation

/// Launch arguments the App Store screenshot run uses (.github/workflows/screenshots.yml):
/// `-demo YES` signs into the sample reels, `-demoScreen detail|slideshow|posted|select` opens a screen,
/// `-demoNoThumbnails YES` drops their thumbnails, like posts made without one, and
/// `-demoInbox YES` has the slideshow delivered to the TikTok inbox.
@MainActor
enum Screenshots {
    static var screen: String? { UserDefaults.standard.string(forKey: "demoScreen") }
    static var isRunning: Bool { screen != nil }
    nonisolated static var withoutThumbnails: Bool { UserDefaults.standard.bool(forKey: "demoNoThumbnails") }
    nonisolated static var slidesInInbox: Bool { UserDefaults.standard.bool(forKey: "demoInbox") }

    private static var opened = false

    /// Opens the requested screen once, after the first load.
    static func open(model: QueueModel, filter: inout QueueModel.Filter, path: inout [PostGroup], selection: inout Set<String>?) {
        guard !opened else { return }
        opened = true
        switch screen {
        case "detail":
            if let first = model.items(for: .toPost).first { path = [first] }
        case "slideshow":
            if let first = model.items(for: .toPost).first(where: \.isSlideshow) { path = [first] }
        case "posted":
            filter = .posted
        case "select":
            selection = Set(model.items(for: .toPost).prefix(2).map(\.groupId))
        default:
            break
        }
    }
}
