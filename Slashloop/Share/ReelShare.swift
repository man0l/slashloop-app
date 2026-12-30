import AVFoundation
import Observation
import Photos
import SwiftUI
import UIKit
import UniformTypeIdentifiers

enum ShareError: LocalizedError {
    case noVideo
    case download(Int)
    /// Which slide of a slideshow, counted from 1.
    case slide(Int, Int)
    case photosDenied
    case notInstalled(Platform)

    var errorDescription: String? {
        switch self {
        case .noVideo: return "This post has no video or slides."
        case .download(let status): return "Couldn't download the video (\(status)). Pull to refresh and try again."
        case .slide(let number, let status): return "Couldn't download slide \(number) (\(status)). Pull to refresh and try again."
        case .notInstalled(let platform): return "\(platform.name) isn't on this iPhone. Open it on the phone that's signed in to the account."
        case .photosDenied: return "Slashloop can't save to Photos. Allow it in Settings › Privacy › Photos."
        }
    }
}

/// One tap: save the video to Photos, put the caption on the clipboard and
/// hand the reel to the platform's app, so trending audio can still be added
/// before posting. Instagram opens its Reels editor with the video loaded,
/// YouTube takes it from the share sheet into its Shorts upload, and TikTok
/// opens with the reel as the newest video in Upload. None of them let an
/// app fill in the caption; you long-press the caption box and tap Paste.
///
/// A slideshow goes the same way with all its slides, saved so that they're
/// the first photos in TikTok's Upload, in order. One slashloop already sent to
/// the TikTok inbox needs none of that: its slides are in the draft there.
@MainActor
@Observable
final class ReelShare {
    enum Step: Int, CaseIterable, Identifiable {
        case download, save, caption, open
        var id: Int { rawValue }

        func title(_ platform: Platform, slides: Int = 0) -> String {
            switch self {
            case .download: return slides == 0 ? "Downloading video" : slides == 1 ? "Downloading the slide" : "Downloading \(slides) slides"
            case .save: return "Saving to Photos"
            case .caption: return "Copying caption"
            case .open: return "Opening \(platform.name)"
            }
        }
    }

    /// Where the video ended up.
    enum Handoff: Equatable {
        /// Instagram's Reels editor, video loaded (Share to Reels).
        case reelsEditor
        /// Instagram opened on the saved video (longer than Reels sharing allows).
        case instagramLibrary
        /// The app opened on its home screen; the reel is the newest video in Photos.
        case app(Platform)
        /// The share sheet with the video, to pick the platform's app in it (YouTube).
        case shareSheet(URL, Platform)
        /// The app opened on its home screen; the slides are the newest photos, the first one first.
        case slides(Platform, Int)
        /// TikTok opened; slashloop's draft with the slides waits in its inbox.
        case tiktokInbox
        /// The app isn't installed: the share sheet, with the video or slides already in Photos.
        case notInstalled([URL], Platform)

        var files: [URL] {
            switch self {
            case .shareSheet(let url, _): return [url]
            case .notInstalled(let urls, _): return urls
            default: return []
            }
        }
    }

    private(set) var platform: Platform = .instagram
    /// The steps this handoff takes: opening the TikTok inbox needs no download.
    private(set) var steps = Step.allCases
    /// How many slides are going out; 0 for a reel.
    private(set) var slideCount = 0
    private(set) var current: Step?
    private(set) var finished: Set<Step> = []
    private(set) var downloadProgress: Double = 0
    private(set) var handoff: Handoff?
    /// Bumps on every handoff, so a repeat of the same one is still seen.
    private(set) var handoffCount = 0
    var errorMessage: String?

    var isRunning: Bool { current != nil }

    /// Reels sharing takes 3–60 s clips (Meta's Share to Reels limits).
    static let reelsDuration: ClosedRange<Double> = 2.5...60.5
    private static let savedKey = "savedToPhotos"
    /// UserDefaults key: the post whose files are the newest ones saved.
    private static let lastSavedKey = "lastSavedToPhotos"

