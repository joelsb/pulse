import CryptoKit
import Foundation

/// One extra Pulse-tracked Antigravity / Google account. Non-secret metadata
/// lives in UserDefaults; OAuth tokens live only in Pulse's Keychain slot.
struct GeminiAccountEntry: Codable, Equatable, Sendable {
    var slot: String
    var email: String
    var label: String?
    var disconnected = false

    init(slot: String, email: String, label: String?, disconnected: Bool = false) {
        self.slot = slot
        self.email = email
        self.label = label
        self.disconnected = disconnected
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        slot = try c.decode(String.self, forKey: .slot)
        email = try c.decode(String.self, forKey: .email)
        label = try c.decodeIfPresent(String.self, forKey: .label)
        disconnected = try c.decodeIfPresent(Bool.self, forKey: .disconnected) ?? false
    }
}

/// Persisted list of extra Antigravity accounts so they survive relaunch.
struct GeminiAccountIndex: @unchecked Sendable {
    static let key = "geminiExtraAccounts"
    let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) { self.defaults = defaults }

    func load() -> [GeminiAccountEntry] {
        guard let data = defaults.data(forKey: Self.key) else { return [] }
        return (try? JSONDecoder().decode([GeminiAccountEntry].self, from: data)) ?? []
    }

    func save(_ entries: [GeminiAccountEntry]) {
        defaults.set(try? JSONEncoder().encode(entries), forKey: Self.key)
    }
}

/// Browser PKCE sign-in for Google / Antigravity accounts using the same
/// installed-app OAuth client embedded in `agy`, with a local loopback callback.
struct GeminiOAuthSignInClient: Sendable {
    static let authorizeEndpoint = URL(string: "https://accounts.google.com/o/oauth2/auth")!
    static let tokenEndpoint = URL(string: "https://oauth2.googleapis.com/token")!
    static let redirectPort: UInt16 = 53812
    static var redirectURI: String { "http://127.0.0.1:\(redirectPort)/callback" }
    static let scope = [
        "https://www.googleapis.com/auth/cloud-platform",
        "https://www.googleapis.com/auth/userinfo.email",
        "https://www.googleapis.com/auth/userinfo.profile",
        "https://www.googleapis.com/auth/cclog",
        "https://www.googleapis.com/auth/experimentsandconfigs",
        "https://www.googleapis.com/auth/aicode",
        "openid",
    ].joined(separator: " ")

    struct TokenPair: Sendable, Equatable {
        var accessToken: String
        var refreshToken: String
        var email: String
        var expiresAt: Date
    }

    var http: HTTPClient = HTTPClient()
    var oauthClients: [GeminiOAuthClient]? = nil

    private func signInClients() throws -> [GeminiOAuthClient] {
        let clients = oauthClients ?? GeminiOAuthClientLocator.discoverAll()
        // Prefer Antigravity's primary consumer client (107100...) when present.
        let preferred = clients.filter { $0.clientID.hasPrefix("107100") }
        if !preferred.isEmpty { return preferred }
        guard let firstID = clients.first?.clientID else {
            throw GeminiAccounts.AddFailure.missingOAuthClient
        }
        return clients.filter { $0.clientID == firstID }
    }

    static func authorizeURL(clientID: String, pkce: ClaudeOAuthClient.PKCE) -> URL {
        var components = URLComponents(url: authorizeEndpoint, resolvingAgainstBaseURL: false)!
        components.queryItems = [
            URLQueryItem(name: "response_type", value: "code"),
            URLQueryItem(name: "client_id", value: clientID),
            URLQueryItem(name: "redirect_uri", value: redirectURI),
            URLQueryItem(name: "scope", value: scope),
            URLQueryItem(name: "code_challenge", value: pkce.challenge),
            URLQueryItem(name: "code_challenge_method", value: "S256"),
            URLQueryItem(name: "access_type", value: "offline"),
            URLQueryItem(name: "prompt", value: "consent"),
            URLQueryItem(name: "state", value: pkce.state),
        ]
        return components.url!
    }

    func signIn(openBrowser: @Sendable (URL) -> Void) async throws -> TokenPair {
        let candidates = try signInClients()
        let pkce = ClaudeOAuthClient.makePKCE()
        let listener = try LoopbackCallbackListener(port: Self.redirectPort)
        async let callback = listener.waitForCallback()
        openBrowser(Self.authorizeURL(clientID: candidates[0].clientID, pkce: pkce))
        let result = try await callback
        let code = try ClaudeOAuthClient.acceptCallback(result, pkce: pkce)
        return try await exchange(code: code, verifier: pkce.verifier, candidates: candidates)
    }

