import Foundation

/// Which reels the queue holds, and which lanes send a "time to post"
/// reminder. A lane is the set of accounts slashloop groups together
/// (calmexam, sloane, …), whichever login connected them, so one login on the
/// phone can cover accounts connected with several emails.
///
/// The queue shows either the lanes picked in Settings or, with none picked,
/// what it always did: for an invited login just the accounts it connected
/// ("Only my accounts", on unless turned off), otherwise every account.
/// slashloop narrows the feed (GET /api/social/posts?lane=… or ?accounts=mine)
/// and sends the lanes there are to pick from.
enum AccountScope {
    /// UserDefaults key for "Only my accounts"; on unless turned off.
    static let onlyMineKey = "onlyMyAccounts"
    /// UserDefaults key: the last feed said this login is an invited account.
    static let availableKey = "onlyMyAccountsAvailable"
    /// UserDefaults key: the lanes picked to be shown (LaneSet); empty means none picked.
    static let shownKey = "shownLanes"
    /// UserDefaults key: the lanes that don't send reminders (LaneSet).
    static let mutedKey = "mutedLanes"
    /// UserDefaults key: the lanes the last feed listed (JSON).
    private static let lanesKey = "knownLanes"

    static var onlyMine: Bool { UserDefaults.standard.object(forKey: onlyMineKey) as? Bool ?? true }
    static var shown: LaneSet { LaneSet(storedAt: shownKey) }
    static var muted: LaneSet { LaneSet(storedAt: mutedKey) }

    /// The query items the feed request carries: picked lanes win over "Only my accounts".
    static func queryItems(onlyMine: Bool = AccountScope.onlyMine, shown: LaneSet = AccountScope.shown) -> [URLQueryItem] {
        let list = URLQueryItem(name: "include", value: "lanes")
        if !shown.isEmpty { return shown.sorted.map { URLQueryItem(name: "lane", value: $0) } + [list] }
        return onlyMine ? [URLQueryItem(name: "accounts", value: "mine"), list] : [list]
    }

    /// Remember what Settings offers this login: "Only my accounts", and the lanes.
    static func remember(_ feed: CalendarResponse) {
        UserDefaults.standard.set(feed.accountsFilter?.available ?? false, forKey: availableKey)
        UserDefaults.standard.set(try? JSONEncoder().encode(feed.lanes ?? []), forKey: lanesKey)
    }

    /// The lanes to pick from. A picked lane stays listed even when slashloop
    /// no longer has it, so it can be unpicked. Empty when there's no choice:
    /// a team without lanes has just the accounts without one.
    static var lanes: [Lane] {
        let known = UserDefaults.standard.data(forKey: lanesKey).flatMap { try? JSONDecoder().decode([Lane].self, from: $0) } ?? []
        return choices(known, shown: shown)
    }

    static func choices(_ known: [Lane], shown: LaneSet) -> [Lane] {
        let gone = shown.sorted.filter { id in !known.contains { $0.id == id } }.map { Lane(lane: $0.isEmpty ? nil : $0, accounts: []) }
        let all = known + gone
        return all.count > 1 || !shown.isEmpty ? all : []
    }

    /// The lanes with reels in the queue, the ones that can send reminders.
    static func inQueue(_ lanes: [Lane], shown: LaneSet, onlyMine: Bool) -> [Lane] {
        if !shown.isEmpty { return lanes.filter { shown.contains($0.id) } }
        return onlyMine ? lanes.filter(\.isMine) : lanes
    }

    /// Signed out: another login may not have these lanes.
    static func forgetLanes() {
        for key in [shownKey, mutedKey, lanesKey] { UserDefaults.standard.removeObject(forKey: key) }
    }
}

/// A set of lane ids (`Lane.id`) that @AppStorage can keep, as a JSON list.
struct LaneSet: RawRepresentable, Equatable {
    private var ids: Set<String>

    init(_ ids: Set<String> = []) { self.ids = ids }

    init?(rawValue: String) {
        guard let ids = try? JSONDecoder().decode(Set<String>.self, from: Data(rawValue.utf8)) else { return nil }
        self.ids = ids
    }

    init(storedAt key: String) {
        self = UserDefaults.standard.string(forKey: key).flatMap(LaneSet.init(rawValue:)) ?? LaneSet()
    }

    var rawValue: String {
        (try? JSONEncoder().encode(sorted)).map { String(decoding: $0, as: UTF8.self) } ?? "[]"
    }

    var isEmpty: Bool { ids.isEmpty }
    var sorted: [String] { ids.sorted() }

    func contains(_ id: String) -> Bool { ids.contains(id) }

    mutating func set(_ id: String, _ included: Bool) {
        if included { ids.insert(id) } else { ids.remove(id) }
    }
}
