import Foundation

enum APIError: LocalizedError {
    case signedOut
    case http(Int, String?)

    var errorDescription: String? {
        switch self {
        case .signedOut: return "You were signed out. Sign in again."
        case .http(409, _): return "This post is publishing right now. Try again in a moment."
        case .http(_, let message?): return message
        case .http(let status, nil): return "Slashloop answered \(status). Try again."
        }
    }
}

/// The slashloop scheduler endpoints the app uses (slashloop api/social-posts.ts).
@MainActor
struct SlashloopAPI {
    let session: SessionStore
    var urlSession: URLSession = .shared

    /// Groups scheduled from `from` to `to`, plus drafts (the server always adds those);
    /// only the lanes picked in Settings, or the accounts this login connected
    /// while "Only my accounts" is on (AccountScope).
    func posts(from: Date, to: Date) async throws -> CalendarResponse {
        if session.isDemo { return DemoData.calendar() }
        var components = URLComponents(url: AppConfig.apiBase.appending(path: "api/social/posts"), resolvingAgainstBaseURL: false)!
        components.queryItems = [
            URLQueryItem(name: "from", value: String(Int(from.timeIntervalSince1970))),
            URLQueryItem(name: "to", value: String(Int(to.timeIntervalSince1970))),
        ] + AccountScope.queryItems()
        let data = try await send(URLRequest(url: components.url!))
        return try JSONDecoder().decode(CalendarResponse.self, from: data)
    }

    /// Mark posts as posted by hand: the engine skips them from then on, and an
    /// Instagram link lets slashloop pick up the real permalink and stats.
    func markPosted(groupId: String, postId: String?, releaseUrl: String?) async throws {
        if session.isDemo {
            try await Task.sleep(for: .milliseconds(400))
            return DemoData.markPosted(groupId)
        }
        var components = URLComponents(url: AppConfig.apiBase.appending(path: "api/social/posts"), resolvingAgainstBaseURL: false)!
        components.queryItems = [URLQueryItem(name: "id", value: groupId)]
        var body: [String: String] = ["state": "MANUAL"]
        if let postId { body["postId"] = postId }
        if let releaseUrl, !releaseUrl.isEmpty { body["releaseUrl"] = releaseUrl }

        var request = URLRequest(url: components.url!)
        request.httpMethod = "PATCH"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        _ = try await send(request)
    }

    /// Scheduled → draft: slashloop stops auto-publishing it (keeps its time).
    func moveToDraft(groupId: String) async throws {
        if session.isDemo { return DemoData.set(groupId, state: .draft) }
        try await patch(groupId: groupId, ["state": "DRAFT"])
    }

    /// Draft → scheduled at `date`: slashloop auto-publishes it then unless it's marked posted.
    func schedule(groupId: String, at date: Date) async throws {
        if session.isDemo { return DemoData.set(groupId, state: .queued, date: date) }
        try await patch(groupId: groupId, ["state": "QUEUE", "publishDate": Int(date.timeIntervalSince1970)])
    }

    /// Delete a group for good: every row of it, on every account. A row that's
    /// publishing right now stays, and slashloop answers 409 for it.
    func delete(groupId: String) async throws {
        if session.isDemo { return DemoData.delete(groupId) }
        var components = URLComponents(url: AppConfig.apiBase.appending(path: "api/social/posts"), resolvingAgainstBaseURL: false)!
        components.queryItems = [URLQueryItem(name: "id", value: groupId)]
        var request = URLRequest(url: components.url!)
        request.httpMethod = "DELETE"
        _ = try await send(request)
    }

    private func patch(groupId: String, _ body: [String: Any]) async throws {
        var components = URLComponents(url: AppConfig.apiBase.appending(path: "api/social/posts"), resolvingAgainstBaseURL: false)!
        components.queryItems = [URLQueryItem(name: "id", value: groupId)]
        var request = URLRequest(url: components.url!)
        request.httpMethod = "PATCH"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        _ = try await send(request)
    }

    /// Ask slashloop to delete the account and all its data (done within 30 days).
    func deleteAccount() async throws {
        var request = URLRequest(url: AppConfig.apiBase.appending(path: "api/app/account"))
        request.httpMethod = "DELETE"
        _ = try await send(request)
    }

    /// Bearer-authenticated request; on a 401 refresh once and retry.
    private func send(_ request: URLRequest, retried: Bool = false) async throws -> Data {
        var request = request
        request.setValue("Bearer \(try await session.accessToken(forceRefresh: retried))", forHTTPHeaderField: "Authorization")
        let (data, response) = try await urlSession.data(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        if status == 401 && !retried { return try await send(request, retried: true) }
        guard (200..<300).contains(status) else {
            let payload = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
            throw APIError.http(status, payload?["message"] as? String)
        }
        return data
    }
}