    private func exchange(code: String, verifier: String, candidates: [GeminiOAuthClient]) async throws -> TokenPair {
        var lastStatus = 401
        var responseData: Data?
        for client in candidates {
            let form: [String: String] = [
                "grant_type": "authorization_code",
                "client_id": client.clientID,
                "client_secret": client.clientSecret,
                "code": code,
                "code_verifier": verifier,
                "redirect_uri": Self.redirectURI,
            ]
            let (status, data, _) = try await http.postFormRaw(Self.tokenEndpoint, headers: [:], form: form)
            if (200..<300).contains(status) {
                responseData = data
                break
            }
            lastStatus = status
            if status != 401 {
                throw ProviderFetchError.http(status: status)
            }
        }
        guard let data = responseData else {
            throw ProviderFetchError.http(status: lastStatus)
        }
        let decoded = try JSONDecoder().decode(TokenResponse.self, from: data)
        guard let refreshToken = decoded.refreshToken, !refreshToken.isEmpty else {
            throw GeminiAccounts.AddFailure.unidentified
        }
        let email = decoded.idToken.flatMap(Self.extractEmail(fromIDToken:))?.lowercased()
        guard let email, !email.isEmpty else {
            throw GeminiAccounts.AddFailure.unidentified
        }
        let ttl = max(60, TimeInterval(decoded.expiresIn ?? 3600))
        return TokenPair(
            accessToken: decoded.accessToken,
            refreshToken: refreshToken,
            email: email,
            expiresAt: Date().addingTimeInterval(ttl)
        )
    }

    static func extractEmail(fromIDToken jwt: String) -> String? {
        let parts = jwt.split(separator: ".")
        guard parts.count >= 2 else { return nil }
        var b64 = String(parts[1])
            .replacingOccurrences(of: "-", with: "+")
            .replacingOccurrences(of: "_", with: "/")
        let rem = b64.count % 4
        if rem > 0 { b64 += String(repeating: "=", count: 4 - rem) }
        guard let data = Data(base64Encoded: b64),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let email = obj["email"] as? String, !email.isEmpty else {
            return nil
        }
        return email
    }

    private struct TokenResponse: Decodable {
        let accessToken: String
        let refreshToken: String?
        let idToken: String?
        let expiresIn: Int?

        enum CodingKeys: String, CodingKey {
            case accessToken = "access_token"
            case refreshToken = "refresh_token"
            case idToken = "id_token"
            case expiresIn = "expires_in"
        }
    }
}

/// Keychain-backed OAuth store for one connected Antigravity account slot.
actor GeminiOAuthStore {
    static let service = "de.byte.pulse.gemini-oauth"

    struct StoredGrant: Codable, Sendable {
        var accessToken: String
        var refreshToken: String
        var email: String
        var expiresAt: Date
    }

    private let slot: String
    private let secrets: any SecretStore
    private let transport: any GeminiTransport
    private let oauthClients: [GeminiOAuthClient]?
    private var cached: StoredGrant?

    init(
        slot: String,
        secrets: any SecretStore = KeychainSecretStore(),
        transport: any GeminiTransport = GeminiURLSessionTransport(),
        oauthClients: [GeminiOAuthClient]? = nil
    ) {
        self.slot = slot
        self.secrets = secrets
        self.transport = transport
        self.oauthClients = oauthClients
    }

    func save(_ tokens: GeminiOAuthSignInClient.TokenPair) async throws {
        let grant = StoredGrant(
            accessToken: tokens.accessToken,
            refreshToken: tokens.refreshToken,
            email: tokens.email,
            expiresAt: tokens.expiresAt
        )
        let data = try JSONEncoder().encode(grant)
        guard let json = String(data: data, encoding: .utf8) else {
            throw ProviderFetchError.parsing(description: "GeminiOAuthStore encode failed")
        }
        try await secrets.write(service: Self.service, account: slot, secret: json)
        cached = grant
    }

    func forget() async {
        cached = nil
        try? await secrets.delete(service: Self.service, account: slot)
    }

    func hasGrant() async -> Bool {
        if cached != nil { return true }
        return (try? await secrets.exists(service: Self.service, account: slot)) ?? false
    }

    func loadValidAccessToken(now: Date = Date()) async throws -> (accessToken: String, email: String) {
        let grant = try await loadGrant()
        if grant.expiresAt.timeIntervalSince(now) > 60 {
            return (grant.accessToken, grant.email)
        }
        let refreshed = try await refresh(grant: grant, now: now)
        cached = refreshed
        if let data = try? JSONEncoder().encode(refreshed),
           let json = String(data: data, encoding: .utf8) {
            try? await secrets.write(service: Self.service, account: slot, secret: json)
        }
        return (refreshed.accessToken, refreshed.email)
    }

    private func loadGrant() async throws -> StoredGrant {
        if let cached { return cached }
        let raw = try await secrets.read(service: Self.service, account: slot)
        guard let data = raw.data(using: .utf8),
              let grant = try? JSONDecoder().decode(StoredGrant.self, from: data) else {
            throw ProviderFetchError.parsing(description: "GeminiOAuthStore decode failed")
        }
        cached = grant
        return grant
    }

    private func refresh(grant: StoredGrant, now: Date) async throws -> StoredGrant {
        let clients = oauthClients ?? GeminiOAuthClientLocator.discoverAll()
        guard !clients.isEmpty else {
            throw ProviderFetchError.notLoggedIn(hint: GeminiAccounts.disconnectedHint)
        }
        var lastError: Error = ProviderFetchError.notLoggedIn(hint: GeminiAccounts.disconnectedHint)
        for client in clients {
            let req = GeminiAuth.refreshRequest(refreshToken: grant.refreshToken, client: client)
            let (status, data) = try await transport.post(req)
            if (200..<300).contains(status),
               let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
               let newAccess = obj["access_token"] as? String, !newAccess.isEmpty {
                let ttl = (obj["expires_in"] as? Double) ?? Double(obj["expires_in"] as? Int ?? 3600)
                return StoredGrant(
                    accessToken: newAccess,
                    refreshToken: grant.refreshToken,
                    email: grant.email,
                    expiresAt: now.addingTimeInterval(max(60, ttl))
                )
            }
            lastError = ProviderFetchError.http(status: status)
        }
        throw lastError
    }
}