    func reset() {
        steps = Step.allCases
        slideCount = 0
        current = nil
        finished = []
        downloadProgress = 0
        handoff = nil
        errorMessage = nil
    }

    func post(_ group: PostGroup, to platform: Platform) async {
        reset()
        self.platform = platform
        slideCount = group.slides.count
        do {
            let files = try await step(.download) { try await self.download(group) }
            let assetID = try await step(.save) { try await self.saveToPhotos(files, of: group) }
            await step(.caption) { Self.copyCaption(group.content, ephemeral: false) }
            let handedOff = try await step(.open) { () async throws -> Handoff in
                if group.isSlideshow {
                    return await Self.openApp(platform) ? .slides(platform, files.count) : .notInstalled(files, platform)
                }
                let file = files[0]
                switch platform {
                case .instagram: return try await self.openInstagram(file: file, caption: group.content, assetID: assetID)
                case .youtube: return Self.isInstalled(.youtube) ? .shareSheet(file, .youtube) : .notInstalled(files, .youtube)
                case .tiktok: return await Self.openApp(.tiktok) ? .app(.tiktok) : .notInstalled(files, .tiktok)
                }
            }
            handOff(handedOff)
        } catch {
            errorMessage = error.localizedDescription
        }
        current = nil
    }

    /// A slideshow slashloop already sent to TikTok: the slides are in the draft
    /// in its inbox, so there's nothing to save. The caption is copied as a spare.
    func openTikTokInbox(_ group: PostGroup) async {
        reset()
        platform = .tiktok
        steps = [.caption, .open]
        await step(.caption) { Self.copyCaption(group.content) }
        do {
            try await step(.open) {
                guard await Self.openApp(.tiktok) else { throw ShareError.notInstalled(.tiktok) }
            }
            handOff(.tiktokInbox)
        } catch {
            errorMessage = error.localizedDescription
        }
        current = nil
    }

    /// Just the Photos part (the "Save video" button).
    func saveOnly(_ group: PostGroup) async {
        reset()
        steps = [.download, .save]
        slideCount = group.slides.count
        do {
            let files = try await step(.download) { try await self.download(group) }
            _ = try await step(.save) { try await self.saveToPhotos(files, of: group, force: true) }
        } catch {
            errorMessage = error.localizedDescription
        }
        current = nil
    }

    /// The app on its home screen instead (e.g. YouTube isn't in the share sheet).
    func openInstead(_ platform: Platform, caption: String) async {
        Self.copyCaption(caption)
        if await Self.openApp(platform) { handOff(.app(platform)) }
    }

    /// Plain caption on the clipboard (no expiry), e.g. back from Instagram.
    static func copyCaption(_ caption: String, ephemeral: Bool = false) {
        if ephemeral {
            UIPasteboard.general.setItems([[UTType.utf8PlainText.identifier: caption]], options: [.localOnly: true, .expirationDate: Date().addingTimeInterval(900)])
        } else {
            UIPasteboard.general.string = caption
        }
    }

    /// The post's video, or its slides in order, as files on the phone.
    static func files(for group: PostGroup, progress: @escaping @Sendable (Double) -> Void = { _ in }) async throws -> [URL] {
        if let video = group.video.flatMap({ URL(string: $0.url) }) {
            return [try await VideoCache.fetch(video, progress: progress)]
        }
        guard !group.slides.isEmpty else { throw ShareError.noVideo }
        return try await SlideCache.shared.files(group.slides, progress: progress)
    }

    /// When each slide counts as taken, a second apart with the first slide
    /// newest: photo pickers list the newest first, so they read 1, 2, 3.
    static func slideDates(_ count: Int, now: Date = Date()) -> [Date] {
        (0..<count).map { now - TimeInterval($0) }
    }

    // MARK: Steps

    private func download(_ group: PostGroup) async throws -> [URL] {
        try await Self.files(for: group) { value in
            Task { @MainActor [weak self] in self?.downloadProgress = value }
        }
    }

