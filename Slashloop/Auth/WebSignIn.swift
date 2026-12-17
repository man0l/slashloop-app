import AuthenticationServices
import UIKit

/// Google / GitHub / email sign-in on slashloop's own page, in the system
/// browser sheet (Google refuses embedded web views). The page signs in with
/// Supabase, mints a pairing code bound to our PKCE challenge and redirects
/// to slashloop://pair?code=…, which this session catches.
@MainActor
final class WebSignIn: NSObject, ASWebAuthenticationPresentationContextProviding {
    enum Provider: String { case google, github, any }

    private var session: ASWebAuthenticationSession?

    func start(apiBase: URL, provider: Provider, challenge: String) async throws -> String {
        var components = URLComponents(url: apiBase.appending(path: "app/pair"), resolvingAgainstBaseURL: false)!
        components.queryItems = [
            URLQueryItem(name: "mode", value: "app"),
            URLQueryItem(name: "challenge", value: challenge),
        ] + (provider == .any ? [] : [URLQueryItem(name: "provider", value: provider.rawValue)])

        return try await withCheckedThrowingContinuation { continuation in
            let session = ASWebAuthenticationSession(url: components.url!, callbackURLScheme: AppConfig.urlScheme) { url, error in
                if let error {
                    continuation.resume(throwing: error)
                } else if let url, let code = PairLink.code(from: url) {
                    continuation.resume(returning: code)
                } else {
                    continuation.resume(throwing: AuthError.invalidResponse)
                }
            }
            session.presentationContextProvider = self
            // Share Safari's slashloop sign-in when there is one.
            session.prefersEphemeralWebBrowserSession = false
            self.session = session
            if !session.start() {
                continuation.resume(throwing: AuthError.invalidResponse)
            }
        }
    }

    nonisolated func presentationAnchor(for session: ASWebAuthenticationSession) -> ASPresentationAnchor {
        MainActor.assumeIsolated {
            UIApplication.shared.connectedScenes
                .compactMap { $0 as? UIWindowScene }
                .flatMap(\.windows)
                .first(where: \.isKeyWindow) ?? ASPresentationAnchor()
        }
    }

    static func isCancellation(_ error: Error) -> Bool {
        (error as? ASWebAuthenticationSessionError)?.code == .canceledLogin
    }
}
