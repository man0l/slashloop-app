import UIKit
import XCTest
@testable import Slashloop

final class PairLinkTests: XCTestCase {
    private let code = "eyJzIjoidSJ9." + String(repeating: "ab", count: 32)

    func testReadsTheQRLink() {
        XCTAssertEqual(PairLink.code(from: "slashloop://pair?code=\(code)"), code)
        XCTAssertEqual(PairLink.code(from: URL(string: "slashloop://pair?code=\(code)")!), code)
    }

    func testAcceptsABareCode() {
        XCTAssertEqual(PairLink.code(from: "  \(code)\n"), code)
    }

    func testIgnoresAnythingElse() {
        XCTAssertNil(PairLink.code(from: "https://example.com/?code=\(code)"))
        XCTAssertNil(PairLink.code(from: "slashloop://other?code=\(code)"))
        XCTAssertNil(PairLink.code(from: "slashloop://pair"))
        XCTAssertNil(PairLink.code(from: "hello"))
    }
}

final class PKCETests: XCTestCase {
    func testRFC7636Vector() {
        let pkce = PKCE(verifier: "dBjftJeZ4CVP-mB92K27uhbUJU1p1r_wW1gFWFOEjXk")
        XCTAssertEqual(pkce.challenge, "E9Melhoa2OwvFrEMTJguCHaoeK1t8URWbuGJSstw-cM")
    }

    func testRandomVerifierIsServerShaped() {
        let pkce = PKCE()
        // The server takes exactly a 43-char base64url S256 challenge.
        XCTAssertEqual(pkce.challenge.count, 43)
        XCTAssertNil(pkce.challenge.range(of: "[^A-Za-z0-9_-]", options: .regularExpression))
        XCTAssertNotEqual(PKCE().verifier, pkce.verifier)
    }
}

final class ModelTests: XCTestCase {
    func testDecodesTheCalendarFeed() throws {
        let json = """
        {"groups":[{"groupId":"g1","publishDate":1900000000,"content":"Hook line\\n#tag",
          "media":[{"type":"video","url":"https://cdn.test/a.mp4","thumbnail":"https://cdn.test/a.jpg"}],
          "state":"queued",
          "posts":[{"id":"p1","provider":"instagram","account":{"id":"i1","name":"Axend","profile":"axend","picture":null,"lane":null},
                    "state":"QUEUE","releaseUrl":null,"error":null,"trialReel":true,
                    "metrics":{"views":1,"syncedAt":1}},
                   {"id":"p2","provider":"tiktok","account":{"id":"t1","name":null,"profile":null,"picture":null,"lane":"a"},
                    "state":"QUEUE","releaseUrl":null,"error":null}]}],
         "drafts":[{"groupId":"g2","publishDate":0,"content":"","media":[{"type":"image","url":"https://cdn.test/b.jpg"}],
                    "state":"something_new","posts":[]}]}
        """
        let feed = try JSONDecoder().decode(CalendarResponse.self, from: Data(json.utf8))
        let group = try XCTUnwrap(feed.groups.first)
        XCTAssertEqual(group.state, .queued)
        XCTAssertTrue(group.isPending)
        XCTAssertEqual(group.video?.url, "https://cdn.test/a.mp4")
        XCTAssertEqual(group.cover, URL(string: "https://cdn.test/a.jpg"))
        XCTAssertEqual(group.providers, ["instagram", "tiktok"])
        XCTAssertEqual(group.instagramPosts.map(\.id), ["p1"])
        XCTAssertEqual(group.posts.first?.label, "Instagram · @axend")

        let draft = try XCTUnwrap(feed.drafts.first)
        XCTAssertNil(draft.date)
        XCTAssertNil(draft.video)
        XCTAssertEqual(draft.state, .unknown)
        // An older server sends no accountsFilter.
        XCTAssertNil(feed.accountsFilter)
    }

    func testOnlyMyAccountsNarrowsTheFeedByDefault() throws {
        let json = """
        {"groups":[],"drafts":[],"accountsFilter":{"available":true,"applied":true}}
        """
        let feed = try JSONDecoder().decode(CalendarResponse.self, from: Data(json.utf8))
        XCTAssertEqual(feed.accountsFilter, .init(available: true, applied: true))

        let defaults = UserDefaults.standard
        let saved = defaults.object(forKey: AccountScope.onlyMineKey)
        defer { defaults.set(saved, forKey: AccountScope.onlyMineKey) }
        defaults.removeObject(forKey: AccountScope.onlyMineKey)
        XCTAssertTrue(AccountScope.onlyMine)
        let list = URLQueryItem(name: "include", value: "lanes")
        XCTAssertEqual(AccountScope.queryItems(shown: LaneSet()), [URLQueryItem(name: "accounts", value: "mine"), list])
        XCTAssertEqual(AccountScope.queryItems(onlyMine: false, shown: LaneSet()), [list])

        AccountScope.remember(feed)
        XCTAssertTrue(defaults.bool(forKey: AccountScope.availableKey))
        AccountScope.remember(CalendarResponse(groups: [], drafts: []))
        XCTAssertFalse(defaults.bool(forKey: AccountScope.availableKey))
    }

    func testPickedLanesReplaceOnlyMyAccounts() throws {
        // Signed in with the email that connected calmexam; sloane came from another one.
        let json = """
        {"groups":[],"drafts":[],"accountsFilter":{"available":true,"applied":false},
         "lanes":[{"lane":"calmexam","accounts":[{"id":"1","provider":"instagram","profile":"calmexam","name":"SAT","mine":true},
                                                 {"id":"2","provider":"youtube","profile":"CalmExam","name":null,"mine":true}]},
                  {"lane":"sloane","accounts":[{"id":"3","provider":"tiktok","profile":null,"name":"Sloane","mine":false}]},
                  {"lane":null,"accounts":[{"id":"4","provider":"tiktok","profile":"x","name":null,"mine":false}]}]}
        """
        let lanes = try XCTUnwrap(JSONDecoder().decode(CalendarResponse.self, from: Data(json.utf8)).lanes)
        XCTAssertEqual(lanes.map(\.title), ["calmexam", "sloane", "No lane"])
        XCTAssertEqual(lanes.map(\.handles), ["calmexam", "Sloane", "x"])

        let picked = LaneSet(["sloane", "calmexam"])
        XCTAssertEqual(AccountScope.queryItems(onlyMine: true, shown: picked), [
            URLQueryItem(name: "lane", value: "calmexam"), URLQueryItem(name: "lane", value: "sloane"), URLQueryItem(name: "include", value: "lanes"),
        ])
        func inQueue(_ shown: LaneSet, onlyMine: Bool) -> [String] {
            AccountScope.inQueue(lanes, shown: shown, onlyMine: onlyMine).map(\.id)
        }
        XCTAssertEqual(inQueue(picked, onlyMine: true), ["calmexam", "sloane"])
        XCTAssertEqual(inQueue(LaneSet(), onlyMine: true), ["calmexam"])
        XCTAssertEqual(inQueue(LaneSet(), onlyMine: false), ["calmexam", "sloane", ""])
    }

