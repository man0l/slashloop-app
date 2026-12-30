import Foundation

/// GET /api/social/posts — `{ groups, drafts }` (slashloop src/social/posting.ts CalendarGroup).
struct CalendarResponse: Decodable {
    let groups: [PostGroup]
    let drafts: [PostGroup]
    /// Whether "Only my accounts" applies to this login and was applied (SLA-2003).
    /// Older servers send none.
    var accountsFilter: AccountsFilter? = nil
    /// Every lane this login can see, however the feed is narrowed. Older servers send none.
    var lanes: [Lane]? = nil

    struct AccountsFilter: Decodable, Equatable {
        /// This login is an invited account, so the feed can be narrowed.
        let available: Bool
        /// The feed holds only the accounts this login connected.
        let applied: Bool
    }
}

/// Accounts slashloop groups together ("lane:calmexam" on each of them).
struct Lane: Codable, Hashable, Identifiable {
    /// nil: the accounts without a lane.
    let lane: String?
    let accounts: [Account]

    struct Account: Codable, Hashable {
        let provider: String
        let profile: String?
        let name: String?
        /// This login connected it.
        var mine: Bool? = nil
    }

    /// Also what the feed request sends: an empty lane is the accounts without one.
    var id: String { lane ?? "" }
    var title: String { lane ?? "No lane" }
    var isMine: Bool { accounts.contains { $0.mine == true } }
    /// The accounts' handles, each once.
    var handles: String {
        var seen = Set<String>()
        return accounts.compactMap { $0.profile ?? $0.name }.filter { seen.insert($0.lowercased()).inserted }.joined(separator: ", ")
    }
}

/// One submission: the same caption + media going to one or more accounts.
struct PostGroup: Decodable, Identifiable, Hashable {
    let groupId: String
    /// Epoch seconds; 0 for an undated draft.
    let publishDate: TimeInterval
    let content: String
    let media: [Media]
    let state: State
    let posts: [Post]

    var id: String { groupId }

    enum State: String, Decodable {
        case queued, processing, published, error, draft, scrubbing
        case postedManually = "posted_manually"
        case unknown

        init(from decoder: Decoder) throws {
            self = State(rawValue: try decoder.singleValueContainer().decode(String.self)) ?? .unknown
        }
    }

    var date: Date? { publishDate > 0 ? Date(timeIntervalSince1970: publishDate) : nil }
    var video: Media? { media.first(where: \.isVideo) }
    /// A slideshow's pictures, in the order they go out; empty for a reel.
    var slides: [URL] { video == nil ? media.compactMap { URL(string: $0.url) } : [] }
    /// Pictures going to TikTok, which posts them as one slideshow.
    var isSlideshow: Bool { !slides.isEmpty && posts.contains { $0.provider == "tiktok" } }
    var cover: URL? { (video?.thumbnail ?? media.first(where: { !$0.isVideo })?.url).flatMap(URL.init(string:)) }
    var coverSource: CoverSource { CoverSource(image: cover, video: video.flatMap { URL(string: $0.url) }) }
    var providers: [String] { Array(Set(posts.map(\.provider))).sorted() }
    var lanes: [String] { Array(Set(posts.compactMap(\.account.lane))).sorted() }

    /// Still waiting to go out — what you'd post by hand. A reel planned as
    /// "post manually" in slashloop waits too until it's marked posted.
    /// So does a slideshow slashloop left in the TikTok inbox.
    var isPending: Bool { [.queued, .error, .draft].contains(state) || needsManualPost || isInTikTokInbox }
    var isDone: Bool { [.published, .postedManually].contains(state) && !needsManualPost && !isInTikTokInbox }

    /// Planned in slashloop to be posted by hand, and some account still waits for it.
    var needsManualPost: Bool { posts.contains(where: \.isManualToPost) }

    /// slashloop calls a TikTok slideshow published once it's delivered, but TikTok
    /// only holds it as a draft, slides loaded, until someone posts it from the inbox.
    var isInTikTokInbox: Bool { isSlideshow && posts.contains(where: \.isTikTokDraft) }

