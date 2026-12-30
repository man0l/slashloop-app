import AuthenticationServices
import Foundation
import Observation

/// The signed-in user. Persists the Supabase session in the Keychain and
/// keeps the access token fresh for API calls.
@MainActor
@Observable
final class SessionStore {
    private(set) var session: AuthSession?
    var isWorking = false
    var errorMessage: String?
    /// A non-error note for the sign-in screen (e.g. after deleting the account).
    var notice: String?

    var isSignedIn: Bool { session != nil }
    var isDemo: Bool { session?.isDemo == true }
    var email: String? { session?.email }

    private static let keychainKey = "session"
    @ObservationIgnored private var refreshTask: Task<AuthSession, Error>?
    private let webSignIn = WebSignIn()

    init() {
        if let data = Keychain.get(Self.keychainKey) {
            session = try? JSONDecoder().decode(AuthSession.self, from: data)
        }
    }

    /// Sample reels without an account. Not kept: the next launch starts signed out.
    func startDemo() {
        DemoData.reset()
        errorMessage = nil
        session = .demo
    }

    private var client: AuthClient { AuthClient(apiBase: AppConfig.apiBase) }

    // MARK: Sign-in paths

    func signIn(email: String, password: String) async {
        await run { try await self.client.signIn(email: email, password: password) }
    }

    func signInWithWeb(_ provider: WebSignIn.Provider) async {
        let pkce = PKCE()
        await run {
            let code = try await self.webSignIn.start(apiBase: AppConfig.apiBase, provider: provider, challenge: pkce.challenge)
            return try await self.client.redeem(code: code, verifier: pkce.verifier)
        }
    }

    /// Sign in with Apple, finished in the app; `nonce` is the raw value whose
    /// SHA-256 went to Apple.
    func signInWithApple(identityToken: String, nonce: String) async {
        await run { try await self.client.apple(identityToken: identityToken, nonce: nonce) }
    }

    func signInWithAppleFailed(_ error: Error) {
        if (error as? ASAuthorizationError)?.code == .canceled { return }
        errorMessage = error.localizedDescription
    }

    /// A scanned QR (or pasted code).
    func redeem(code: String) async {
        await run { try await self.client.redeem(code: code, verifier: nil) }
    }

    /// slashloop://pair?code=… opened from the Camera app.
    func handle(url: URL) async {
        guard let code = PairLink.code(from: url) else { return }
        await redeem(code: code)
    }

    func signOut() async {
        if let session, !session.isDemo { await client.signOut(session) }
        store(nil)
        AccountScope.forgetLanes()
        await PostReminders.shared.sync([])
    }

    /// Files the deletion request with slashloop, then signs out.
    func deleteAccount() async throws {
        try await SlashloopAPI(session: self).deleteAccount()
        await signOut()
        notice = "We got your request. Your account and its data will be deleted within 30 days, and we'll email you when it's done."
    }

    // MARK: Tokens

    /// A non-expiring access token, refreshing (once, shared) when needed.
    func accessToken(forceRefresh: Bool = false) async throws -> String {
        guard let current = session else { throw APIError.signedOut }
        if current.isDemo { return current.accessToken }
        if !forceRefresh && !current.needsRefresh { return current.accessToken }
        if let refreshTask { return try await refreshTask.value.accessToken }

        let task = Task { try await client.refresh(current) }
        refreshTask = task
        defer { refreshTask = nil }
        do {
            let fresh = try await task.value
            store(fresh)
            return fresh.accessToken
        } catch {
            // The refresh token was revoked or rotated away: sign in again.
            // (Network errors and 5xx keep the session for the next try.)
            if case AuthError.server(_, let status) = error, (400..<500).contains(status) {
                store(nil)
                throw APIError.signedOut
            }
            throw error
        }
    }

    // MARK: Plumbing

    private func run(_ work: @escaping () async throws -> AuthSession) async {
        isWorking = true
        errorMessage = nil
        notice = nil
        defer { isWorking = false }
        do {
            store(try await work())
        } catch {
            if !WebSignIn.isCancellation(error) {
                errorMessage = error.localizedDescription
            }
        }
    }

    private func store(_ session: AuthSession?) {
        self.session = session
        if let session, !session.isDemo, let data = try? JSONEncoder().encode(session) {
            Keychain.set(data, for: Self.keychainKey)
        } else {
            Keychain.remove(Self.keychainKey)
        }
    }
}