    func testLaneChoices() {
        let none = Lane(lane: nil, accounts: [])
        let calm = Lane(lane: "calmexam", accounts: [])
        XCTAssertEqual(AccountScope.choices([none], shown: LaneSet()), [], "a team without lanes has nothing to pick")
        XCTAssertEqual(AccountScope.choices([calm, none], shown: LaneSet()), [calm, none])
        // A picked lane that was renamed since can still be unpicked.
        XCTAssertEqual(AccountScope.choices([calm], shown: LaneSet(["old"])).map(\.id), ["calmexam", "old"])
    }

    func testLaneSetSurvivesStorage() {
        var set = LaneSet(["sloane", ""])
        XCTAssertEqual(LaneSet(rawValue: set.rawValue), set)
        set.set("sloane", false)
        XCTAssertEqual(LaneSet(rawValue: set.rawValue), LaneSet([""]))
        XCTAssertEqual(LaneSet(rawValue: LaneSet().rawValue), LaneSet())
        XCTAssertNil(LaneSet(rawValue: "not json"))
    }

    func testMediaWithoutATypeFallsBackToTheExtension() {
        XCTAssertTrue(Media(type: nil, url: "https://x.test/v.MP4", thumbnail: nil, alt: nil).isVideo)
        XCTAssertFalse(Media(type: nil, url: "https://x.test/v.png", thumbnail: nil, alt: nil).isVideo)
    }

    func testTokenResponseBecomesASession() throws {
        let json = #"{"access_token":"a","refresh_token":"r","expires_in":3600,"user":{"id":"u","email":"e@x.test"}}"#
        let now = Date(timeIntervalSince1970: 1_000)
        let session = try JSONDecoder().decode(TokenResponse.self, from: Data(json.utf8)).session(now: now)
        XCTAssertEqual(session.expiresAt, Date(timeIntervalSince1970: 4_600))
        XCTAssertEqual(session.userID, "u")
        XCTAssertEqual(session.email, "e@x.test")
    }

    func testRefreshesAMinuteEarly() {
        var session = AuthSession(accessToken: "a", refreshToken: "r", expiresAt: Date().addingTimeInterval(30), userID: "u", email: nil)
        XCTAssertTrue(session.needsRefresh)
        session.expiresAt = Date().addingTimeInterval(600)
        XCTAssertFalse(session.needsRefresh)
    }
}

final class LinkRoutingTests: XCTestCase {
    func testMatchesTheLinkToItsPlatform() {
        XCTAssertTrue(LinkRouting.matches("https://www.instagram.com/reel/abc/", provider: "instagram"))
        XCTAssertTrue(LinkRouting.matches("instagram.com/reel/abc", provider: "instagram"))
        XCTAssertTrue(LinkRouting.matches("https://youtu.be/abc", provider: "youtube"))
        XCTAssertFalse(LinkRouting.matches("https://www.instagram.com/reel/abc/", provider: "tiktok"))
        XCTAssertFalse(LinkRouting.matches("https://notinstagram.com/x", provider: "instagram"))
    }
}

@MainActor
final class ReelShareTests: XCTestCase {
    func testReelsSharingWindowMatchesMeta() {
        XCTAssertTrue(ReelShare.reelsDuration.contains(3))
        XCTAssertTrue(ReelShare.reelsDuration.contains(60))
        XCTAssertFalse(ReelShare.reelsDuration.contains(90))
    }

    func testTheOpenStepNamesThePlatform() {
        XCTAssertEqual(ReelShare.Step.open.title(.instagram), "Opening Instagram")
        XCTAssertEqual(ReelShare.Step.open.title(.tiktok), "Opening TikTok")
        XCTAssertEqual(ReelShare.Step.open.title(.youtube), "Opening YouTube")
    }

    func testOnlyShareSheetHandoffsCarryTheFile() {
        let file = URL(fileURLWithPath: "/tmp/reel.mp4")
        XCTAssertEqual(ReelShare.Handoff.shareSheet(file, .youtube).files, [file])
        XCTAssertEqual(ReelShare.Handoff.notInstalled([file, file], .tiktok).files, [file, file])
        XCTAssertEqual(ReelShare.Handoff.app(.tiktok).files, [])
        XCTAssertEqual(ReelShare.Handoff.reelsEditor.files, [])
        XCTAssertEqual(ReelShare.Handoff.tiktokInbox.files, [])
    }

    func testEveryPlatformHasAnAppToOpen() {
        for platform in Platform.allCases {
            XCTAssertFalse(platform.appURLs.isEmpty, platform.name)
        }
        // Each scheme must be in LSApplicationQueriesSchemes, or canOpenURL says no.
        let declared = Bundle.main.object(forInfoDictionaryKey: "LSApplicationQueriesSchemes") as? [String] ?? []
        for url in Platform.allCases.flatMap(\.appURLs) {
            XCTAssertTrue(declared.contains(url.scheme ?? ""), url.absoluteString)
        }
    }

