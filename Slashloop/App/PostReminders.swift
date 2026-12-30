import Foundation
import UserNotifications

/// "Time to post" notifications for the reels planned in slashloop to be
/// posted by hand: one local notification at each reel's time. They're
/// rebuilt from the feed every time today's queue loads, so a reel marked
/// posted, moved or deleted (here or on the web) drops its reminder then.
/// Lanes that aren't in the queue, or are switched off in Settings, send none.
/// Tapping one opens the reel.
@Observable
final class PostReminders: NSObject, UNUserNotificationCenterDelegate {
    static let shared = PostReminders()

    /// UserDefaults key for the Settings switch; on unless turned off.
    static let enabledKey = "postReminders"
    /// iOS keeps at most 64 pending notifications per app.
    static let limit = 60
    private static let prefix = "post-reminder."

    /// The reel a tapped reminder asks to open; the queue opens it and clears this.
    var opened: String?

    static var isEnabled: Bool { UserDefaults.standard.object(forKey: enabledKey) as? Bool ?? true }

    struct Reminder: Equatable {
        let id: String
        let groupId: String
        let date: Date
        let title: String
        /// The lanes it's for, so you know which account to post on.
        let lanes: String
        let body: String
    }

    /// What the last sync was built from; nil until today's queue has loaded.
    @ObservationIgnored private var groups: [PostGroup]?
    @ObservationIgnored private var rebuilding: Task<Void, Never>?

    /// The reminders `groups` call for: reels still waiting to be posted by
    /// hand on a lane that isn't `muted`, with a time after `now`, soonest first.
    static func plan(_ groups: [PostGroup], muted: LaneSet = LaneSet(), now: Date = Date()) -> [Reminder] {
        let due = groups
            .compactMap { group -> (group: PostGroup, date: Date, posts: [Post])? in
                let posts = group.posts.filter { $0.isManualToPost && !muted.contains($0.account.lane ?? "") }
                guard let date = group.date, date > now, !posts.isEmpty else { return nil }
                return (group, date, posts)
            }
            .sorted { $0.date < $1.date }
            .prefix(limit)
        return due.map { group, date, posts in
            let platforms = Set(posts.map { Provider.name($0.provider) }).sorted()
            let hook = group.content.split(whereSeparator: \.isNewline).first.map(String.init) ?? ""
            return Reminder(
                id: prefix + group.groupId,
                groupId: group.groupId,
                date: date,
                title: "Time to post on \(platforms.joined(separator: ", "))",
                lanes: Set(posts.compactMap(\.account.lane)).sorted().joined(separator: ", "),
                body: hook.isEmpty ? "Your reel is ready to post by hand." : hook
            )
        }
    }

    /// Replaces the pending reminders with the ones `groups` call for.
    @MainActor
    func sync(_ groups: [PostGroup]) async {
        self.groups = groups
        await resync()
    }

    /// Rebuilds the reminders after a change in Settings. One rebuild at a
    /// time, so the last change wins.
    @MainActor
    func resync() async {
        let previous = rebuilding
        let task = Task {
            await previous?.value
            await rebuild()
        }
        rebuilding = task
        await task.value
    }

    /// Asks for permission the first time there's something to remind about.
    @MainActor
    private func rebuild() async {
        guard Self.isEnabled else { return await clear() }
        // Nothing loaded yet: leave what's pending; the queue's load rebuilds it.
        guard let groups else { return }
        let center = UNUserNotificationCenter.current()
        let reminders = Self.plan(groups, muted: AccountScope.muted)
        var status = await center.notificationSettings().authorizationStatus
        if status == .notDetermined, !reminders.isEmpty {
            _ = try? await center.requestAuthorization(options: [.alert, .sound, .badge])
            status = await center.notificationSettings().authorizationStatus
        }
        await clear()
        guard [.authorized, .provisional, .ephemeral].contains(status) else { return }
        for reminder in reminders {
            let content = UNMutableNotificationContent()
            content.title = reminder.title
            content.subtitle = reminder.lanes
            content.body = reminder.body
            content.sound = .default
            content.userInfo = ["groupId": reminder.groupId]
            // The reel's time is an instant, whatever the time zone.
            let wait = reminder.date.timeIntervalSinceNow
            guard wait > 1 else { continue }
            let trigger = UNTimeIntervalNotificationTrigger(timeInterval: wait, repeats: false)
            try? await center.add(UNNotificationRequest(identifier: reminder.id, content: content, trigger: trigger))
        }
    }

    /// Drops one reel's reminder (marked posted, deleted), for later rebuilds too.
    @MainActor
    func cancel(_ groupIds: some Sequence<String>) {
        let dropped = Set(groupIds)
        groups?.removeAll { dropped.contains($0.groupId) }
        let ids = dropped.map { Self.prefix + $0 }
        UNUserNotificationCenter.current().removePendingNotificationRequests(withIdentifiers: ids)
    }

    /// Drops every reminder.
    private func clear() async {
        let center = UNUserNotificationCenter.current()
        let ids = await center.pendingNotificationRequests().map(\.identifier).filter { $0.hasPrefix(Self.prefix) }
        center.removePendingNotificationRequests(withIdentifiers: ids)
    }

    // MARK: UNUserNotificationCenterDelegate

    /// Shown as a banner even with the app open.
    func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification) async -> UNNotificationPresentationOptions {
        [.banner, .list, .sound]
    }

    func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse) async {
        guard let groupId = response.notification.request.content.userInfo["groupId"] as? String else { return }
        await MainActor.run { opened = groupId }
    }
}