/// Manages extra Antigravity accounts beside the primary `agy` Keychain login.
actor GeminiAccounts {
    enum AddOutcome: Equatable, Sendable {
        case added(label: String?)
        case duplicate(label: String?)
    }

    enum AddFailure: Error, Equatable {
        case unidentified
        case missingOAuthClient
        case usageCheckFailed
        case slotCheckFailed
        case stillConnected
    }

    enum ReconnectOutcome: Equatable, Sendable {
        case reconnected(label: String?)
        case mismatch(label: String?)
    }

    static let disconnectedHint = "Disconnected - reconnect it in Settings > Accounts"

    private let index: GeminiAccountIndex
    private let secrets: any SecretStore
    private let primaryEmails: @Sendable () async -> Set<String>
    private let verifyAccessToken: @Sendable (String) async -> Bool
    private var stores: [String: GeminiOAuthStore] = [:]

    init(
        index: GeminiAccountIndex = GeminiAccountIndex(),
        secrets: any SecretStore = KeychainSecretStore(),
        primaryEmails: @escaping @Sendable () async -> Set<String> = { [] },
        verifyAccessToken: (@Sendable (String) async -> Bool)? = nil
    ) {
        self.index = index
        self.secrets = secrets
        self.primaryEmails = primaryEmails
        self.verifyAccessToken = verifyAccessToken ?? { accessToken in
            let api = GeminiQuotaAPI(transport: GeminiURLSessionTransport())
            return (try? await api.loadCodeAssist(token: accessToken)) != nil
        }
    }

    func entries() -> [GeminiAccountEntry] { index.load() }

    func isDisconnected(slot: String) -> Bool {
        index.load().first(where: { $0.slot == slot })?.disconnected ?? false
    }

    func store(for slot: String) -> GeminiOAuthStore {
        if let existing = stores[slot] { return existing }
        let s = GeminiOAuthStore(slot: slot, secrets: secrets)
        stores[slot] = s
        return s
    }

    func add(signIn: @Sendable () async throws -> GeminiOAuthSignInClient.TokenPair) async throws -> AddOutcome {
        let tokens = try await signIn()
        try Task.checkCancellation()
        let email = tokens.email.lowercased()
        let label = GeminiAuth.maskedEmail(email)
        let primaries = Set((await primaryEmails()).map { $0.lowercased() })
        let existing = index.load()
        if primaries.contains(email) || existing.contains(where: { $0.email.lowercased() == email }) {
            return .duplicate(label: label)
        }
        guard await verifyAccessToken(tokens.accessToken) else {
            throw AddFailure.usageCheckFailed
        }
        let slot = try await allocateSlot(for: email, existing: existing)
        try await store(for: slot).save(tokens)
        var updated = existing
        updated.append(GeminiAccountEntry(slot: slot, email: email, label: label))
        index.save(updated)
        return .added(label: label)
    }

    func reconnect(
        slot: String,
        signIn: @Sendable () async throws -> GeminiOAuthSignInClient.TokenPair
    ) async throws -> ReconnectOutcome {
        let tokens = try await signIn()
        try Task.checkCancellation()
        let email = tokens.email.lowercased()
        let label = GeminiAuth.maskedEmail(email)
        var all = index.load()
        guard let i = all.firstIndex(where: { $0.slot == slot }),
              all[i].email.lowercased() == email else {
            return .mismatch(label: label)
        }
        guard await verifyAccessToken(tokens.accessToken) else {
            throw AddFailure.usageCheckFailed
        }
        try await store(for: slot).save(tokens)
        all[i].disconnected = false
        all[i].label = label
        index.save(all)
        return .reconnected(label: label)
    }

    func disconnect(slot: String) async {
        await store(for: slot).forget()
        var all = index.load()
        guard let i = all.firstIndex(where: { $0.slot == slot }) else { return }
        all[i].disconnected = true
        index.save(all)
    }

    func remove(slot: String) async throws {
        var all = index.load()
        guard let i = all.firstIndex(where: { $0.slot == slot }) else { return }
        guard all[i].disconnected else { throw AddFailure.stillConnected }
        await store(for: slot).forget()
        stores.removeValue(forKey: slot)
        all.remove(at: i)
        index.save(all)
    }

    private func allocateSlot(for email: String, existing: [GeminiAccountEntry]) async throws -> String {
        let digest = SHA256.hash(data: Data(email.utf8))
        let hex = digest.prefix(4).map { String(format: "%02x", $0) }.joined()
        let base = "gemini-\(hex)"
        for suffix in 0..<10 {
            let candidate = suffix == 0 ? base : "\(base)-\(suffix)"
            if existing.contains(where: { $0.slot == candidate }) { continue }
            do {
                if try await secrets.exists(service: GeminiOAuthStore.service, account: candidate) {
                    continue
                }
                return candidate
            } catch {
                throw AddFailure.slotCheckFailed
            }
        }
        throw AddFailure.slotCheckFailed
    }
}