    func testTilesShowWhatTheReelHasOnEachPlatform() {
        func post(_ id: String, _ provider: String, _ state: String, profile: String? = "axend") -> Post {
            Post(id: id, provider: provider, account: .init(id: id, name: "Axend", profile: profile, picture: nil),
                 state: state, releaseUrl: nil, error: nil, needsReconnect: nil)
        }
        let group = PostGroup(groupId: "g", publishDate: 1_900_000_000, content: "hi", media: [], state: .queued, posts: [
            post("i1", "instagram", "QUEUE"), post("i2", "instagram", "ERROR", profile: nil),
            post("t1", "tiktok", "MANUAL"),
        ])
        XCTAssertEqual(Platform.instagram.status(in: group), .scheduled(["@axend", "Axend"]))
        XCTAssertEqual(Platform.tiktok.status(in: group), .posted)
        XCTAssertEqual(Platform.youtube.status(in: group), .notScheduled)

        let open = group.posts.filter(\.isOpen)
        XCTAssertEqual(MarkPostedSheet.preselected(open, platform: .instagram), ["i1", "i2"])
        XCTAssertEqual(MarkPostedSheet.preselected(open, platform: .youtube), [])
        XCTAssertEqual(MarkPostedSheet.preselected(open, platform: nil), ["i1", "i2"])
        XCTAssertEqual(MarkPostedSheet.linkPlaceholder(.youtube), "youtube.com/shorts/…")
    }

    func testCacheFileKeepsAVideoExtension() {
        XCTAssertEqual(VideoCache.localURL(for: URL(string: "https://cdn.test/a.mov")!).pathExtension, "mov")
        XCTAssertEqual(VideoCache.localURL(for: URL(string: "https://cdn.test/stream?id=1")!).pathExtension, "mp4")
        XCTAssertEqual(VideoCache.localURL(for: URL(string: "https://cdn.test/slide.JPG")!).pathExtension, "jpg")
    }
}

@MainActor
final class DemoTests: XCTestCase {
    override func setUp() async throws {
        DemoData.reset()
    }

    func testDemoReelsShipInTheAppAndPlayLocally() throws {
        let groups = DemoData.calendar().groups
        XCTAssertFalse(groups.filter(\.isPending).isEmpty)
        XCTAssertFalse(groups.filter(\.isDone).isEmpty)
        XCTAssertTrue(groups.contains(where: \.isSlideshow))
        for group in groups {
            let files = group.isSlideshow ? group.slides : [try XCTUnwrap(group.video.flatMap { URL(string: $0.url) })]
            for file in files {
                XCTAssertTrue(file.isFileURL, group.groupId)
                XCTAssertTrue(FileManager.default.fileExists(atPath: file.path()), group.groupId)
                // A bundled reel is used in place: no download, no cache copy.
                XCTAssertEqual(VideoCache.cached(file), file)
            }
        }
    }

    func testMarkingADemoReelPostedMovesIt() {
        let first = DemoData.calendar().groups.first(where: \.isPending)!
        DemoData.markPosted(first.groupId)
        let after = DemoData.calendar().groups.first { $0.groupId == first.groupId }!
        XCTAssertEqual(after.state, .postedManually)
    }

    func testTheDemoSessionIsNeverARealOne() {
        XCTAssertTrue(AuthSession.demo.isDemo)
        XCTAssertFalse(AuthSession.demo.needsRefresh)
        let real = AuthSession(accessToken: "a", refreshToken: "r", expiresAt: .distantFuture, userID: "user-1", email: nil)
        XCTAssertFalse(real.isDemo)
    }
}

@MainActor
final class QueueTests: XCTestCase {
    private var session: SessionStore!

    override func setUp() async throws {
        DemoData.reset()
        session = SessionStore()
        session.startDemo()
    }

    func testOpensOnTodayWithTodaysReels() async {
        let model = QueueModel()
        XCTAssertTrue(model.isToday)
        await model.load(session)
        let toPost = model.items(for: .toPost)
        XCTAssertFalse(toPost.isEmpty)
        for group in toPost + model.items(for: .posted) {
            XCTAssertTrue(AppTime.calendar.isDateInToday(group.date!) || group.date! < Date(), group.groupId)
        }
        XCTAssertEqual(toPost.map(\.publishDate), toPost.map(\.publishDate).sorted())
        XCTAssertFalse(toPost.contains { ["demo-5", "demo-7"].contains($0.groupId) }, "tomorrow's reels stay on tomorrow")

        model.day = AppTime.calendar.date(byAdding: .day, value: 1, to: model.day)!
        await model.load(session)
        XCTAssertEqual(model.items(for: .toPost).map(\.groupId), ["demo-7", "demo-5"])
    }

    func testSwipesMoveReelsBetweenDraftAndScheduled() async throws {
        let model = QueueModel()
        await model.load(session)
        let scheduled = try XCTUnwrap(model.items(for: .toPost).first(where: \.isScheduled))
        await model.moveToDraft(scheduled, session: session)
        XCTAssertTrue(model.items(for: .toPost).first { $0.groupId == scheduled.groupId }!.isDraft)

        let at = Date().addingTimeInterval(3600)
        let draft = model.items(for: .toPost).first { $0.groupId == scheduled.groupId }!
        await model.schedule(draft, at: at, session: session)
        let back = model.items(for: .toPost).first { $0.groupId == scheduled.groupId }!
        XCTAssertTrue(back.isScheduled)
        XCTAssertEqual(back.publishDate, at.timeIntervalSince1970, accuracy: 1)
        XCTAssertTrue(back.posts.allSatisfy { $0.state == "QUEUE" })
        XCTAssertNil(model.actionError)
    }

    func testAnOpenReelSwipesOnToOtherDays() async throws {
        let model = QueueModel()
        await model.load(session)
        let pages = model.pages(for: .toPost)
        XCTAssertEqual(pages.map(\.publishDate), pages.map(\.publishDate).sorted(), "soonest first")
        XCTAssertTrue(Set(model.items(for: .toPost).map(\.groupId)).isSubset(of: Set(pages.map(\.groupId))))
        XCTAssertTrue(Set(["demo-5", "demo-7"]).isSubset(of: Set(pages.map(\.groupId))), "tomorrow's reels follow today's")
        XCTAssertTrue(pages.allSatisfy(\.isPending))

        // The same reels whichever day the date bar is on.
        model.day = AppTime.calendar.date(byAdding: .day, value: 1, to: model.day)!
        await model.load(session)
        XCTAssertEqual(model.pages(for: .toPost).map(\.groupId), pages.map(\.groupId))

        let posted = model.pages(for: .posted)
        XCTAssertEqual(Set(posted.map(\.groupId)), ["demo-4", "demo-8"])
        XCTAssertEqual(posted.map(\.publishDate), posted.map(\.publishDate).sorted(by: >), "latest first")
    }

