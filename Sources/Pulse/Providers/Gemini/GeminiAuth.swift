import Foundation

/// Antigravity CLI (`agy`) auth via macOS Keychain (`service: "gemini"`,
/// `account: "antigravity"`). `agy` stores a `go-keyring-base64:`-prefixed
/// base64 JSON payload: `{"token":{"access_token", "refresh_token", "expiry"},
/// "auth_method", "id_token_email"}`.
///
/// Strictly read-only on the Keychain item: when the stored access token is
/// stale, refresh happens IN MEMORY ONLY via the public `agy` OAuth client.
/// Pulse never rewrites the Keychain item — `agy` owns it.
actor GeminiAuth {
    static let keychainService = "gemini"
    static let keychainAccount = "antigravity"
    static let tokenEndpoint = URL(string: "https://oauth2.googleapis.com/token")!

    static let signInAgainHint = "Sign in again with `agy`"
    static let cliMissingHint = "Open `agy` once to refresh the Google session"

    struct Credentials: Sendable, Equatable {
        /// Short-lived Bearer token for googleapis.
        var accessToken: String?
        /// Long-lived refresh token. Pulse never rotates or persists it.
        var refreshToken: String?
        /// Token expiry parsed from ISO-8601 `token.expiry`.
        var expiry: Date?
        /// Account email from `id_token_email`.
        var email: String?
        /// e.g. `"consumer"`.
        var authMethod: String?

        /// Stale once `expiry − 60 s ≤ now` (one minute of safety leeway).
        func isFresh(now: Date = .now) -> Bool {
            guard let accessToken, !accessToken.isEmpty, let expiry else { return false }
            return expiry.addingTimeInterval(-60) > now
        }
    }

    private let transport: any GeminiTransport
    private let setupHint: String
    private let keychainExists: @Sendable () async -> Bool
    private let readKeychain: @Sendable () async throws -> String

    /// In-memory refresh cache — never persisted, never logged.
    private var refreshed: (token: String, expiresAt: Date)?
    /// Latest decoded email from the Keychain item (avoids a second read).
    private var cachedEmail: String?
    /// Winning OAuth client pair discovered from `agy` (or injected in tests).
    private var resolvedOAuthClient: GeminiOAuthClient?
    /// Injected candidate list for tests; nil triggers runtime discovery.
    private let injectedOAuthClients: [GeminiOAuthClient]?

    init(
        transport: any GeminiTransport = GeminiURLSessionTransport(),
        setupHint: String = "",
        keychainExists: (@Sendable () async -> Bool)? = nil,
        readKeychain: (@Sendable () async throws -> String)? = nil,
        oauthClients: [GeminiOAuthClient]? = nil
    ) {
        self.transport = transport
        self.setupHint = setupHint
        self.keychainExists = keychainExists ?? {
            await Self.defaultKeychainItemExists(
                service: Self.keychainService,
                account: Self.keychainAccount
            )
        }
        self.readKeychain = readKeychain ?? {
            try await KeychainReader().readGenericPassword(
                service: Self.keychainService,
                account: Self.keychainAccount
            )
        }
        self.injectedOAuthClients = oauthClients
    }

    // MARK: - Connection probe (local-only, no password prompt)

    func probe() async -> ProviderConnection {
        await keychainExists() ? .available : .notConnected(hint: setupHint)
    }

    // MARK: - Token access

    func invalidate() {
        refreshed = nil
    }

    func accessToken(now: Date = .now) async throws -> String {
        let raw: String
        do {
            raw = try await readKeychain()
        } catch KeychainReader.Failure.itemNotFound {
            throw ProviderFetchError.notLoggedIn(hint: setupHint)
        } catch {
            throw ProviderFetchError.notLoggedIn(hint: setupHint)
        }

        guard let creds = Self.parseKeychainPayload(raw) else {
            throw ProviderFetchError.notLoggedIn(hint: setupHint)
        }
        if let email = creds.email, !email.isEmpty {
            cachedEmail = email
        }

        if creds.isFresh(now: now), let token = creds.accessToken {
            return token
        }
        if let refreshed, refreshed.expiresAt.addingTimeInterval(-60) > now {
            return refreshed.token
        }
        guard let refreshToken = creds.refreshToken, !refreshToken.isEmpty else {
            throw ProviderFetchError.notLoggedIn(hint: Self.signInAgainHint)
        }
        return try await refresh(refreshToken: refreshToken, now: now)
    }

    func accountLabel() -> String? {
        cachedEmail.flatMap(Self.maskedEmail)
    }

    func primaryEmail() async throws -> String? {
        if let cachedEmail { return cachedEmail }
        let raw = try await readKeychain()
        guard let creds = Self.parseKeychainPayload(raw) else { return nil }
        cachedEmail = creds.email
        return creds.email
    }

    private func refresh(refreshToken: String, now: Date) async throws -> String {
        let candidates: [GeminiOAuthClient]
        if let resolved = resolvedOAuthClient {
            candidates = [resolved]
        } else if let injected = injectedOAuthClients {
            candidates = injected
        } else {
            candidates = GeminiOAuthClientLocator.discoverAll()
        }
        guard !candidates.isEmpty else {
            throw ProviderFetchError.notLoggedIn(hint: Self.cliMissingHint)
        }

        var lastClientErrorStatus: Int?
        for client in candidates {
            let request = Self.refreshRequest(refreshToken: refreshToken, client: client)
            let (status, body) = try await transport.post(request)
            if (200...299).contains(status) {
                struct TokenResponse: Decodable {
                    var accessToken: String?
                    var expiresIn: Double?
                    enum CodingKeys: String, CodingKey {
                        case accessToken = "access_token"
                        case expiresIn = "expires_in"
                    }
                }
                guard let response = try? JSONDecoder().decode(TokenResponse.self, from: body),
                      let token = response.accessToken, !token.isEmpty
                else {
                    throw ProviderFetchError.parsing(description: "Google token endpoint returned no access token")
                }
                resolvedOAuthClient = client
                refreshed = (token, now.addingTimeInterval(response.expiresIn ?? 3300))
                return token
            }

            let errorCode = Self.oauthErrorCode(from: body)
            if errorCode == "invalid_grant" {
                throw ProviderFetchError.notLoggedIn(hint: Self.signInAgainHint)
            }
            if errorCode == "invalid_client" || errorCode == "unauthorized_client" {
                lastClientErrorStatus = status
                continue
            }
            throw ProviderFetchError.http(status: status)
        }

        if let lastClientErrorStatus {
            throw ProviderFetchError.http(status: lastClientErrorStatus)
        }
        throw ProviderFetchError.notLoggedIn(hint: Self.cliMissingHint)
    }

    // MARK: - Pure helpers (tested)

    /// Parses `agy`'s Keychain payload: either `go-keyring-base64:<base64 JSON>`
    /// or plain JSON with `{token: {access_token, refresh_token, expiry},
    /// id_token_email, auth_method}`.
    static func parseKeychainPayload(_ raw: String) -> Credentials? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let data: Data
        if let encoded = trimmed.stripPrefix("go-keyring-base64:") {
            let padded = encoded + String(repeating: "=", count: (4 - encoded.count % 4) % 4)
            guard let decoded = Data(base64Encoded: padded) else { return nil }
            data = decoded
        } else {
            data = Data(trimmed.utf8)
        }

        guard let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
            return nil
        }
        let token = (root["token"] as? [String: Any]) ?? root
        let expiry = (token["expiry"] as? String).flatMap(GeminiQuotaAPI.parseISO)
        return Credentials(
            accessToken: token["access_token"] as? String,
            refreshToken: token["refresh_token"] as? String,
            expiry: expiry,
            email: root["id_token_email"] as? String,
            authMethod: root["auth_method"] as? String
        )
    }

    static func refreshRequest(refreshToken: String, client: GeminiOAuthClient) -> URLRequest {
        var request = URLRequest(url: tokenEndpoint)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.httpBody = Data(refreshRequestBody(refreshToken: refreshToken, client: client).utf8)
        return request
    }

    static func refreshRequestBody(refreshToken: String, client: GeminiOAuthClient) -> String {
        formEncode([
            ("grant_type", "refresh_token"),
            ("refresh_token", refreshToken),
            ("client_id", client.clientID),
            ("client_secret", client.clientSecret),
        ])
    }

    static func formEncode(_ fields: [(name: String, value: String)]) -> String {
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._~")
        func encode(_ string: String) -> String {
            string.addingPercentEncoding(withAllowedCharacters: allowed) ?? string
        }
        return fields.map { "\(encode($0.name))=\(encode($0.value))" }.joined(separator: "&")
    }

    static func oauthErrorCode(from body: Data) -> String? {
        let rootObject = (try? JSONSerialization.jsonObject(with: body)) as? [String: Any]
        return rootObject?["error"] as? String
    }

    /// "first 2 chars + …@ + domain"; nil when the input isn't email-shaped.
    static func maskedEmail(_ email: String) -> String? {
        let trimmed = email.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let at = trimmed.firstIndex(of: "@"), at != trimmed.startIndex else { return nil }
        let domain = trimmed[trimmed.index(after: at)...]
        guard !domain.isEmpty else { return nil }
        return "\(trimmed[..<at].prefix(2))…@\(domain)"
    }

    // MARK: - Non-prompting Keychain existence check

    private final class OnceBox: @unchecked Sendable {
        private let lock = NSLock()
        private var finished = false

        func claim() -> Bool {
            lock.lock()
            defer { lock.unlock() }
            if finished { return false }
            finished = true
            return true
        }
    }

    /// Runs `security find-generic-password -s <service> -a <account>` (NO `-w`).
    /// Exit status 0 ⇔ the item exists, with no Keychain password prompt.
    static func defaultKeychainItemExists(
        service: String,
        account: String,
        timeout: TimeInterval = 10
    ) async -> Bool {
        await withCheckedContinuation { continuation in
            let box = OnceBox()

            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/security")
            process.arguments = ["find-generic-password", "-s", service, "-a", account]
            process.standardOutput = Pipe()
            process.standardError = Pipe()

            process.terminationHandler = { child in
                _ = (child.standardOutput as? Pipe)?.fileHandleForReading.readDataToEndOfFile()
                _ = (child.standardError as? Pipe)?.fileHandleForReading.readDataToEndOfFile()
                if box.claim() {
                    continuation.resume(returning: child.terminationStatus == 0)
                }
            }

            do {
                try process.run()
            } catch {
                if box.claim() { continuation.resume(returning: false) }
                return
            }

            DispatchQueue.global().asyncAfter(deadline: .now() + timeout) {
                guard process.isRunning else { return }
                process.terminate()
                if box.claim() { continuation.resume(returning: false) }
            }
        }
    }
}

private extension String {
    func stripPrefix(_ prefix: String) -> String? {
        guard hasPrefix(prefix) else { return nil }
        return String(dropFirst(prefix.count))
    }
}
