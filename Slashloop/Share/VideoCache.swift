import CryptoKit
import Foundation

/// Downloads a post's video (or a slide, see SlideCache) once into Caches
/// (Photos and Instagram need a local file), reporting progress.
enum VideoCache {
    private static var directory: URL {
        let dir = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appending(path: "reels", directoryHint: .isDirectory)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    static func localURL(for remote: URL) -> URL {
        let known = ["mp4", "mov", "m4v", "jpg", "jpeg", "png", "webp", "heic"]
        let ext = known.contains(remote.pathExtension.lowercased()) ? remote.pathExtension.lowercased() : "mp4"
        return directory.appending(path: "\(digest(remote)).\(ext)")
    }

    /// A file name for a URL.
    static func digest(_ remote: URL) -> String {
        SHA256.hash(data: Data(remote.absoluteString.utf8)).prefix(12).map { String(format: "%02x", $0) }.joined()
    }

    static func cached(_ remote: URL) -> URL? {
        // Demo reels ship in the app bundle.
        if remote.isFileURL { return remote }
        let local = localURL(for: remote)
        return FileManager.default.fileExists(atPath: local.path()) ? local : nil
    }

    static func fetch(_ remote: URL, progress: @escaping @Sendable (Double) -> Void) async throws -> URL {
        if let cached = cached(remote) {
            progress(1)
            return cached
        }
        let delegate = ProgressDelegate(onProgress: progress)
        let (temp, response) = try await URLSession.shared.download(from: remote, delegate: delegate)
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
            try? FileManager.default.removeItem(at: temp)
            throw ShareError.download((response as? HTTPURLResponse)?.statusCode ?? 0)
        }
        let local = localURL(for: remote)
        try? FileManager.default.removeItem(at: local)
        try FileManager.default.moveItem(at: temp, to: local)
        progress(1)
        return local
    }

    /// Drop videos older than a week so Caches doesn't grow forever.
    static func prune() {
        prune(directory, olderThan: 7 * 86_400)
    }

    static func prune(_ directory: URL, olderThan age: TimeInterval) {
        let keys: [URLResourceKey] = [.contentModificationDateKey]
        guard let files = try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: keys) else { return }
        for file in files {
            let modified = (try? file.resourceValues(forKeys: Set(keys)))?.contentModificationDate ?? .distantPast
            if modified.timeIntervalSinceNow < -age { try? FileManager.default.removeItem(at: file) }
        }
    }
}

private final class ProgressDelegate: NSObject, URLSessionTaskDelegate {
    let onProgress: @Sendable (Double) -> Void
    private var observation: NSKeyValueObservation?

    init(onProgress: @escaping @Sendable (Double) -> Void) {
        self.onProgress = onProgress
    }

    func urlSession(_ session: URLSession, didCreateTask task: URLSessionTask) {
        let onProgress = onProgress
        observation = task.progress.observe(\.fractionCompleted, options: [.new]) { progress, _ in
            onProgress(progress.fractionCompleted)
        }
    }
}