    func testTheOpenedReelIsAlwaysAPage() throws {
        let groups = DemoData.calendar().groups
        let start = try XCTUnwrap(groups.first)
        let rest = Array(groups.dropFirst())
        XCTAssertEqual(PostPager.pageList(rest, opening: start).first?.groupId, start.groupId)
        XCTAssertEqual(PostPager.pageList(groups, opening: start).map(\.groupId), groups.map(\.groupId))
    }

    func testDeletingSelectedReelsRemovesThemForGood() async {
        let model = QueueModel()
        await model.load(session)
        let picked = Set(model.listed(for: .toPost).prefix(2).map(\.groupId))
        XCTAssertEqual(picked.count, 2)

        await model.delete(picked, session: session)
        XCTAssertNil(model.actionError)
        XCTAssertFalse(model.groups.contains { picked.contains($0.groupId) })

        await model.load(session)
        XCTAssertFalse(model.groups.contains { picked.contains($0.groupId) }, "still gone after a reload")
        XCTAssertFalse(model.groups.isEmpty, "the rest stay")
    }
}

@MainActor
final class TimeZoneTests: XCTestCase {
    override func tearDown() async throws {
        UserDefaults.standard.removeObject(forKey: AppTime.key)
    }

    func testFallsBackToTheIPhonesZone() {
        UserDefaults.standard.removeObject(forKey: AppTime.key)
        XCTAssertEqual(AppTime.zone, .current)
        XCTAssertEqual(AppTime.zone(for: ""), .current)
        XCTAssertEqual(AppTime.zone(for: "Not/AZone"), .current)
    }

    func testDaysStartInThePickedZone() throws {
        UserDefaults.standard.set("America/New_York", forKey: AppTime.key)
        XCTAssertEqual(AppTime.zone.identifier, "America/New_York")
        // 03:00 UTC on 18 Dec is still 22:00 on 17 Dec in New York.
        let instant = Date(timeIntervalSince1970: 1_797_562_800) // 2026-12-18T03:00:00Z
        XCTAssertEqual(AppTime.calendar.startOfDay(for: instant), Date(timeIntervalSince1970: 1_797_483_600)) // 2026-12-17T05:00:00Z
        let sofia = AppTime.calendar(in: try XCTUnwrap(TimeZone(identifier: "Europe/Sofia")))
        XCTAssertEqual(sofia.startOfDay(for: instant), Date(timeIntervalSince1970: 1_797_544_800)) // 2026-12-17T22:00:00Z

        let hour = AppTime.dateTime.hour(.twoDigits(amPM: .omitted)).minute(.twoDigits).locale(Locale(identifier: "en_GB"))
        XCTAssertEqual(instant.formatted(hour), "22:00")
        XCTAssertTrue(AppTime.label(AppTime.zone, at: instant).hasPrefix("New York"))
    }

    func testTheQueueOpensOnTodayInThePickedZone() {
        // UTC+14: a different calendar day from the test runner for most of the day.
        UserDefaults.standard.set("Pacific/Kiritimati", forKey: AppTime.key)
        let model = QueueModel()
        let kiritimati = AppTime.calendar(in: TimeZone(identifier: "Pacific/Kiritimati")!)
        XCTAssertEqual(model.day, kiritimati.startOfDay(for: Date()))
        XCTAssertTrue(model.isToday)
    }
}

/// SLA-2003: a reel planned in slashloop as "post manually" waits under To post
/// until it's marked posted, and reminds you at its time.
@MainActor
final class ManualPostTests: XCTestCase {
    private func group(_ id: String, at date: TimeInterval, state: PostGroup.State = .postedManually,
                       rows: [(String, String, Bool?)], content: String = "Hook line\n#tag") -> PostGroup {
        PostGroup(groupId: id, publishDate: date, content: content, media: [], state: state, posts: rows.map { provider, rowState, unposted in
            Post(id: "\(id)-\(provider)", provider: provider, account: .init(id: provider, name: "Axend", profile: "axend", picture: nil),
                 state: rowState, releaseUrl: nil, error: nil, needsReconnect: nil, unposted: unposted)
        })
    }

    /// A reel to post by hand on one account of each lane (nil: an account without one).
    private func reel(_ id: String, at date: TimeInterval, lanes: [String?]) -> PostGroup {
        PostGroup(groupId: id, publishDate: date, content: "Hook line", media: [], state: .postedManually, posts: lanes.enumerated().map { index, lane in
            let provider = ["instagram", "tiktok", "youtube"][index]
            return Post(id: "\(id)-\(index)", provider: provider, account: .init(id: "\(id)-\(index)", name: nil, profile: nil, picture: nil, lane: lane),
                        state: "MANUAL", releaseUrl: nil, error: nil, needsReconnect: nil, unposted: true)
        })
    }

    func testRemindersSkipMutedLanesAndNameTheirLane() {
        let now = Date(timeIntervalSince1970: 1_900_000_000)
        let groups = [
            reel("calm", at: 1_900_000_100, lanes: ["calmexam"]),
            reel("sloane", at: 1_900_000_200, lanes: ["sloane"]),
            reel("both", at: 1_900_000_300, lanes: ["calmexam", "sloane"]),
            reel("none", at: 1_900_000_400, lanes: [nil]),
        ]
        let all = PostReminders.plan(groups, now: now)
        XCTAssertEqual(all.map(\.groupId), ["calm", "sloane", "both", "none"])
        XCTAssertEqual(all.map(\.lanes), ["calmexam", "sloane", "calmexam, sloane", ""])

        let quieter = PostReminders.plan(groups, muted: LaneSet(["calmexam", ""]), now: now)
        XCTAssertEqual(quieter.map(\.groupId), ["sloane", "both"])
        XCTAssertEqual(quieter[1].title, "Time to post on TikTok", "only the lane that isn't muted")
        XCTAssertEqual(quieter[1].lanes, "sloane")
    }

