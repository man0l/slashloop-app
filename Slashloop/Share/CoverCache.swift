import AVFoundation
import ImageIO
import UIKit

/// Where a reel's picture comes from: the thumbnail saved with the post, else
/// its video. slashloop keeps a thumbnail only when the post was made with one.
struct CoverSource: Hashable {
    let image: URL?
    let video: URL?

    /// The same cover shrunk by Cloudflare: 10–30 KB in one request, instead of a
    /// full-size picture or a piece of the video. nil for media kept elsewhere.
    var small: URL? {
        if let image { return Self.shrunk(image, by: "image/width=360,quality=75,format=jpeg,fit=scale-down") }
        if let video { return Self.shrunk(video, by: "media/mode=frame,time=0s,width=360,format=jpg") }
        return nil
    }

    /// Where slashloop keeps media. The slashloop.dev zone shrinks files from
    /// these hosts only (Cloudflare > Images > Transformations > Sources).
    private static let hosts: Set<String> = [
        "media.slashloop.dev",
        "pub-e4ccce480e2345cdb187680757ad6acf.r2.dev",
        "reel-remotion.manol-trendafilov.workers.dev",
    ]

    private static func shrunk(_ url: URL, by options: String) -> URL? {
        guard url.scheme == "https", let host = url.host(), hosts.contains(host), url.query() == nil else { return nil }
        return URL(string: "https://media.slashloop.dev/cdn-cgi/\(options)/\(url.absoluteString)")
    }
}

/// Reel covers, kept in memory and in Caches: the small one from Cloudflare,
/// else the thumbnail itself. A post without a thumbnail, or with one that's
/// gone, gets the opening frame of its video.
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
    /// Returns once a small cover has had its head start on the video.
    private let headStart: @Sendable () async -> Void
    private let download: Maker
    private let frame: Maker
    private var running: [URL: Task<UIImage?, Never>] = [:]
    private var freeSlots = 6
    private var waiting: [CheckedContinuation<Void, Never>] = []

    init(directory: URL = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appending(path: "covers", directoryHint: .isDirectory),
         retryDelay: Duration = .seconds(1),
         headStart: @escaping @Sendable () async -> Void = { try? await Task.sleep(for: .milliseconds(400)) },
         download: @escaping Maker = CoverCache.download,
         frame: @escaping Maker = CoverCache.openingFrame) {
        let memory = NSCache<NSURL, UIImage>()
        memory.totalCostLimit = 64 * 1024 * 1024
        self.memory = memory
        self.directory = directory
        self.retryDelay = retryDelay
        self.headStart = headStart
        self.download = download
        self.frame = frame
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    /// The cover if it's already in memory, so a row that scrolls back doesn't blink.
    nonisolated func inMemory(_ source: CoverSource) -> UIImage? {
        for case let url? in [source.small, source.image, source.video] {
            if let image = memory.object(forKey: url as NSURL) { return image }
        }
        return nil
    }

    func load(_ source: CoverSource) async -> UIImage? {
        if let image = await saved(source) { return image }
        guard let small = source.small else { return await original(source) }
        guard source.image == nil else {
            if let image = await picture(small, isSmall: true, make: download) { return image }
            return await original(source)
        }

        // The first time anyone asks, Cloudflare takes about two seconds to get a
        // cover out of a video. Reading the video itself is quicker then, so after
        // a head start do that too: whichever comes first is shown.
        let (covers, found) = AsyncStream.makeStream(of: UIImage?.self)
        Task { found.yield(await picture(small, isSmall: true, make: download)) }
        Task {
            await headStart()
            if let image = inMemory(source) { found.yield(image) } else { found.yield(await original(source)) }
        }
        var tries = 2
        for await cover in covers {
            tries -= 1
            if cover != nil || tries == 0 { return cover }
        }
        return nil
    }

    /// Gets the small covers of reels that aren't on screen yet, in order.
    func prefetch(_ sources: [CoverSource]) async {
        var waiting = sources.makeIterator()
        await withTaskGroup(of: Void.self) { tasks in
            for _ in 0..<6 {
                guard let source = waiting.next() else { break }
                tasks.addTask { await self.warm(source) }
            }
            while await tasks.next() != nil {
                guard !Task.isCancelled, let source = waiting.next() else { continue }
                tasks.addTask { await self.warm(source) }
            }
        }
    }

    /// Drop covers older than a month so Caches doesn't grow forever.
    nonisolated func prune() {
        VideoCache.prune(directory, olderThan: 30 * 86_400)
    }

    // MARK: Loading

    private func warm(_ source: CoverSource) async {
        guard let small = source.small, !Task.isCancelled else { return }
        let isSaved = Self.keys(source).contains {
            memory.object(forKey: $0 as NSURL) != nil || FileManager.default.fileExists(atPath: file($0).path())
        }
        if !isSaved { _ = await picture(small, isSmall: true, make: download) }
    }

    /// The thumbnail itself, else the video's opening frame.
    private func original(_ source: CoverSource) async -> UIImage? {
        if let url = source.image, let image = await picture(url, make: download) { return image }
        if let url = source.video, let image = await picture(url, make: frame) { return image }
        return nil
    }

    /// A cover that's already on the phone, whichever size.
    private func saved(_ source: CoverSource) async -> UIImage? {
        for url in Self.keys(source) {
            if let image = memory.object(forKey: url as NSURL) { return image }
            if let image = try? await Self.read(file(url)) {
                remember(image, for: url)
                return image
            }
        }
        return nil
    }

    /// What a finished cover is saved under. A video's frame only counts for a
    /// post without a thumbnail, so one added later shows up.
    private static func keys(_ source: CoverSource) -> [URL] {
        [source.small, source.image ?? source.video].compactMap { $0 }
    }

    private func file(_ url: URL) -> URL {
        directory.appending(path: "\(VideoCache.digest(url)).jpg")
    }

    private func remember(_ image: UIImage, for url: URL) {
        let pixels = image.size.width * image.scale * image.size.height * image.scale
        memory.setObject(image, forKey: url as NSURL, cost: Int(pixels) * 4)
    }

    /// One load per URL, however many rows show it (a reel posted to three
    /// platforms is three rows of the same video). A small cover gets one try, as
    /// the original stands in for it, and it's too light to queue for a slot.
    private func picture(_ url: URL, isSmall: Bool = false, make: @escaping Maker) async -> UIImage? {
        if let image = memory.object(forKey: url as NSURL) { return image }
        if let task = running[url] { return await task.value }
        let task = Task { await produce(url, isSmall: isSmall, make: make) }
        running[url] = task
        let image = await task.value
        if let image { remember(image, for: url) }
        running[url] = nil
        return image
    }

    private func produce(_ url: URL, isSmall: Bool, make: Maker) async -> UIImage? {
        let file = self.file(url)
        if let saved = try? await Self.read(file) { return saved }
        for attempt in 0..<(isSmall ? 1 : Self.attempts) {
            if attempt > 0 { try? await Task.sleep(for: retryDelay * attempt) }
            if !isSmall { await takeSlot() }
            let result: Result<UIImage, Error>
            do { result = .success(try await make(url)) } catch { result = .failure(error) }
            if !isSmall { freeSlot() }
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

    /// A few originals at a time. The newest request goes first: after a fast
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
        if url.isFileURL { return try await read(url) }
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
