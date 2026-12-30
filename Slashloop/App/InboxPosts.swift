import Foundation

/// Slideshows you said you posted from the TikTok inbox. slashloop finds the
/// post on the account by itself, but only checks every half hour; until then
/// this keeps them out of To post.
enum InboxPosts {
    private static let key = "postedFromTikTokInbox"
    private static let limit = 200

    static func contains(_ groupId: String) -> Bool { saved.contains(groupId) }

    static func add(_ groupId: String) {
        guard !contains(groupId) else { return }
        UserDefaults.standard.set(Array((saved + [groupId]).suffix(limit)), forKey: key)
    }

    static func reset() { UserDefaults.standard.removeObject(forKey: key) }

    private static var saved: [String] { UserDefaults.standard.stringArray(forKey: key) ?? [] }
}