    func testAPlannedManualReelIsStillToPost() throws {
        let json = """
        {"groupId":"g","publishDate":1900000000,"content":"hi","media":[],"state":"posted_manually",
         "posts":[{"id":"p1","provider":"instagram","account":{"id":"i1","name":null,"profile":"axend","picture":null},
                   "state":"MANUAL","releaseUrl":null,"error":null,"unposted":true}]}
        """
        let planned = try JSONDecoder().decode(PostGroup.self, from: Data(json.utf8))
        XCTAssertTrue(planned.needsManualPost)
        XCTAssertTrue(planned.isPending)
        XCTAssertFalse(planned.isDone)
        XCTAssertFalse(planned.isScheduled, "no Draft/Schedule swipe: slashloop won't publish it")
        XCTAssertEqual(Platform.instagram.status(in: planned), .scheduled(["@axend"]))
        XCTAssertEqual(planned.posts.filter(\.isOpen).map(\.id), ["p1"], "Mark posted can tick it")
        XCTAssertEqual(StateBadge.label(planned).0, "Post by hand")

        let marked = planned.with(state: .postedManually)
        XCTAssertFalse(marked.needsManualPost)
        XCTAssertTrue(marked.isDone)
        XCTAssertEqual(Platform.instagram.status(in: marked), .posted)
        XCTAssertEqual(StateBadge.label(marked).0, "Posted")
    }

    func testOnlyTheUnpostedAccountsWait() {
        // Posted to TikTok by hand already, Instagram still to go: the server calls it published.
        let half = group("g", at: 1_900_000_000, state: .published, rows: [("tiktok", "MANUAL", nil), ("instagram", "MANUAL", true)])
        XCTAssertTrue(half.isPending)
        XCTAssertEqual(Platform.tiktok.status(in: half), .posted)
        XCTAssertEqual(Platform.instagram.status(in: half), .scheduled(["@axend"]))
        // An older server sends no flag: MANUAL stays "posted", as before.
        XCTAssertTrue(group("old", at: 1_900_000_000, rows: [("instagram", "MANUAL", nil)]).isDone)
    }

    func testRemindersCoverReelsStillToPostByHand() {
        let now = Date(timeIntervalSince1970: 1_900_000_000)
        let groups = [
            group("later", at: 1_900_007_200, rows: [("instagram", "MANUAL", true), ("youtube", "MANUAL", true)]),
            group("soon", at: 1_900_003_600, rows: [("tiktok", "MANUAL", true)], content: ""),
            group("past", at: 1_899_990_000, rows: [("instagram", "MANUAL", true)]),
            group("posted", at: 1_900_003_600, rows: [("instagram", "MANUAL", nil)]),
            group("auto", at: 1_900_003_600, state: .queued, rows: [("instagram", "QUEUE", nil)]),
        ]
        let plan = PostReminders.plan(groups, now: now)
        XCTAssertEqual(plan.map(\.groupId), ["soon", "later"])
        XCTAssertEqual(plan[0].title, "Time to post on TikTok")
        XCTAssertEqual(plan[0].body, "Your reel is ready to post by hand.")
        XCTAssertEqual(plan[1].title, "Time to post on Instagram, YouTube")
        XCTAssertEqual(plan[1].body, "Hook line")
        XCTAssertEqual(plan[1].date, Date(timeIntervalSince1970: 1_900_007_200))
        XCTAssertEqual(Set(plan.map(\.id)).count, plan.count)

        let many = (0..<100).map { group("g\($0)", at: 1_900_000_100 + Double($0), rows: [("instagram", "MANUAL", true)]) }
        XCTAssertEqual(PostReminders.plan(many, now: now).count, PostReminders.limit)
    }
}

/// TikTok slideshows: in the queue with their slides, before and after slashloop
/// drops them in the TikTok inbox.
@MainActor
final class SlideshowTests: XCTestCase {
    private static let inbox = "https://www.tiktok.com/messages"

    override func setUp() async throws { InboxPosts.reset() }
    override func tearDown() async throws { InboxPosts.reset() }

    private func slideshow(_ id: String = "g", at date: TimeInterval = 1_900_000_000, state: PostGroup.State = .queued, row: String = "QUEUE",
                           link: String? = nil, provider: String = "tiktok", slides: Int = 3) -> PostGroup {
        PostGroup(groupId: id, publishDate: date, content: "Hook line",
                  media: (0..<slides).map { Media(type: "image", url: "https://cdn.test/\(id)-\($0).jpg", thumbnail: nil, alt: nil) }, state: state,
                  posts: [Post(id: "\(id)-1", provider: provider, account: .init(id: "a", name: "Sloane", profile: "Sloane", picture: nil),
                               state: row, releaseUrl: link, error: nil, needsReconnect: nil)])
    }

    func testOnlyPicturesForTikTokAreASlideshow() {
        let scheduled = slideshow()
        XCTAssertTrue(scheduled.isSlideshow)
        XCTAssertEqual(scheduled.slides.map(\.lastPathComponent), ["g-0.jpg", "g-1.jpg", "g-2.jpg"], "in order")
        XCTAssertEqual(scheduled.coverSource, CoverSource(image: scheduled.slides[0], video: nil))
        XCTAssertFalse(slideshow(provider: "pinterest").isSlideshow)
        XCTAssertFalse(slideshow(slides: 0).isSlideshow)

        let reel = PostGroup(groupId: "r", publishDate: 1, content: "", media: [Media(type: "video", url: "https://cdn.test/a.mp4", thumbnail: nil, alt: nil)],
                             state: .queued, posts: scheduled.posts)
        XCTAssertFalse(reel.isSlideshow)
        XCTAssertEqual(Platform.choices(for: scheduled), [.tiktok], "YouTube takes no slideshow")
        XCTAssertEqual(Platform.choices(for: reel), Platform.allCases)
    }