    private func step<T>(_ step: Step, _ work: () async throws -> T) async rethrows -> T {
        withAnimation(.snappy) { current = step }
        let result = try await work()
        withAnimation(.snappy) { _ = finished.insert(step) }
        return result
    }

    /// Whether what a post saved earlier still does. A reel is one video to find;
    /// slides are picked as "the first ones", so only if nothing was saved since.
    static func canReuse(isSlideshow: Bool, groupId: String, lastSaved: String?) -> Bool {
        !isSlideshow || groupId == lastSaved
    }

    /// Saves once per post (re-tapping doesn't pile up duplicates in Photos).
    private func saveToPhotos(_ files: [URL], of group: PostGroup, force: Bool = false) async throws -> String? {
        let groupId = group.groupId
        let isVideo = group.video != nil
        // Last slide first, so the first one is also the last added.
        let slides = Array(zip(files, Self.slideDates(files.count)).reversed())
        var saved = UserDefaults.standard.dictionary(forKey: Self.savedKey) as? [String: String] ?? [:]
        let canReuse = Self.canReuse(isSlideshow: !isVideo, groupId: groupId, lastSaved: UserDefaults.standard.string(forKey: Self.lastSavedKey))
        if !force, canReuse, let existing = saved[groupId] { return existing }

        let status = await PHPhotoLibrary.requestAuthorization(for: .addOnly)
        guard status == .authorized || status == .limited else { throw ShareError.photosDenied }

        final class Box: @unchecked Sendable { var id: String? }
        let box = Box()
        try await PHPhotoLibrary.shared().performChanges {
            if isVideo {
                let request = PHAssetCreationRequest.creationRequestForAssetFromVideo(atFileURL: files[0])
                box.id = request?.placeholderForCreatedAsset?.localIdentifier
                return
            }
            for (file, date) in slides {
                let request = PHAssetCreationRequest.creationRequestForAssetFromImage(atFileURL: file)
                request?.creationDate = date
                box.id = request?.placeholderForCreatedAsset?.localIdentifier
            }
        }
        if let id = box.id {
            saved[groupId] = id
            UserDefaults.standard.set(saved, forKey: Self.savedKey)
            UserDefaults.standard.set(groupId, forKey: Self.lastSavedKey)
        }
        return box.id
    }

    private func handOff(_ value: Handoff) {
        handoff = value
        handoffCount += 1
    }

    private static func isInstalled(_ platform: Platform) -> Bool {
        platform.appURLs.contains { UIApplication.shared.canOpenURL($0) }
    }

    private static func openApp(_ platform: Platform) async -> Bool {
        for url in platform.appURLs where UIApplication.shared.canOpenURL(url) {
            if await UIApplication.shared.open(url) { return true }
        }
        return false
    }

    private func openInstagram(file: URL, caption: String, assetID: String?) async throws -> Handoff {
        let duration = (try? await AVURLAsset(url: file).load(.duration).seconds) ?? 0
        let app = UIApplication.shared

        if let reels = URL(string: "instagram-reels://share"), app.canOpenURL(reels), Self.reelsDuration.contains(duration) {
            let video = try Data(contentsOf: file, options: .mappedIfSafe)
            // Instagram reads the video + app id; the same item carries the
            // caption as text so a long-press Paste in the caption box works.
            UIPasteboard.general.setItems(
                [[
                    "com.instagram.sharedSticker.backgroundVideo": video,
                    "com.instagram.sharedSticker.appID": AppConfig.facebookAppID,
                    UTType.utf8PlainText.identifier: caption,
                ]],
                // Local only: never sync a 50 MB video over Universal Clipboard.
                // 15 min leaves time to pick audio before pasting the caption.
                options: [.localOnly: true, .expirationDate: Date().addingTimeInterval(900)]
            )
            if await app.open(reels) { return .reelsEditor }
        }

        Self.copyCaption(caption)
        if let assetID,
           let library = URL(string: "instagram://library?LocalIdentifier=\(assetID.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? assetID)"),
           app.canOpenURL(library),
           await app.open(library) {
            return .instagramLibrary
        }
        return .notInstalled([file], .instagram)
    }
}
