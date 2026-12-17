import CryptoKit
import Foundation
import Security

/// slashloop://pair?code=… — what the QR on slashloop encodes and what the
/// web sign-in hands back.
enum PairLink {
    /// The pairing code in a scanned string or opened URL, else nil.
    static func code(from raw: String) -> String? {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if let url = URL(string: text), url.scheme?.lowercased() == AppConfig.urlScheme {
            return code(from: url)
        }
        // A bare code: base64url payload "." 64 hex chars.
        return text.range(of: #"^[A-Za-z0-9_-]{8,2048}\.[0-9a-f]{64}$"#, options: .regularExpression) != nil ? text : nil
    }

    static func code(from url: URL) -> String? {
        guard url.scheme?.lowercased() == AppConfig.urlScheme, url.host() == "pair" else { return nil }
        let value = URLComponents(url: url, resolvingAgainstBaseURL: false)?
            .queryItems?.first(where: { $0.name == "code" })?.value
        guard let value, !value.isEmpty else { return nil }
        return value
    }
}

/// PKCE (RFC 7636, S256) for the in-app web sign-in: the server binds the
/// code it hands back to `challenge`, and only this app knows `verifier`.
struct PKCE {
    let verifier: String
    let challenge: String

    init() {
        var bytes = [UInt8](repeating: 0, count: 32)
        _ = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
        self.init(verifier: Data(bytes).base64URLEncoded())
    }

    init(verifier: String) {
        self.verifier = verifier
        challenge = Data(SHA256.hash(data: Data(verifier.utf8))).base64URLEncoded()
    }
}

extension Data {
    func base64URLEncoded() -> String {
        base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }
}
