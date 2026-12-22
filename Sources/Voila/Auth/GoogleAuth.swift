import AppKit
import CryptoKit
import Foundation
import Observation

enum AuthError: LocalizedError {
    case missingClientID
    case stateMismatch
    case denied(String)
    case noRefreshToken
    case notSignedIn
    case timedOut
    case server(String)

    var errorDescription: String? {
        switch self {
        case .missingClientID: "Enter your Google OAuth Client ID and secret first."
        case .stateMismatch: "The sign-in response didn't match. Please try again."
        case .denied(let reason): "Google sign-in was not completed (\(reason))."
        case .noRefreshToken: "Google didn't return a refresh token. Remove Voilà from your Google account's third-party access and try again."
        case .notSignedIn: "You're signed out. Connect your Google account again."
        case .timedOut: "Sign-in took too long. Please try again."
        case .server(let message): message
        }
    }
}

/// OAuth 2.0 for installed apps: browser + loopback redirect + PKCE.
@MainActor
@Observable
final class GoogleAuth {
    static let tasksScope = "https://www.googleapis.com/auth/tasks"
    /// The events of the calendars the user owns (Voilà uses the primary one): reading them for
    /// the Today view and the meeting card, and setting the user's own reply to an invitation.
    static let calendarScope = "https://www.googleapis.com/auth/calendar.events.owned"
    /// Read-only access to the organization's directory, for colleagues' job titles in the meeting card.
    static let directoryScope = "https://www.googleapis.com/auth/directory.readonly"
    static let scope = "\(tasksScope) \(calendarScope) \(directoryScope)"
    /// What Voilà asked for before; accounts that granted these keep working. The read-only
    /// ones show meetings but can't reply until the user connects again.
    private static let legacyReplyScope = "https://www.googleapis.com/auth/calendar.events"
    private static let readOnlyCalendarScopes = [
        "https://www.googleapis.com/auth/calendar.events.owned.readonly",
        "https://www.googleapis.com/auth/calendar.events.readonly",
    ]

    private(set) var clientID: String
    private(set) var clientSecret: String
    private(set) var isSignedIn: Bool
    private(set) var isSigningIn = false
    /// False for accounts connected before Voilà asked for the calendar (or when the user
    /// unticked it on Google's consent screen): the Today view then offers to connect it.
    private(set) var hasCalendarAccess: Bool

    /// The scope asked of the other Google account whose calendar is copied (Settings ▸ Sync):
    /// reading the events of the calendars it owns, nothing else.
    static let syncSourceScope = "https://www.googleapis.com/auth/calendar.events.owned.readonly"

    /// Which stored account this is: "" for the user's main one, "sync" for the other account.
    private let account: String
    /// The permissions this account is asked for.
    private let requestedScope: String
    private func key(_ name: String) -> String { account.isEmpty ? name : "\(account).\(name)" }

    private var refreshToken: String?
    private var accessToken: String?
    private var expiry = Date.distantPast
    private var refreshTask: Task<String, Error>?
    private var server: LoopbackServer?
    /// Called when Google no longer honors the token (access removed from the Google account or
    /// by an administrator), after the token is forgotten: whoever keeps this account's data
    /// on the Mac deletes it, as for a sign-out asked from the menu.
    @ObservationIgnored var onForcedSignOut: (() -> Void)?

    var hasCredentials: Bool { !clientID.isEmpty && !clientSecret.isEmpty }

    /// True when the OAuth client ships inside the app bundle, so users never have to enter it.
    let isPreconfigured: Bool

    init(account: String = "", scope: String? = nil) {
        self.account = account
        requestedScope = scope ?? Self.scope
        let prefix = account.isEmpty ? "" : "\(account)."
        hasCalendarAccess = UserDefaults.standard.bool(forKey: prefix + "calendarGranted")
        hasReplyAccess = UserDefaults.standard.bool(forKey: prefix + "replyGranted")
        hasDirectoryAccess = UserDefaults.standard.bool(forKey: prefix + "directoryGranted")
        if let bundled = Self.bundledClient {
            clientID = bundled.id
            clientSecret = bundled.secret
            isPreconfigured = true
        } else {
            clientID = UserDefaults.standard.string(forKey: "googleClientID") ?? ""
            clientSecret = Keychain.get("clientSecret") ?? ""
            isPreconfigured = false
        }
        let storedRefresh = Keychain.get(prefix + "refreshToken")
        refreshToken = storedRefresh
        isSignedIn = storedRefresh != nil
        // A sign-out made offline: Google has not been told yet.
        if let pending = Keychain.get(prefix + "pendingRevoke") { Self.revoke(pending, pendingKey: prefix + "pendingRevoke") }
    }

