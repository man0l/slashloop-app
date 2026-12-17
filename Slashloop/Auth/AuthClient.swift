import Foundation

/// A signed-in Supabase session — the same tokens the slashloop web app uses.
struct AuthSession: Codable, Equatable {
    var accessToken: String
    var refreshToken: String
    var expiresAt: Date
    var userID: String
    var email: String?

    /// Refresh a minute early so a request never leaves with a dying token.
    var needsRefresh: Bool { expiresAt.timeIntervalSinceNow < 60 }

    /// "Try the demo": sample reels, no account, nothing leaves the phone.
    static let demo = AuthSession(accessToken: "demo", refreshToken: "demo", expiresAt: .distantFuture,
                                  userID: "demo", email: "Demo account")
    var isDemo: Bool { userID == Self.demo.userID }
}

/// Supabase project the server points the app at (GET /api/app/config).
struct SupabaseConfig: Codable, Equatable {
    let supabaseUrl: String
    let supabaseAnonKey: String
}

enum AuthError: LocalizedError {
    /// The server answered with an error; `status` is the HTTP code.
    case server(String, status: Int)
    case invalidResponse
    case notConfigured

    var errorDescription: String? {
        switch self {
        case .server(let message, _): return message
        case .invalidResponse: return "Unexpected response from Slashloop. Try again."
        case .notConfigured: return "Sign-in isn't set up on this server yet."
        }
    }
}

/// Wire shape of a Supabase token / pairing response.
struct TokenResponse: Decodable {
    let access_token: String
    let refresh_token: String
    let expires_in: Double?
    let expires_at: Double?
    let user: User?

    struct User: Decodable {
        let id: String
        let email: String?
    }

    func session(now: Date = Date()) throws -> AuthSession {
        guard let user else { throw AuthError.invalidResponse }
        let expiry = expires_at.map { Date(timeIntervalSince1970: $0) }
            ?? now.addingTimeInterval(expires_in ?? 3600)
        return AuthSession(accessToken: access_token, refreshToken: refresh_token, expiresAt: expiry, userID: user.id, email: user.email)
    }
}

/// The few Supabase Auth (GoTrue) and Slashloop pairing calls the app needs.
struct AuthClient {
    var apiBase: URL
    var urlSession: URLSession = .shared

    private static let configKey = "supabaseConfig"

    // MARK: Supabase config

    func config() async throws -> SupabaseConfig {
        do {
            let (data, response) = try await urlSession.data(from: apiBase.appending(path: "api/app/config"))
            guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw AuthError.notConfigured }
            let config = try JSONDecoder().decode(SupabaseConfig.self, from: data)
            UserDefaults.standard.set(data, forKey: Self.configKey)
            return config
        } catch {
            // Offline: the last config the server gave us still refreshes tokens.
            if let cached = UserDefaults.standard.data(forKey: Self.configKey),
               let config = try? JSONDecoder().decode(SupabaseConfig.self, from: cached) {
                return config
            }
            throw error
        }
    }

    // MARK: Sign-in paths

    /// Email + password, straight against Supabase.
    func signIn(email: String, password: String) async throws -> AuthSession {
        let config = try await config()
        return try await token(config, grant: "password", body: ["email": email, "password": password])
    }

    func refresh(_ session: AuthSession) async throws -> AuthSession {
        let config = try await config()
        return try await token(config, grant: "refresh_token", body: ["refresh_token": session.refreshToken])
    }

    /// Trade a pairing code (QR or web handoff) for a session.
    func redeem(code: String, verifier: String?) async throws -> AuthSession {
        var body = ["code": code]
        if let verifier { body["verifier"] = verifier }
        return try await post("api/app/pair/redeem", body)
    }

    /// Trade a Sign in with Apple identity token (issued for SHA-256(nonce)) for a session.
    func apple(identityToken: String, nonce: String) async throws -> AuthSession {
        try await post("api/app/apple", ["identityToken": identityToken, "nonce": nonce])
    }

    private func post(_ path: String, _ body: [String: String]) async throws -> AuthSession {
        var request = URLRequest(url: apiBase.appending(path: path))
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        let (data, response) = try await urlSession.data(for: request)
        try Self.check(data, response)
        return try JSONDecoder().decode(TokenResponse.self, from: data).session()
    }

    /// Best effort: revoke the refresh token on the server.
    func signOut(_ session: AuthSession) async {
        guard let config = try? await config(), let base = URL(string: config.supabaseUrl) else { return }
        var request = URLRequest(url: base.appending(path: "auth/v1/logout"))
        request.httpMethod = "POST"
        request.setValue(config.supabaseAnonKey, forHTTPHeaderField: "apikey")
        request.setValue("Bearer \(session.accessToken)", forHTTPHeaderField: "Authorization")
        _ = try? await urlSession.data(for: request)
    }

    // MARK: Plumbing

    private func token(_ config: SupabaseConfig, grant: String, body: [String: String]) async throws -> AuthSession {
        guard let base = URL(string: config.supabaseUrl),
              var components = URLComponents(url: base.appending(path: "auth/v1/token"), resolvingAgainstBaseURL: false)
        else { throw AuthError.notConfigured }
        components.queryItems = [URLQueryItem(name: "grant_type", value: grant)]
        var request = URLRequest(url: components.url!)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue(config.supabaseAnonKey, forHTTPHeaderField: "apikey")
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        let (data, response) = try await urlSession.data(for: request)
        try Self.check(data, response)
        return try JSONDecoder().decode(TokenResponse.self, from: data).session()
    }

    static func check(_ data: Data, _ response: URLResponse) throws {
        guard let http = response as? HTTPURLResponse else { throw AuthError.invalidResponse }
        guard (200..<300).contains(http.statusCode) else {
            let payload = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
            let message = payload?["message"] as? String
                ?? payload?["error_description"] as? String
                ?? payload?["msg"] as? String
                ?? (payload?["error"] as? String).map(Self.humanize)
                ?? "Sign-in failed (\(http.statusCode))."
            throw AuthError.server(message, status: http.statusCode)
        }
    }

    private static func humanize(_ code: String) -> String {
        switch code {
        case "invalid_code": return "This code is invalid or expired. Show a new one and scan again."
        case "code_used": return "This code was already used. Show a new one."
        case "invalid_grant": return "Wrong email or password."
        default: return code.replacingOccurrences(of: "_", with: " ").capitalized
        }
    }
}