    /// The same slideshow once its inbox draft was posted.
    func postedFromTikTokInbox() -> PostGroup {
        PostGroup(groupId: groupId, publishDate: publishDate, content: content, media: media, state: state, posts: posts.map { post in
            guard post.isTikTokDraft else { return post }
            return Post(id: post.id, provider: post.provider, account: post.account, state: post.state,
                        releaseUrl: nil, error: post.error, needsReconnect: post.needsReconnect)
        })
    }

    /// Rows a manual post would cover: the Instagram ones when there are any.
    var instagramPosts: [Post] { posts.filter { $0.provider == "instagram" } }

    /// Can be swiped between Draft and Scheduled.
    var isDraft: Bool { state == .draft }
    var isScheduled: Bool { state == .queued || state == .error }

    /// The same group moved to `state` (and `date`), for optimistic updates.
    func with(state: State, date: Date? = nil) -> PostGroup {
        let rowState: String? = switch state {
        case .draft: "DRAFT"
        case .queued: "QUEUE"
        case .postedManually: "MANUAL"
        default: nil
        }
        return PostGroup(
            groupId: groupId,
            publishDate: date?.timeIntervalSince1970 ?? publishDate,
            content: content,
            media: media,
            state: state,
            posts: posts.map { post in
                guard let rowState, post.isOpen else { return post }
                // A moved row is no longer a manual one waiting to be posted.
                return Post(id: post.id, provider: post.provider, account: post.account, state: rowState,
                            releaseUrl: post.releaseUrl, error: post.error, needsReconnect: post.needsReconnect)
            }
        )
    }
}

struct Media: Decodable, Hashable {
    let type: String?
    let url: String
    let thumbnail: String?
    let alt: String?

    var isVideo: Bool {
        if let type { return type == "video" }
        return ["mp4", "mov", "m4v", "webm"].contains(URL(string: url)?.pathExtension.lowercased() ?? "")
    }
}

struct Post: Decodable, Hashable, Identifiable {
    let id: String
    let provider: String
    let account: Account
    let state: String
    let releaseUrl: String?
    let error: String?
    let needsReconnect: Bool?
    /// MANUAL rows only: planned to be posted by hand and not posted yet (no
    /// link, never marked posted). Absent from older servers.
    var unposted: Bool? = nil

    struct Account: Decodable, Hashable {
        let id: String
        let name: String?
        let profile: String?
        let picture: String?
        var lane: String? = nil
    }

    var isOpen: Bool { ["QUEUE", "ERROR", "DRAFT", "SCRUB"].contains(state) || isManualToPost }
    var isManualToPost: Bool { state == "MANUAL" && unposted == true }
    /// Delivered to the account's TikTok inbox and not posted yet: slashloop puts
    /// the video's own link here once it finds it on the account.
    var isTikTokDraft: Bool { provider == "tiktok" && state == "PUBLISHED" && releaseUrl == "https://www.tiktok.com/messages" }
    var handle: String { account.profile.map { "@\($0)" } ?? account.name ?? "account" }
    var label: String { "\(Provider.name(provider)) · \(handle)" }
}

enum Provider {
    static func name(_ id: String) -> String {
        switch id {
        case "instagram": return "Instagram"
        case "tiktok": return "TikTok"
        case "youtube": return "YouTube"
        case "threads": return "Threads"
        case "facebook": return "Facebook"
        case "pinterest": return "Pinterest"
        default: return id.capitalized
        }
    }

    static func symbol(_ id: String) -> String {
        switch id {
        case "instagram": return "camera.circle.fill"
        case "tiktok": return "music.note"
        case "youtube": return "play.rectangle.fill"
        case "threads": return "at.circle.fill"
        case "facebook": return "f.circle.fill"
        case "pinterest": return "pin.circle.fill"
        default: return "circle.fill"
        }
    }
}