    func saveCredentials(clientID: String, clientSecret: String) {
        self.clientID = clientID.trimmingCharacters(in: .whitespacesAndNewlines)
        self.clientSecret = clientSecret.trimmingCharacters(in: .whitespacesAndNewlines)
        UserDefaults.standard.set(self.clientID, forKey: "googleClientID")
        Keychain.set(self.clientSecret, for: "clientSecret")
    }

    /// Reads `GoogleOAuthClient.json` from the app's Resources: either the file downloaded from
    /// Google Cloud Console (`{"installed": {"client_id", "client_secret"}}`) or a flat object.
    private static var bundledClient: (id: String, secret: String)? {
        guard let url = Bundle.main.url(forResource: "GoogleOAuthClient", withExtension: "json"),
              let data = try? Data(contentsOf: url),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        let fields = (json["installed"] as? [String: Any]) ?? json
        guard let id = fields["client_id"] as? String, !id.isEmpty,
              let secret = fields["client_secret"] as? String, !secret.isEmpty else { return nil }
        return (id, secret)
    }

    /// Asks for every permission Voilà uses, once.
    func signIn() async throws {
        guard hasCredentials else { throw AuthError.missingClientID }
        isSigningIn = true
        defer { isSigningIn = false }

        let verifier = Self.randomURLSafe(byteCount: 32)
        let challenge = Data(SHA256.hash(data: Data(verifier.utf8))).base64URLEncoded
        let state = Self.randomURLSafe(byteCount: 16)

        let server = try LoopbackServer(expectedState: state)
        self.server = server
        defer { server.stop(); self.server = nil }
        // Don't leave a local port listening forever if the browser flow is abandoned.
        let timeout = Task { [server] in
            try await Task.sleep(for: .seconds(300))
            server.stop(reason: AuthError.timedOut)
        }
        defer { timeout.cancel() }

        let port = try await server.start()
        let redirectURI = "http://127.0.0.1:\(port)"

        var comps = URLComponents(string: "https://accounts.google.com/o/oauth2/v2/auth")!
        comps.queryItems = [
            .init(name: "client_id", value: clientID),
            .init(name: "redirect_uri", value: redirectURI),
            .init(name: "response_type", value: "code"),
            .init(name: "scope", value: requestedScope),
            .init(name: "code_challenge", value: challenge),
            .init(name: "code_challenge_method", value: "S256"),
            .init(name: "access_type", value: "offline"),
            // The other account is picked on Google's page, not assumed to be the browser's current one.
            .init(name: "prompt", value: account.isEmpty ? "consent" : "select_account consent"),
            .init(name: "state", value: state),
        ]
        NSWorkspace.shared.open(comps.url!)

        let params = try await server.waitForCallback()
        if let error = params["error"] { throw AuthError.denied(error) }
        guard params["state"] == state, let code = params["code"] else { throw AuthError.stateMismatch }

        let token = try await tokenRequest([
            "code": code,
            "client_id": clientID,
            "client_secret": clientSecret,
            "redirect_uri": redirectURI,
            "grant_type": "authorization_code",
            "code_verifier": verifier,
        ])
        guard let refresh = token.refresh_token else { throw AuthError.noRefreshToken }
        guard Keychain.set(refresh, for: key("refreshToken")) else {
            Self.revoke(refresh, pendingKey: key("pendingRevoke"))
            throw AuthError.server("Voilà couldn't save the sign-in in your Keychain. Please try again.")
        }
        refreshToken = refresh
        accessToken = token.access_token
        expiry = Date().addingTimeInterval(TimeInterval(token.expires_in ?? 3600))
        let granted = Set(token.scope?.split(separator: " ").map(String.init) ?? [])
        let canReply = granted.contains(Self.calendarScope) || granted.contains(Self.legacyReplyScope)
        setCalendarAccess(canReply || Self.readOnlyCalendarScopes.contains(where: granted.contains))
        setDirectoryAccess(token.scope?.contains(Self.directoryScope) ?? false)
        setReplyAccess(canReply)
        isSignedIn = true
        Analytics.track("signed_in", ["calendar": .flag(hasCalendarAccess), "directory": .flag(hasDirectoryAccess)])
    }

    /// Whether Voilà may answer invitations (Yes / Maybe / No on the meeting card).
    private(set) var hasReplyAccess: Bool

    func setReplyAccess(_ granted: Bool) {
        hasReplyAccess = granted
        UserDefaults.standard.set(granted, forKey: key("replyGranted"))
    }

    /// Whether colleagues' job titles can be looked up (not granted, unticked, or blocked by the
    /// organization: the card then simply shows names).
    private(set) var hasDirectoryAccess: Bool

