import SwiftUI

/// Where a reel can be posted by hand from the phone.
enum Platform: String, CaseIterable, Identifiable {
    case instagram, tiktok, youtube

    var id: String { rawValue }
    var name: String { Provider.name(rawValue) }

    /// Opens the app on its home screen (the reel is already in Photos).
    /// TikTok answers to `tiktok://` and, on older builds, `snssdk1233://`.
    var appURLs: [URL] {
        let schemes: [String] = switch self {
        case .instagram: ["instagram://app"]
        case .tiktok: ["tiktok://", "snssdk1233://"]
        case .youtube: ["youtube://"]
        }
        return schemes.compactMap(URL.init(string:))
    }

    var tint: Color {
        switch self {
        case .instagram: return Color(red: 0.88, green: 0.19, blue: 0.42)
        case .tiktok: return .primary
        case .youtube: return Color(red: 1.0, green: 0.0, blue: 0.0)
        }
    }

    /// What this reel has on the platform: the accounts still waiting for it,
    /// or that it already went out there.
    enum Status: Equatable {
        case notScheduled
        case scheduled([String])
        /// A slideshow delivered to the accounts' TikTok inbox, not posted yet.
        case inInbox([String])
        case posted
    }

    func status(in group: PostGroup) -> Status {
        let rows = group.posts.filter { $0.provider == rawValue }
        if rows.isEmpty { return .notScheduled }
        let open = rows.filter(\.isOpen)
        let drafts = group.isInTikTokInbox ? rows.filter(\.isTikTokDraft) : []
        if open.isEmpty { return drafts.isEmpty ? .posted : .inInbox(drafts.map(\.handle)) }
        return .scheduled(open.map(\.handle))
    }

    /// Where a post can go: a slideshow only to TikTok, and to Instagram when it's planned there too.
    static func choices(for group: PostGroup) -> [Platform] {
        guard group.isSlideshow else { return allCases }
        return allCases.filter { $0 == .tiktok || ($0 == .instagram && group.providers.contains($0.rawValue)) }
    }
}

/// The platform's mark, drawn so it needs no logo assets.
struct PlatformBadge: View {
    let platform: Platform
    var size: CGFloat = 48

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: size * 0.28, style: .continuous)
        ZStack {
            switch platform {
            case .instagram:
                shape.fill(LinearGradient(
                    colors: [Color(red: 1.0, green: 0.78, blue: 0.27), Color(red: 0.98, green: 0.2, blue: 0.38), Color(red: 0.55, green: 0.23, blue: 0.85)],
                    startPoint: .bottomLeading, endPoint: .topTrailing))
                RoundedRectangle(cornerRadius: size * 0.17, style: .continuous)
                    .strokeBorder(.white, lineWidth: size * 0.065)
                    .frame(width: size * 0.56, height: size * 0.56)
                Circle()
                    .strokeBorder(.white, lineWidth: size * 0.065)
                    .frame(width: size * 0.25, height: size * 0.25)
                Circle()
                    .fill(.white)
                    .frame(width: size * 0.07, height: size * 0.07)
                    .offset(x: size * 0.145, y: -size * 0.145)
            case .tiktok:
                shape.fill(Color(white: 0.06))
                shape.strokeBorder(.white.opacity(0.14))
                let note = Image(systemName: "music.note").font(.system(size: size * 0.46, weight: .black))
                note.foregroundStyle(Color(red: 0.15, green: 0.96, blue: 0.94)).offset(x: -size * 0.03, y: -size * 0.02)
                note.foregroundStyle(Color(red: 1.0, green: 0.17, blue: 0.33)).offset(x: size * 0.03, y: size * 0.02)
                note.foregroundStyle(.white)
            case .youtube:
                shape.fill(Color(red: 1.0, green: 0.0, blue: 0.0))
                Image(systemName: "play.fill")
                    .font(.system(size: size * 0.38, weight: .bold))
                    .foregroundStyle(.white)
                    .offset(x: size * 0.02)
            }
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }
}