    func testASlideshowInTheTikTokInboxIsStillToPost() {
        let delivered = slideshow(state: .published, row: "PUBLISHED", link: Self.inbox)
        XCTAssertTrue(delivered.isInTikTokInbox)
        XCTAssertTrue(delivered.isPending)
        XCTAssertFalse(delivered.isDone)
        XCTAssertFalse(delivered.isScheduled, "no Draft swipe: it already left slashloop")
        XCTAssertEqual(StateBadge.label(delivered).0, "In TikTok inbox")
        XCTAssertEqual(Platform.tiktok.status(in: delivered), .inInbox(["@Sloane"]))

        // slashloop found the post on the account, or you said you posted it.
        for posted in [slideshow(state: .published, row: "PUBLISHED", link: "https://www.tiktok.com/@sloane/video/1"), delivered.postedFromTikTokInbox()] {
            XCTAssertFalse(posted.isPending)
            XCTAssertTrue(posted.isDone)
            XCTAssertEqual(StateBadge.label(posted).0, "Published")
            XCTAssertEqual(Platform.tiktok.status(in: posted), .posted)
        }
    }

    func testAScheduledSlideshowCanBePostedFromThePhone() {
        let scheduled = slideshow()
        XCTAssertFalse(scheduled.isInTikTokInbox)
        XCTAssertTrue(scheduled.isPending)
        XCTAssertEqual(Platform.tiktok.status(in: scheduled), .scheduled(["@Sloane"]))
        XCTAssertEqual(ReelShare.Step.download.title(.tiktok, slides: 3), "Downloading 3 slides")
        XCTAssertEqual(ReelShare.Step.download.title(.tiktok), "Downloading video")
    }

    func testTheFirstSlideIsTheNewestPhoto() {
        let now = Date(timeIntervalSince1970: 1_900_000_000)
        let dates = ReelShare.slideDates(3, now: now)
        XCTAssertEqual(dates.first, now)
        XCTAssertEqual(dates, dates.sorted(by: >), "a newest-first photo picker shows them 1, 2, 3")
        XCTAssertEqual(Set(dates).count, 3)

        // Saved again once another post's files came after them.
        XCTAssertTrue(ReelShare.canReuse(isSlideshow: true, groupId: "g", lastSaved: "g"))
        XCTAssertFalse(ReelShare.canReuse(isSlideshow: true, groupId: "g", lastSaved: "other"))
        XCTAssertTrue(ReelShare.canReuse(isSlideshow: false, groupId: "g", lastSaved: "other"))
    }

    func testAnInboxSlideshowLeavesToPostOnceYouPostIt() async throws {
        UserDefaults.standard.set(true, forKey: "demoInbox")
        defer { UserDefaults.standard.removeObject(forKey: "demoInbox") }
        DemoData.reset()
        let session = SessionStore()
        session.startDemo()
        let model = QueueModel()
        await model.load(session)
        let delivered = try XCTUnwrap(model.items(for: .toPost).first(where: \.isSlideshow))

        InboxPosts.add(delivered.groupId)
        model.markedPosted(delivered.groupId)
        XCTAssertFalse(model.items(for: .toPost).contains { $0.groupId == delivered.groupId })
        await model.load(session)
        XCTAssertTrue(model.items(for: .posted).contains { $0.groupId == delivered.groupId }, "also before slashloop finds the post")
    }

    // MARK: Slides on the phone

    /// Answers the first slide last, and counts the downloads.
    private actor Server {
        private(set) var calls = 0
        let missing: String?

        init(missing: String? = nil) { self.missing = missing }

        func file(_ slide: URL) async throws -> URL {
            calls += 1
            if slide.lastPathComponent == missing { throw ShareError.download(404) }
            if slide.lastPathComponent.hasSuffix("-0.jpg") { try await Task.sleep(for: .milliseconds(80)) }
            return URL(fileURLWithPath: "/tmp/\(slide.lastPathComponent)")
        }
    }

    func testSlidesComeBackInOrderAndDownloadOnce() async throws {
        let server = Server()
        let cache = SlideCache { try await server.file($0) }
        let slides = slideshow(slides: 5).slides
        async let first = cache.files(slides)
        async let second = cache.files([slides[0]])
        let (all, one) = try await (first, second)
        XCTAssertEqual(all.map(\.lastPathComponent), slides.map(\.lastPathComponent))
        XCTAssertEqual(one.map(\.lastPathComponent), ["g-0.jpg"])
        let calls = await server.calls
        XCTAssertEqual(calls, 5, "a slide asked for twice at once is one download")
    }

    func testAMissingSlideIsNamed() async {
        let server = Server(missing: "g-1.jpg")
        let cache = SlideCache { try await server.file($0) }
        do {
            _ = try await cache.files(slideshow().slides)
            XCTFail("a slideshow with a slide missing must not go out")
        } catch {
            XCTAssertEqual(error.localizedDescription, ShareError.slide(2, 404).errorDescription)
        }
    }

    func testDownloadsTheSlideshowsComingUp() {
        let now = Date(timeIntervalSince1970: 1_900_000_000)
        let day: TimeInterval = 86_400
        let groups = [
            slideshow("tomorrow", at: 1_900_000_000 + day),
            slideshow("tonight", at: 1_900_003_600),
            slideshow("inbox", at: 1_900_000_000 - 3600, state: .published, row: "PUBLISHED", link: Self.inbox),
            slideshow("posted", at: 1_900_003_600, state: .published, row: "PUBLISHED", link: "https://www.tiktok.com/@sloane/video/1"),
            slideshow("nextWeek", at: 1_900_000_000 + 7 * day),
            slideshow("undated", at: 0, state: .draft, row: "DRAFT"),
        ]
        XCTAssertEqual(SlideCache.upcoming(groups, now: now).map(\.groupId), ["inbox", "tonight", "tomorrow"])
    }
}

/// Posts made without a thumbnail (or whose thumbnail is gone) still show a picture.
final class CoverCacheTests: XCTestCase {
    private var directory: URL!
    private let video = URL(string: "https://cdn.test/reel.mp4")!
    private let thumbnail = URL(string: "https://cdn.test/reel.jpg")!

    /// Counts calls and fails the first few.
    private actor Source {
        private(set) var calls = 0
        private let failures: Int
        private let error: Error

        init(failures: Int = 0, error: Error = URLError(.networkConnectionLost)) {
            self.failures = failures
            self.error = error
        }

        func picture() async throws -> UIImage {
            calls += 1
            if calls <= failures { throw error }
            return UIGraphicsImageRenderer(size: CGSize(width: 9, height: 16)).image { context in
                UIColor.orange.setFill()
                context.fill(CGRect(x: 0, y: 0, width: 9, height: 16))
            }
        }
    }

