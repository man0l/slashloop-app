import AVFoundation
import ImageIO
import UIKit

/// Where a reel's picture comes from: the thumbnail saved with the post, else
/// its video. slashloop keeps a thumbnail only when the post was made with one.
struct CoverSource: Hashable {
    let image: URL?
    let video: URL?
}

/// Reel covers, kept in memory and in Caches. A post without a thumbnail, or
/// with one that's gone, gets the opening frame of its video.
actor CoverCache {
    static let shared = CoverCache()

    typealias Maker = @Sendable (URL) async throws -> UIImage

    /// The file isn't there or isn't a picture: asking again won't help.
    struct Unusable: Error {}

    /// Longest side in pixels: sharp in the list, fine behind a loading video.
    static let maxPixels = 960
    private static let attempts = 3

    /// NSCache does its own locking.
    private nonisolated(unsafe) let memory: NSCache<NSURL, UIImage>
    private let directory: URL
    private let retryDelay: Duration
    private let download: Maker
    private let frame: Maker
    private var running: [URL: Task<UIImage?, Never>] = [:]
    private var freeSlots = 4
    private var waiting: [CheckedContinuation<Void, Never>] = []

    init(directory: URL = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appending(path: "covers", directoryHint: .isDirectory),
         retryDelay: Duration = .seconds(1),
         download: @escaping Maker = CoverCache.download,
         frame: @escaping Maker = CoverCache.openingFrame) {
        let memory = NSCache<NSURL, UIImage>()
        memory.totalCostLimit = 64 * 1024 * 1024
        self.memory = memory
        self.directory = directory
        self.retryDelay = retryDelay
        self.download = download
        self.frame = frame
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    /// The cover if it's already in memory, so a row that scrolls back doesn't blink.
    nonisolated func inMemory(_ source: CoverSource) -> UIImage? {
        for case let url? in [source.image, source.video] {
            if let image = memory.object(forKey: url as NSURL) { return image }
        }
        return nil
    }

    func load(_ source: CoverSource) async -> UIImage? {
        if let url = source.image, let image = await picture(url, make: download) { return image }
        if let url = source.video, let image = await picture(url, make: frame) { return image }
        return nil
    }

    /// Drop covers older than a month so Caches doesn't grow forever.
    nonisolated func prune() {
        VideoCache.prune(directory, olderThan: 30 * 86_400)
    }

    // MARK: Loading

    /// One load per URL, however many rows show it (a reel posted to three
    /// platforms is three rows of the same video).
    private func picture(_ url: URL, make: @escaping Maker) async -> UIImage? {
        if let image = memory.object(forKey: url as NSURL) { return image }
        if let task = running[url] { return await task.value }
        let task = Task { await produce(url, make: make) }
        running[url] = task
        let image = await task.value
        if let image {
            let pixels = image.size.width * image.scale * image.size.height * image.scale
            memory.setObject(image, forKey: url as NSURL, cost: Int(pixels) * 4)
        }
        running[url] = nil
        return image
    }

    private func produce(_ url: URL, make: Maker) async -> UIImage? {
        let file = directory.appending(path: "\(VideoCache.digest(url)).jpg")
        if let saved = try? await Self.read(file) { return saved }
        for attempt in 0..<Self.attempts {
            if attempt > 0 { try? await Task.sleep(for: retryDelay * attempt) }
            await takeSlot()
            let result: Result<UIImage, Error>
            do { result = .success(try await make(url)) } catch { result = .failure(error) }
            freeSlot()
            switch result {
            case .success(let image):
                // Bundled demo files are already on the phone.
                if !url.isFileURL { await Self.write(image, to: file) }
                return image
            case .failure(let error):
                if error is Unusable { return nil }
            }
        }
        return nil
    }

    /// A few loads at a time. The newest request goes first: after a fast
    /// scroll those are the rows on screen.
    private func takeSlot() async {
        if freeSlots > 0 {
            freeSlots -= 1
        } else {
            await withCheckedContinuation { waiting.append($0) }
        }
    }

    private func freeSlot() {
        if let next = waiting.popLast() { next.resume() } else { freeSlots += 1 }
    }

    // MARK: Pictures

    @Sendable static func download(_ url: URL) async throws -> UIImage {
        // Bundled with the app, or a slide that's already on the phone.
        if let file = VideoCache.cached(url) { return try await read(file) }
        let (data, response) = try await URLSession.shared.data(from: url)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<300).contains(status) else {
            let gone = (400..<500).contains(status) && ![408, 425, 429].contains(status)
            throw gone ? Unusable() : URLError(.badServerResponse)
        }
        return try decode(CGImageSourceCreateWithData(data as CFData, nil))
    }

    /// The opening frame: the quickest to fetch (it's the first keyframe), and
    /// what the player shows first, so the cover turns into the video unnoticed.
    @Sendable static func openingFrame(of video: URL) async throws -> UIImage {
        let generator = AVAssetImageGenerator(asset: AVURLAsset(url: VideoCache.cached(video) ?? video))
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: maxPixels, height: maxPixels)
        return UIImage(cgImage: try await generator.image(at: .zero).image)
    }

    private static func read(_ file: URL) async throws -> UIImage {
        try decode(CGImageSourceCreateWithURL(file as CFURL, nil))
    }

    private static func write(_ image: UIImage, to file: URL) async {
        try? image.jpegData(compressionQuality: 0.8)?.write(to: file, options: .atomic)
    }

    /// Decoded here, off the main thread, and no bigger than `maxPixels`.
    private static func decode(_ source: CGImageSource?) throws -> UIImage {
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixels,
        ]
        guard let source, let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { throw Unusable() }
        return UIImage(cgImage: image)
    }
}
