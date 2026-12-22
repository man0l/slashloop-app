import AVFoundation
import Observation
import Photos
import SwiftUI
import UIKit
import UniformTypeIdentifiers

enum ShareError: LocalizedError {
    case noVideo
    case download(Int)
    case photosDenied

    var errorDescription: String? {
        switch self {
        case .noVideo: return "This post has no video."
        case .download(let status): return "Couldn't download the video (\(status)). Pull to refresh and try again."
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
@MainActor
@Observable
final class ReelShare {
    enum Step: Int, CaseIterable, Identifiable {
        case download, save, caption, open
        var id: Int { rawValue }

        func title(_ platform: Platform) -> String {
            switch self {
            case .download: return "Downloading video"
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
        /// The app isn't installed: the share sheet, with the video already in Photos.
        case notInstalled(URL, Platform)

        var file: URL? {
            switch self {
            case .shareSheet(let url, _), .notInstalled(let url, _): return url
            default: return nil
            }
        }
    }

    private(set) var platform: Platform = .instagram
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

    func reset() {
        current = nil
        finished = []
        downloadProgress = 0
        handoff = nil
        errorMessage = nil
    }

    func post(_ group: PostGroup, to platform: Platform) async {
        reset()
        self.platform = platform
        do {
            guard let remote = group.video.flatMap({ URL(string: $0.url) }) else { throw ShareError.noVideo }

            let file = try await step(.download) {
                try await VideoCache.fetch(remote) { value in
                    Task { @MainActor [weak self] in self?.downloadProgress = value }
                }
            }
            let assetID = try await step(.save) { try await self.saveToPhotos(file, groupId: group.groupId) }
            await step(.caption) { Self.copyCaption(group.content, ephemeral: false) }
            let handedOff = try await step(.open) { () async throws -> Handoff in
                switch platform {
                case .instagram: return try await self.openInstagram(file: file, caption: group.content, assetID: assetID)
                case .youtube: return Self.isInstalled(.youtube) ? .shareSheet(file, .youtube) : .notInstalled(file, .youtube)
                case .tiktok: return await Self.openApp(.tiktok) ? .app(.tiktok) : .notInstalled(file, .tiktok)
                }
            }
            handOff(handedOff)
        } catch {
            errorMessage = error.localizedDescription
        }
        current = nil
    }

    /// Just the Photos part (the "Save video" button).
    func saveOnly(_ group: PostGroup) async {
        reset()
        do {
            guard let remote = group.video.flatMap({ URL(string: $0.url) }) else { throw ShareError.noVideo }
            let file = try await step(.download) {
                try await VideoCache.fetch(remote) { value in
                    Task { @MainActor [weak self] in self?.downloadProgress = value }
                }
            }
            _ = try await step(.save) { try await self.saveToPhotos(file, groupId: group.groupId, force: true) }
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

    // MARK: Steps

    private func step<T>(_ step: Step, _ work: () async throws -> T) async rethrows -> T {
        withAnimation(.snappy) { current = step }
        let result = try await work()
        withAnimation(.snappy) { _ = finished.insert(step) }
        return result
    }

    /// Saves once per post (re-tapping doesn't pile up duplicates in Photos).
    private func saveToPhotos(_ file: URL, groupId: String, force: Bool = false) async throws -> String? {
        var saved = UserDefaults.standard.dictionary(forKey: Self.savedKey) as? [String: String] ?? [:]
        if !force, let existing = saved[groupId] { return existing }

        let status = await PHPhotoLibrary.requestAuthorization(for: .addOnly)
        guard status == .authorized || status == .limited else { throw ShareError.photosDenied }

        final class Box: @unchecked Sendable { var id: String? }
        let box = Box()
        try await PHPhotoLibrary.shared().performChanges {
            let request = PHAssetCreationRequest.creationRequestForAssetFromVideo(atFileURL: file)
            box.id = request?.placeholderForCreatedAsset?.localIdentifier
        }
        if let id = box.id {
            saved[groupId] = id
            UserDefaults.standard.set(saved, forKey: Self.savedKey)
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
        return .notInstalled(file, .instagram)
    }
}
