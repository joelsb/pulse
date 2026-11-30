import Foundation

/// Minimal HTTP transport for Grok auth & billing so tests inject stubs
/// without URLProtocol ceremony.
protocol GrokTransport: Sendable {
    func data(for request: URLRequest) async throws -> (Data, Int)
}

struct GrokURLSessionTransport: GrokTransport {
    let session: URLSession

    init(session: URLSession = .shared) {
        self.session = session
    }

    func data(for request: URLRequest) async throws -> (Data, Int) {
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw ProviderFetchError.network(description: "Non-HTTP response from Grok")
        }
        return (data, http.statusCode)
    }
}

/// Reads Grok CLI (`grok`) credentials from `~/.grok/auth.json` (read-only so
/// Pulse never races with `grok`'s own lockfile). Refreshes expired OIDC access
/// tokens in memory via `<oidc_issuer>/oauth2/token`.
actor GrokAuth {
    struct Credentials: Sendable, Equatable {
        var accessToken: String
        var email: String?
        var expiresAt: Date?
        var refreshToken: String?
        var oidcIssuer: String?
        var oidcClientID: String?
    }

    private let authFileURL: URL
    private let transport: any GrokTransport
    private let setupHint: String
    private var cachedToken: String?
    private var cachedExpiry: Date?

    init(
        grokDirectory: URL = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".grok"),
        transport: any GrokTransport = GrokURLSessionTransport(),
        setupHint: String = "Run `grok login` to start tracking."
    ) {
        self.authFileURL = grokDirectory.appendingPathComponent("auth.json")
        self.transport = transport
        self.setupHint = setupHint
    }

    func probe() -> ProviderConnection {
        guard let data = try? Data(contentsOf: authFileURL),
              (try? Self.parseAuthJSON(data)) != nil
        else {
            return .notConnected(hint: setupHint)
        }
        return .available
    }

    func accountLabel() -> String? {
        guard let data = try? Data(contentsOf: authFileURL),
              let cred = try? Self.parseAuthJSON(data)
        else { return nil }
        return cred.email
    }

    func invalidate() {
        cachedToken = nil
        cachedExpiry = nil
    }

    func accessToken() async throws -> String {
        let now = Date()
        if let token = cachedToken, let expiry = cachedExpiry, expiry.timeIntervalSince(now) > 60 {
            return token
        }

        let data: Data
        do {
            data = try Data(contentsOf: authFileURL)
        } catch {
            throw ProviderFetchError.notLoggedIn(hint: setupHint)
        }

        let cred = try Self.parseAuthJSON(data)
        if let expiry = cred.expiresAt, expiry.timeIntervalSince(now) <= 60 {
            return try await refresh(cred)
        }

        cachedToken = cred.accessToken
        cachedExpiry = cred.expiresAt ?? now.addingTimeInterval(300)
        return cred.accessToken
    }

    private func refresh(_ cred: Credentials) async throws -> String {
        guard let refreshToken = cred.refreshToken, !refreshToken.isEmpty,
              let issuer = cred.oidcIssuer, !issuer.isEmpty,
              let clientID = cred.oidcClientID, !clientID.isEmpty,
              let tokenURL = URL(string: issuer.trimmingCharacters(in: CharacterSet(charactersIn: "/")) + "/oauth2/token")
        else {
            throw ProviderFetchError.unauthorized
        }

        var req = URLRequest(url: tokenURL)
        req.httpMethod = "POST"
        req.timeoutInterval = 15
        req.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        var comps = URLComponents()
        comps.queryItems = [
            URLQueryItem(name: "grant_type", value: "refresh_token"),
            URLQueryItem(name: "refresh_token", value: refreshToken),
            URLQueryItem(name: "client_id", value: clientID),
        ]
        req.httpBody = comps.percentEncodedQuery?.data(using: .utf8)

        let (data, status) = try await transport.data(for: req)
        guard status == 200,
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let newToken = json["access_token"] as? String, !newToken.isEmpty
        else {
            throw ProviderFetchError.unauthorized
        }

        let expiresIn = (json["expires_in"] as? Double) ?? Double(json["expires_in"] as? Int ?? 3600)
        cachedToken = newToken
        cachedExpiry = Date().addingTimeInterval(max(60, expiresIn))
        return newToken
    }

    static func parseAuthJSON(_ data: Data) throws -> Credentials {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw ProviderFetchError.notLoggedIn(hint: "Invalid ~/.grok/auth.json")
        }

        let entries: [(String, [String: Any])] = root.compactMap { key, val in
            guard let dict = val as? [String: Any],
                  let token = dict["key"] as? String, !token.isEmpty
            else { return nil }
            return (key, dict)
        }

        guard let chosen = entries.first(where: { ($0.1["auth_mode"] as? String) == "oidc" }) ?? entries.first else {
            throw ProviderFetchError.notLoggedIn(hint: "Run `grok login` to start tracking.")
        }

        let dict = chosen.1
        return Credentials(
            accessToken: dict["key"] as! String,
            email: (dict["email"] as? String).flatMap { $0.isEmpty ? nil : $0 },
            expiresAt: (dict["expires_at"] as? String).flatMap(GrokBillingAPI.parseISO),
            refreshToken: dict["refresh_token"] as? String,
            oidcIssuer: dict["oidc_issuer"] as? String,
            oidcClientID: dict["oidc_client_id"] as? String
        )
    }
}
