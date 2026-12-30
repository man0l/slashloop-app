import Foundation

/// Sample reels for "Try the demo" (no slashloop account needed) and the App
/// Store screenshots. They are real reels from the slashloop queue (first 8 s,
/// 540 x 960) and one slideshow, with their real captions and accounts. They ship in the
/// app bundle, so the whole flow, from save to Photos to the Instagram
/// handoff, works offline.
@MainActor
enum DemoData {
    /// Changes made during this demo run (swipes, "Mark posted").
    private static var overrides: [String: (state: PostGroup.State, date: Date?)] = [:]
    /// Reels deleted during this demo run.
    private static var deleted: Set<String> = []

    static func calendar(now: Date = Date()) -> CalendarResponse {
        let calendar = AppTime.calendar
        let today = calendar.startOfDay(for: now)
        func at(_ dayOffset: Int, _ hour: Int, _ minute: Int = 0) -> TimeInterval {
            let day = calendar.date(byAdding: .day, value: dayOffset, to: today)!
            return calendar.date(bySettingHour: hour, minute: minute, second: 0, of: day)!.timeIntervalSince1970
        }
        // Today's reels start an hour from now (19:00 at the latest), 90 min apart.
        let first = min(now.addingTimeInterval(3600).timeIntervalSince1970, at(0, 19))
        let slot = { (n: Int) in first + Double(n) * 5400 }

        let earlier = { (hours: Double) in max(today.timeIntervalSince1970 + 60, now.timeIntervalSince1970 - hours * 3600) }

        var groups = [
            group("demo-1", reel: 2, date: slot(0),
                  caption: "25 or 45? no calculator #satprep #sat #satmath",
                  account: sloane, providers: ["instagram", "tiktok", "youtube"]),
            group("demo-2", reel: 1, date: slot(1),
                  caption: "Pause it before the teacher walks past.\n\n6x − 9 = 21. What is 2x − 3? Pause it, find it, drop what you got below. Number only. Hint: divide the whole thing.\n\n#SAT #SATmath #digitalSAT #SATprep #algebra",
                  account: calmExam, providers: ["instagram"]),
            slideshow("demo-9", slides: 5, date: slot(0) + 2700,
                      caption: "the 20% trap. comment your answer ⬇️ the app is CalmLock SAT Math #sat #satmath #satprep #mathtricks",
                      account: sloane),
            group("demo-3", reel: 3, date: slot(2),
                  caption: "Send this to the friend who's stuck at 700.\n\nIn this town, every elevator stops at floor 700. Everyone rides. The 800 button just blinks.\n\n#inthistown #roblox #SATmath #desmos",
                  account: calmExam, providers: ["instagram"]),
            group("demo-6", reel: 6, date: slot(3),
                  caption: "March 6 SAT: pause it before mom checks ur SAT prep. Round 1/3.\n\nWhen a question says \"for all values of x\", don't expand anything. Open Desmos.\n\n#SAT #SATmath #digitalSAT #Desmos",
                  account: calmExam, providers: ["instagram"], state: .draft, postState: "DRAFT"),
            group("demo-5", reel: 4, date: at(1, 18),
                  caption: "studied 0 days. clicked Next first.\nfollow for the score reveal in pt 2\n\n#inthistown #sat #satmath #digitalsat #studygram",
                  account: calmExam, providers: ["instagram"]),
            group("demo-7", reel: 7, date: at(1, 16, 30),
                  caption: "she posted his receipt. was the margarita too savage? #storytime #glowup #btw",
                  account: julia, providers: ["instagram"]),
            group("demo-4", reel: 5, date: earlier(3),
                  caption: "In this town, your house is as tall as your SAT Math score 🏠📈\n\nComment CHECK and I'll DM you the CalmExam link.\n\n#roblox #inthistown #robloxstory #sat",
                  account: calmExam, providers: ["instagram"], state: .postedManually, postState: "MANUAL"),
            group("demo-8", reel: 8, date: earlier(7),
                  caption: "5 or 7? be honest 👀 #satprep #sat #satmath",
                  account: sloane, providers: ["instagram", "youtube"], state: .postedManually, postState: "MANUAL"),
        ]
        for (id, change) in overrides {
            guard let index = groups.firstIndex(where: { $0.groupId == id }) else { continue }
            groups[index] = groups[index].with(state: change.state, date: change.date)
        }
        groups.removeAll { deleted.contains($0.groupId) }
        return CalendarResponse(groups: groups, drafts: [])
    }

    static func set(_ groupId: String, state: PostGroup.State, date: Date? = nil) {
        overrides[groupId] = (state, date)
    }

    static func markPosted(_ groupId: String) {
        set(groupId, state: .postedManually)
    }

    static func delete(_ groupId: String) {
        deleted.insert(groupId)
    }

    static func reset() {
        overrides = [:]
        deleted = []
    }

    private typealias Account = (name: String, profile: String)
    private static let calmExam: Account = ("Sat Math Prep App", "calmexam")
    private static let sloane: Account = ("Sloane", "sloane.satprep")
    private static let julia: Account = ("Julia | Austin", "julia.honest")

    private static func slideshow(_ id: String, slides: Int, date: TimeInterval, caption: String, account: Account) -> PostGroup {
        let media = (1...slides).map { slide in
            Media(type: "image", url: Bundle.main.url(forResource: "demo-slide-\(slide)", withExtension: "jpg")?.absoluteString ?? "", thumbnail: nil, alt: nil)
        }
        let inInbox = Screenshots.slidesInInbox
        let post = Post(id: "\(id)-tiktok", provider: "tiktok",
                        account: .init(id: "demo-\(account.profile)-tiktok", name: account.name, profile: account.profile, picture: nil),
                        state: inInbox ? "PUBLISHED" : "QUEUE", releaseUrl: inInbox ? "https://www.tiktok.com/messages" : nil, error: nil, needsReconnect: nil)
        return PostGroup(groupId: id, publishDate: date, content: caption, media: media, state: inInbox ? .published : .queued, posts: [post])
    }

    private static func group(_ id: String, reel: Int, date: TimeInterval, caption: String, account: Account,
                              providers: [String], state: PostGroup.State = .queued, postState: String = "QUEUE") -> PostGroup {
        let video = Bundle.main.url(forResource: "demo-reel-\(reel)", withExtension: "mp4")?.absoluteString ?? ""
        let cover = Screenshots.withoutThumbnails ? nil : Bundle.main.url(forResource: "demo-reel-\(reel)", withExtension: "jpg")?.absoluteString
        let posts = providers.map { provider in
            Post(id: "\(id)-\(provider)", provider: provider,
                 account: .init(id: "demo-\(account.profile)-\(provider)", name: account.name, profile: account.profile, picture: nil),
                 state: postState, releaseUrl: nil, error: nil, needsReconnect: nil)
        }
        return PostGroup(groupId: id, publishDate: date, content: caption,
                         media: [Media(type: "video", url: video, thumbnail: cover, alt: nil)],
                         state: state, posts: posts)
    }
}