/// UsageProvider for one extra Antigravity account added via Settings > Accounts.
actor GeminiAccountProvider: UsageProvider {
    nonisolated let id: ProviderID
    nonisolated let descriptor: ProviderDescriptor

    private let slot: String
    private let accounts: GeminiAccounts
    private let api: GeminiQuotaAPI

    init(entry: GeminiAccountEntry, accounts: GeminiAccounts, transport: any GeminiTransport = GeminiURLSessionTransport()) {
        self.id = .geminiAccount(slot: entry.slot)
        self.slot = entry.slot
        self.accounts = accounts
        self.api = GeminiQuotaAPI(transport: transport)
        let suffix = entry.label.map { " \($0)" } ?? ""
        self.descriptor = ProviderDescriptor(
            id: .geminiAccount(slot: entry.slot),
            name: "Antigravity\(suffix)",
            shortCode: "AGY",
            appBundleID: nil,
            webURL: URL(string: "https://antigravity.google.com/u/1/")!,
            setupHint: GeminiAccounts.disconnectedHint
        )
    }

    static func make(entries: [GeminiAccountEntry], accounts: GeminiAccounts) -> [GeminiAccountProvider] {
        entries.map { GeminiAccountProvider(entry: $0, accounts: accounts) }
    }

    func probeConnection() async -> ProviderConnection {
        if await accounts.isDisconnected(slot: slot) {
            return .notConnected(hint: GeminiAccounts.disconnectedHint)
        }
        let store = await accounts.store(for: slot)
        return await store.hasGrant() ? .available : .notConnected(hint: GeminiAccounts.disconnectedHint)
    }

    func fetch() async throws -> UsageSnapshot {
        if await accounts.isDisconnected(slot: slot) {
            throw ProviderFetchError.notLoggedIn(hint: GeminiAccounts.disconnectedHint)
        }
        let store = await accounts.store(for: slot)
        let (accessToken, email) = try await store.loadValidAccessToken()
        let assist = try await api.loadCodeAssist(token: accessToken)

        var snapshot = UsageSnapshot(providerID: id)
        snapshot.plan = assist.paidTierName ?? GeminiQuotaAPI.tierLabel(id: assist.tierID, isWorkspace: false)
        snapshot.accountLabel = GeminiAuth.maskedEmail(email)

        guard let project = assist.project else {
            snapshot.statusNotes.append("No project provisioned yet — run an Antigravity prompt first")
            return snapshot
        }

        let buckets = try await api.retrieveUserQuota(token: accessToken, project: project)
        var modelWindows = GeminiQuotaAPI.quotaWindows(from: buckets)
        guard !modelWindows.isEmpty else {
            snapshot.statusNotes.append("No quota data yet")
            return snapshot
        }

        let worst = modelWindows.removeFirst()
        snapshot.primary = LimitWindow(
            id: "session",
            title: "5-Hour Session",
            systemImage: "gauge",
            utilization: worst.utilization,
            resetsAt: worst.resetsAt,
            windowDuration: worst.windowDuration,
            detail: worst.title
        )
        snapshot.extraWindows = modelWindows
        return snapshot
    }
}
