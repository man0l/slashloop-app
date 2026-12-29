import Foundation
import UserNotifications

/// "Time to post" notifications for the reels planned in slashloop to be
/// posted by hand: one local notification at each reel's time. They're
/// rebuilt from the feed every time today's queue loads, so a reel marked
/// posted, moved or deleted (here or on the web) drops its reminder then.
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
        let body: String
    }

    /// The reminders `groups` call for: reels still waiting to be posted by
    /// hand, with a time after `now`, soonest first.
    static func plan(_ groups: [PostGroup], now: Date = Date()) -> [Reminder] {
        let due = groups
            .filter { $0.needsManualPost }
            .compactMap { group in group.date.map { (group, $0) } }
            .filter { $0.1 > now }
            .sorted { $0.1 < $1.1 }
            .prefix(limit)
        return due.map { group, date in
            let platforms = Set(group.posts.filter(\.isManualToPost).map { Provider.name($0.provider) }).sorted()
            let hook = group.content.split(whereSeparator: \.isNewline).first.map(String.init) ?? ""
            return Reminder(
                id: prefix + group.groupId,
                groupId: group.groupId,
                date: date,
                title: "Time to post on \(platforms.joined(separator: ", "))",
                body: hook.isEmpty ? "Your reel is ready to post by hand." : hook
            )
        }
    }

    /// Replaces the pending reminders with the ones `groups` call for. Asks
    /// for permission the first time there's something to remind about.
    func sync(_ groups: [PostGroup]) async {
        let center = UNUserNotificationCenter.current()
        let reminders = Self.isEnabled ? Self.plan(groups) : []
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

    /// Drops one reel's reminder (marked posted, deleted).
    func cancel(_ groupIds: some Sequence<String>) {
        let ids = groupIds.map { Self.prefix + $0 }
        UNUserNotificationCenter.current().removePendingNotificationRequests(withIdentifiers: ids)
    }

    /// Drops every reminder (signed out, switched off).
    func clear() async {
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