    func setDirectoryAccess(_ granted: Bool) {
        hasDirectoryAccess = granted
        UserDefaults.standard.set(granted, forKey: key("directoryGranted"))
    }

    func setCalendarAccess(_ granted: Bool) {
        hasCalendarAccess = granted
        UserDefaults.standard.set(granted, forKey: key("calendarGranted"))
    }

    func cancelSignIn() {
        server?.stop()
    }

    func signOut() {
        if let token = refreshToken ?? accessToken { Self.revoke(token, pendingKey: key("pendingRevoke")) }
        refreshToken = nil
        accessToken = nil
        expiry = .distantPast
        Keychain.set(nil, for: key("refreshToken"))
        setCalendarAccess(false)
        setDirectoryAccess(false)
        setReplyAccess(false)
        isSignedIn = false
    }

    /// Tells Google to stop honoring a token. Until Google has answered, the token waits in the
    /// Keychain under `pendingKey`: a sign-out made offline is finished at the next launch
    /// instead of leaving a working token behind.
    private nonisolated static func revoke(_ token: String, pendingKey: String) {
        Keychain.set(token, for: pendingKey)
        var request = URLRequest(url: URL(string: "https://oauth2.googleapis.com/revoke")!)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.httpBody = Data("token=\(token.formEncoded)".utf8)
        Task.detached {
            for delay in [0, 3, 15] {
                try? await Task.sleep(for: .seconds(delay))
                guard let (_, response) = try? await GoogleSession.shared.data(for: request),
                      let status = (response as? HTTPURLResponse)?.statusCode else { continue }
                // 400: Google no longer knows the token (already revoked or expired).
                if status == 200 || status == 400 {
                    // Unless another sign-out has put a newer token there meanwhile.
                    if Keychain.get(pendingKey) == token { Keychain.set(nil, for: pendingKey) }
                    return
                }
            }
        }
    }

    /// Returns a valid access token, refreshing it when needed (concurrent callers share one refresh).
    func validAccessToken(forceRefresh: Bool = false) async throws -> String {
        if !forceRefresh, let accessToken, expiry.timeIntervalSinceNow > 60 { return accessToken }
        if let refreshTask { return try await refreshTask.value }
        guard let refreshToken else { throw AuthError.notSignedIn }

        let task = Task { () throws -> String in
            let token = try await tokenRequest([
                "client_id": clientID,
                "client_secret": clientSecret,
                "refresh_token": refreshToken,
                "grant_type": "refresh_token",
            ])
            accessToken = token.access_token
            expiry = Date().addingTimeInterval(TimeInterval(token.expires_in ?? 3600))
            return token.access_token
        }
        refreshTask = task
        defer { refreshTask = nil }
        do {
            return try await task.value
        } catch AuthError.server(let message)
                    where ["invalid_grant", "unauthorized_client", "invalid_client"].contains(where: message.contains) {
            // Token revoked, or the app now ships a different OAuth client: ask the user to reconnect.
            signOut()
            onForcedSignOut?()
            throw AuthError.notSignedIn
        }
    }

    // MARK: - Token endpoint

    private struct TokenResponse: Decodable {
        let access_token: String
        let expires_in: Int?
        let refresh_token: String?
        let scope: String?
    }

    private struct TokenError: Decodable {
        let error: String
        let error_description: String?
    }

    private func tokenRequest(_ form: [String: String]) async throws -> TokenResponse {
        var request = URLRequest(url: URL(string: "https://oauth2.googleapis.com/token")!)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.httpBody = Data(form.map { "\($0.key)=\($0.value.formEncoded)" }.joined(separator: "&").utf8)
        let (data, response) = try await GoogleSession.shared.data(for: request)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else {
            if let err = try? JSONDecoder().decode(TokenError.self, from: data) {
                throw AuthError.server("\(err.error): \(err.error_description ?? "")")
            }
            throw AuthError.server("Token request failed (\((response as? HTTPURLResponse)?.statusCode ?? 0)).")
        }
        return try JSONDecoder().decode(TokenResponse.self, from: data)
    }

    private static func randomURLSafe(byteCount: Int) -> String {
        var bytes = [UInt8](repeating: 0, count: byteCount)
        let status = SecRandomCopyBytes(kSecRandomDefault, byteCount, &bytes)
        // PKCE verifier and state must be unpredictable; never continue with zeroed bytes.
        precondition(status == errSecSuccess, "Secure random generator failed (\(status))")
        return Data(bytes).base64URLEncoded
    }
}

extension Data {
    var base64URLEncoded: String {
        base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }
}

extension String {
    var formEncoded: String {
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._~")
        return addingPercentEncoding(withAllowedCharacters: allowed) ?? self
    }
}
