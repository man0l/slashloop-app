import Foundation

/// A slideshow's slides at full size, downloaded before you need them so
/// posting it is one tap with no waiting.
actor SlideCache {
    static let shared = SlideCache()

    typealias Fetch = @Sendable (URL) async throws -> URL

    /// How far ahead the queue's slideshows are downloaded.
    static let preloadAhead: TimeInterval = 2 * 86_400

    private let fetch: Fetch
    private var running: [URL: Task<URL, Error>] = [:]

    init(fetch: @escaping Fetch = { try await VideoCache.fetch($0) { _ in } }) {
        self.fetch = fetch
    }

    /// The slides' files in their own order, whatever order they arrive in.
    func files(_ slides: [URL], progress: @escaping @Sendable (Double) -> Void = { _ in }) async throws -> [URL] {
        try await withThrowingTaskGroup(of: (Int, URL).self) { tasks in
            for (index, slide) in slides.enumerated() {
                tasks.addTask {
                    do {
                        return (index, try await self.file(slide))
                    } catch ShareError.download(let status) {
                        throw ShareError.slide(index + 1, status)
                    }
                }
            }
            var files: [Int: URL] = [:]
            for try await (index, file) in tasks {
                files[index] = file
                progress(Double(files.count) / Double(slides.count))
            }
            return slides.indices.compactMap { files[$0] }
        }
    }

    /// Downloads the slideshows coming up, soonest first. One that fails is
    /// tried again when it's opened or posted.
    func preload(_ groups: [PostGroup], now: Date = Date()) async {
        for group in Self.upcoming(groups, now: now) {
            if Task.isCancelled { return }
            _ = try? await files(group.slides)
        }
    }

    static func upcoming(_ groups: [PostGroup], now: Date = Date()) -> [PostGroup] {
        let range = (now - QueueModel.lookBack)...(now + preloadAhead)
        return groups
            .filter { group in group.isSlideshow && group.isPending && group.date.map { range.contains($0) } == true }
            .sorted { $0.publishDate < $1.publishDate }
    }

    /// One download per slide, however many places ask for it at once.
    private func file(_ slide: URL) async throws -> URL {
        if let task = running[slide] { return try await task.value }
        let task = Task { try await fetch(slide) }
        running[slide] = task
        defer { running[slide] = nil }
        return try await task.value
    }
}
