import Foundation

/// Sample reels for "Try the demo" (no slashloop account needed) and the App
/// Store screenshots. The videos ship in the app bundle, so the whole flow,
/// from save to Photos to the Instagram handoff, works offline.
@MainActor
enum DemoData {
    /// Groups marked posted during this demo run.
    private static var posted: [String: Date] = [:]

    static func calendar(now: Date = Date()) -> CalendarResponse {
        let calendar = Calendar.current
        let today = calendar.startOfDay(for: now)
        func at(_ dayOffset: Int, _ hour: Int, _ minute: Int = 0) -> TimeInterval {
            let day = calendar.date(byAdding: .day, value: dayOffset, to: today)!
            return calendar.date(bySettingHour: hour, minute: minute, second: 0, of: day)!.timeIntervalSince1970
        }

        var groups = [
            group("demo-1", reel: 1, date: max(now.addingTimeInterval(2 * 3600), Date(timeIntervalSince1970: at(0, 18))).timeIntervalSince1970,
                  caption: "3 tiny habits that fixed my mornings ☀️ Save this for tomorrow.\n\n#morningroutine #productivity #habits",
                  providers: ["instagram", "tiktok"]),
            group("demo-2", reel: 2, date: at(1, 9, 30),
                  caption: "POV: you batch-film a whole week of content in one afternoon 🎬\n\n#contentcreator #creatortips #reels",
                  providers: ["instagram"]),
            group("demo-3", reel: 3, date: at(2, 12),
                  caption: "The hook formula behind our best reel this month 👇 Comment HOOK and I'll send the template.\n\n#hooks #socialmediatips",
                  providers: ["instagram", "youtube"]),
            group("demo-5", reel: 1, date: at(4, 17, 45),
                  caption: "Stop scrolling for ideas. Steal these 5 reel formats instead 🔁\n\n#reelideas #instagramgrowth",
                  providers: ["instagram"]),
            group("demo-4", reel: 4, date: at(-1, 19),
                  caption: "Behind the scenes of a 60-second edit ✂️\n\n#editing #behindthescenes",
                  providers: ["instagram"], state: .postedManually, postState: "PUBLISHED"),
        ]
        for (id, date) in posted {
            guard let index = groups.firstIndex(where: { $0.groupId == id }) else { continue }
            let old = groups[index]
            groups[index] = PostGroup(groupId: old.groupId, publishDate: date.timeIntervalSince1970, content: old.content,
                                      media: old.media, state: .postedManually, posts: old.posts)
        }
        return CalendarResponse(groups: groups, drafts: [])
    }

    static func markPosted(_ groupId: String) {
        posted[groupId] = Date()
    }

    static func reset() {
        posted = [:]
    }

    private static func group(_ id: String, reel: Int, date: TimeInterval, caption: String, providers: [String],
                              state: PostGroup.State = .queued, postState: String = "QUEUE") -> PostGroup {
        let video = Bundle.main.url(forResource: "demo-reel-\(reel)", withExtension: "mp4")?.absoluteString ?? ""
        let cover = Bundle.main.url(forResource: "demo-reel-\(reel)", withExtension: "jpg")?.absoluteString
        let posts = providers.map { provider in
            Post(id: "\(id)-\(provider)", provider: provider,
                 account: .init(id: "demo-\(provider)", name: "Slashloop Demo", profile: "slashloop.demo", picture: nil),
                 state: postState, releaseUrl: nil, error: nil, needsReconnect: nil)
        }
        return PostGroup(groupId: id, publishDate: date, content: caption,
                         media: [Media(type: "video", url: video, thumbnail: cover, alt: nil)],
                         state: state, posts: posts)
    }
}
