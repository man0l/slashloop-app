import Foundation

/// "Only my accounts": someone signed in with an invited email sees just the
/// reels on the accounts they connected, not every account on the team. On
/// unless turned off in Settings; off shows every post again. slashloop
/// narrows the feed (GET /api/social/posts?accounts=mine) and says whether the
/// switch applies to this login at all — an owner's feed is never narrowed,
/// so the switch only shows up for invited accounts.
enum AccountScope {
    /// UserDefaults key for the Settings switch; on unless turned off.
    static let onlyMineKey = "onlyMyAccounts"
    /// UserDefaults key: the last feed said this login is an invited account.
    static let availableKey = "onlyMyAccountsAvailable"

    static var onlyMine: Bool { UserDefaults.standard.object(forKey: onlyMineKey) as? Bool ?? true }

    /// The query items the feed request carries for the switch.
    static func queryItems(onlyMine: Bool = AccountScope.onlyMine) -> [URLQueryItem] {
        onlyMine ? [URLQueryItem(name: "accounts", value: "mine")] : []
    }

    /// Remember whether the switch applies to this login (shown in Settings).
    static func remember(_ filter: CalendarResponse.AccountsFilter?) {
        UserDefaults.standard.set(filter?.available ?? false, forKey: availableKey)
    }
}
