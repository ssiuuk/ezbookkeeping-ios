import CryptoKit
import Foundation
import Security

/// A sign-in through the server's OAuth 2.0 / OIDC provider (such as Pocket ID), in a web authentication session.
///
/// The server sends the result to ezbookkeeping://oauth2_callback. The app sends the server a hash of a secret
/// it keeps (as in PKCE), and the server only accepts the result together with that secret, so the result is
/// no use to anyone else who sees it.
struct OAuth2SignIn {
    static let callbackScheme = "ezbookkeeping"

    let serverURL: String
    let clientSessionId: String
    let verifier: String

    init(serverURL: String) {
        var bytes = [UInt8](repeating: 0, count: 32)

        if SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes) != errSecSuccess {
            bytes = (0..<32).map { _ in UInt8.random(in: 0...255) }
        }

        self.serverURL = serverURL
        clientSessionId = UUID().uuidString.lowercased()
        verifier = OAuth2SignIn.base64URL(Data(bytes))
    }

    /// The server's page that starts the sign-in with its provider.
    var loginURL: URL {
        var components = URLComponents(string: serverURL + "/oauth2/login")!
        components.queryItems = [
            URLQueryItem(name: "platform", value: "app"),
            URLQueryItem(name: "client_session_id", value: clientSessionId),
            URLQueryItem(name: "app_challenge", value: OAuth2SignIn.challenge(for: verifier)),
        ]
        return components.url!
    }

    /// base64url(SHA-256(verifier)), PKCE's S256
    static func challenge(for verifier: String) -> String {
        base64URL(Data(SHA256.hash(data: Data(verifier.utf8))))
    }

    private static func base64URL(_ data: Data) -> String {
        data.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    /// What the server answered at ezbookkeeping://oauth2_callback.
    enum Answer: Equatable {
        /// Signed in with the provider: the token is exchanged for a session together with the verifier.
        case signedIn(token: String)
        /// The provider's account matches this server's account `userName`, which isn't linked yet: its password links them.
        case link(token: String, userName: String)
        case failed(String)
        case notStartedHere

        init(url: URL, expecting signIn: OAuth2SignIn) {
            // the server writes the query as a form (Go's url.Values), where a space is "+"
            let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.percentEncodedQueryItems ?? []
            let value = { (name: String) in
                (items.first { $0.name == name }?.value ?? "").replacingOccurrences(of: "+", with: " ").removingPercentEncoding ?? ""
            }

            guard url.scheme == OAuth2SignIn.callbackScheme, value("clientSessionId") == signIn.clientSessionId else {
                self = .notStartedHere
                return
            }

            if !value("errorMessage").isEmpty {
                self = .failed(value("errorMessage"))
            } else if value("token").isEmpty {
                self = .notStartedHere
            } else if !value("userName").isEmpty {
                self = .link(token: value("token"), userName: value("userName"))
            } else {
                self = .signedIn(token: value("token"))
            }
        }
    }
}