    override func setUp() {
        directory = FileManager.default.temporaryDirectory.appending(path: "covers-\(UUID().uuidString)", directoryHint: .isDirectory)
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: directory)
    }

    private func makeCache(thumbnails: Source = Source(), frames: Source = Source()) -> CoverCache {
        CoverCache(directory: directory, retryDelay: .zero,
                   download: { _ in try await thumbnails.picture() },
                   frame: { _ in try await frames.picture() })
    }

    func testAPostWithoutAThumbnailPointsAtItsVideo() {
        func group(thumbnail: String?) -> PostGroup {
            PostGroup(groupId: "g", publishDate: 1, content: "",
                      media: [Media(type: "video", url: video.absoluteString, thumbnail: thumbnail, alt: nil)],
                      state: .published, posts: [])
        }
        XCTAssertEqual(group(thumbnail: nil).coverSource, CoverSource(image: nil, video: video))
        XCTAssertEqual(group(thumbnail: thumbnail.absoluteString).coverSource, CoverSource(image: thumbnail, video: video))
    }

    func testTakesTheOpeningFrameOfARealReel() async throws {
        let reel = try XCTUnwrap(Bundle.main.url(forResource: "demo-reel-1", withExtension: "mp4"))
        let loaded = await CoverCache(directory: directory).load(CoverSource(image: nil, video: reel))
        let cover = try XCTUnwrap(loaded)
        XCTAssertGreaterThan(cover.size.height, cover.size.width, "upright")
        XCTAssertLessThanOrEqual(cover.size.height, CGFloat(CoverCache.maxPixels))
    }

    func testAThumbnailWinsOverTheVideo() async {
        let thumbnails = Source(), frames = Source()
        let cover = await makeCache(thumbnails: thumbnails, frames: frames).load(CoverSource(image: thumbnail, video: video))
        XCTAssertNotNil(cover)
        let calls = await (thumbnails.calls, frames.calls)
        XCTAssertEqual(calls.0, 1)
        XCTAssertEqual(calls.1, 0)
    }

    func testRetriesADroppedConnection() async {
        let thumbnails = Source(failures: 2), frames = Source()
        let cover = await makeCache(thumbnails: thumbnails, frames: frames).load(CoverSource(image: thumbnail, video: video))
        XCTAssertNotNil(cover)
        let calls = await (thumbnails.calls, frames.calls)
        XCTAssertEqual(calls.0, 3)
        XCTAssertEqual(calls.1, 0)
    }

    func testAMissingThumbnailFallsBackToTheVideoAtOnce() async {
        let thumbnails = Source(failures: .max, error: CoverCache.Unusable()), frames = Source()
        let cover = await makeCache(thumbnails: thumbnails, frames: frames).load(CoverSource(image: thumbnail, video: video))
        XCTAssertNotNil(cover)
        let calls = await (thumbnails.calls, frames.calls)
        XCTAssertEqual(calls.0, 1)
        XCTAssertEqual(calls.1, 1)
    }

    func testRowsOfTheSameVideoShareOneLoad() async {
        let frames = Source()
        let cache = makeCache(frames: frames)
        let source = CoverSource(image: nil, video: video)
        XCTAssertNil(cache.inMemory(source))
        async let first = cache.load(source)
        async let second = cache.load(source)
        async let third = cache.load(source)
        let covers = await [first, second, third]
        XCTAssertEqual(covers.compactMap { $0 }.count, 3)
        let calls = await frames.calls
        XCTAssertEqual(calls, 1)
        XCTAssertNotNil(cache.inMemory(source), "the next row has it straight away")
    }

    func testManyCoversAllLoad() async {
        let cache = makeCache()
        let loaded = await withTaskGroup(of: Bool.self) { tasks in
            for index in 0..<40 {
                let source = CoverSource(image: nil, video: URL(string: "https://cdn.test/\(index).mp4")!)
                tasks.addTask { await cache.load(source) != nil }
            }
            return await tasks.reduce(0) { $0 + ($1 ? 1 : 0) }
        }
        XCTAssertEqual(loaded, 40)
    }

    func testCoversSurviveARelaunch() async {
        let source = CoverSource(image: nil, video: video)
        _ = await makeCache().load(source)
        let offline = Source(failures: .max)
        let cover = await makeCache(frames: offline).load(source)
        XCTAssertNotNil(cover)
        let calls = await offline.calls
        XCTAssertEqual(calls, 0)
    }

    // MARK: Small covers

    private let hostedVideo = URL(string: "https://media.slashloop.dev/w/reel.mp4")!
    private let hostedThumbnail = URL(string: "https://media.slashloop.dev/w/reel.jpg")!

    /// Remembers what was asked for, and answers or refuses.
    private actor Server {
        private(set) var asked: [URL] = []
        private let refuse: @Sendable (URL) -> Bool
        private let wait: Duration

        init(wait: Duration = .zero, refuse: @escaping @Sendable (URL) -> Bool = { _ in false }) {
            self.refuse = refuse
            self.wait = wait
        }

        func picture(_ url: URL) async throws -> UIImage {
            asked.append(url)
            try await Task.sleep(for: wait)
            if refuse(url) { throw CoverCache.Unusable() }
            return UIGraphicsImageRenderer(size: CGSize(width: 9, height: 16)).image { $0.fill(CGRect(x: 0, y: 0, width: 9, height: 16)) }
        }
    }

    /// A head start that lasts until the test ends it, however slow the machine is.
    private actor HeadStart {
        private var isOver = false
        private var waiting: [CheckedContinuation<Void, Never>] = []

        func wait() async {
            if !isOver { await withCheckedContinuation { waiting.append($0) } }
        }

        func end() {
            isOver = true
            waiting.forEach { $0.resume() }
            waiting = []
        }
    }

    private func makeCache(_ server: Server, frames: Server, headStart: Duration = .seconds(30)) -> CoverCache {
        makeCache(server, frames: frames) { try? await Task.sleep(for: headStart) }
    }

    private func makeCache(_ server: Server, frames: Server, headStart: @escaping @Sendable () async -> Void) -> CoverCache {
        CoverCache(directory: directory, retryDelay: .zero, headStart: headStart,
                   download: { try await server.picture($0) }, frame: { try await frames.picture($0) })
    }

    func testCloudflareShrinksOnlySlashloopsOwnMedia() {
        XCTAssertEqual(CoverSource(image: hostedThumbnail, video: hostedVideo).small?.absoluteString,
                       "https://media.slashloop.dev/cdn-cgi/image/width=360,quality=75,format=jpeg,fit=scale-down/https://media.slashloop.dev/w/reel.jpg")
        XCTAssertEqual(CoverSource(image: nil, video: hostedVideo).small?.absoluteString,
                       "https://media.slashloop.dev/cdn-cgi/media/mode=frame,time=0s,width=360,format=jpg/https://media.slashloop.dev/w/reel.mp4")
        XCTAssertNil(CoverSource(image: thumbnail, video: video).small, "kept elsewhere")
        XCTAssertNil(CoverSource(image: nil, video: URL(fileURLWithPath: "/demo.mp4")).small, "a demo reel")
        XCTAssertNil(CoverSource(image: nil, video: nil).small)
    }

    func testTheSmallCoverIsEnough() async {
        for source in [CoverSource(image: hostedThumbnail, video: hostedVideo), CoverSource(image: nil, video: hostedVideo)] {
            let server = Server(), frames = Server(), headStart = HeadStart()
            let cache = makeCache(server, frames: frames) { await headStart.wait() }
            let cover = await cache.load(source)
            XCTAssertNotNil(cover)
            XCTAssertNotNil(cache.inMemory(source))
            // The cover is here before the head start ends: time for a needless read to show up.
            await headStart.end()
            try? await Task.sleep(for: .milliseconds(500))
            let asked = await (server.asked, frames.asked)
            XCTAssertEqual(asked.0, [source.small!])
            XCTAssertEqual(asked.1, [], "nothing more after the head start")
        }
    }

    func testWithoutCloudflareTheThumbnailItselfIsUsed() async {
        let source = CoverSource(image: hostedThumbnail, video: hostedVideo)
        let server = Server { $0.path().hasPrefix("/cdn-cgi/") }, frames = Server()
        let cover = await makeCache(server, frames: frames).load(source)
        XCTAssertNotNil(cover)
        let asked = await (server.asked, frames.asked)
        XCTAssertEqual(asked.0, [source.small!, hostedThumbnail])
        XCTAssertEqual(asked.1, [])
    }

    func testTheVideoWinsWhileCloudflareIsStillMakingTheCover() async {
        let source = CoverSource(image: nil, video: hostedVideo)
        let server = Server(wait: .seconds(60)), frames = Server()
        let start = ContinuousClock.now
        let cover = await makeCache(server, frames: frames, headStart: .milliseconds(50)).load(source)
        XCTAssertNotNil(cover)
        XCTAssertLessThan(ContinuousClock.now - start, .seconds(20), "doesn't wait for the slower one")
        let asked = await frames.asked
        XCTAssertEqual(asked, [hostedVideo])
    }

    func testNoCoverAnywhereGivesUp() async {
        let server = Server { _ in true }, frames = Server { _ in true }
        let cover = await makeCache(server, frames: frames, headStart: .zero).load(CoverSource(image: nil, video: hostedVideo))
        XCTAssertNil(cover)
    }

    func testACoverSavedByAnEarlierVersionIsKept() async {
        let source = CoverSource(image: nil, video: hostedVideo)
        _ = await makeCache(Server { _ in true }, frames: Server(), headStart: .zero).load(source)
        let server = Server(), frames = Server()
        let cache = makeCache(server, frames: frames)
        await cache.prefetch([source])
        let cover = await cache.load(source)
        XCTAssertNotNil(cover)
        let asked = await (server.asked, frames.asked)
        XCTAssertEqual(asked.0, [])
        XCTAssertEqual(asked.1, [])
    }

    func testAThumbnailAddedLaterReplacesTheVideosFrame() async {
        let server = Server(), frames = Server()
        let cache = makeCache(server, frames: frames)
        _ = await cache.load(CoverSource(image: nil, video: hostedVideo))
        let updated = CoverSource(image: hostedThumbnail, video: hostedVideo)
        _ = await cache.load(updated)
        let asked = await server.asked
        XCTAssertEqual(asked.last, updated.small)
    }

    func testPrefetchGetsSmallCoversOnly() async {
        let sources = (0..<30).map { CoverSource(image: nil, video: URL(string: "https://media.slashloop.dev/w/\($0).mp4")!) }
        let server = Server(), frames = Server()
        let cache = makeCache(server, frames: frames)
        await cache.prefetch(sources + [CoverSource(image: nil, video: video)])
        XCTAssertTrue(sources.allSatisfy { cache.inMemory($0) != nil })
        await cache.prefetch(sources)
        let asked = await (server.asked, frames.asked)
        XCTAssertEqual(Set(asked.0), Set(sources.compactMap(\.small)))
        XCTAssertEqual(asked.0.count, 30, "each once")
        XCTAssertEqual(asked.1, [])
    }

    @MainActor
    func testCoversAheadStartNearTheDay() {
        func reel(_ id: String, at date: TimeInterval, video: String? = nil) -> PostGroup {
            PostGroup(groupId: id, publishDate: date, content: "", state: .queued, posts: [], video: video ?? id)
        }
        let day = Date(timeIntervalSince1970: 1_900_000_000)
        let groups = [reel("far", at: 1_900_900_000), reel("before", at: 1_899_990_000), reel("today", at: 1_900_003_600),
                      reel("undated", at: 0), reel("again", at: 1_900_950_000, video: "today")]
        let names = QueueModel.coversAhead(of: groups, around: day).map { $0.video?.deletingPathExtension().lastPathComponent }
        XCTAssertEqual(names, ["undated", "today", "before", "far"])
        XCTAssertEqual(QueueModel.coversAhead(of: groups, around: day, limit: 2).count, 2)
    }
}

private extension PostGroup {
    init(groupId: String, publishDate: TimeInterval, content: String, state: State, posts: [Post], video: String) {
        self.init(groupId: groupId, publishDate: publishDate, content: content,
                  media: [Media(type: "video", url: "https://media.slashloop.dev/w/\(video).mp4", thumbnail: nil, alt: nil)],
                  state: state, posts: posts)
    }
}
