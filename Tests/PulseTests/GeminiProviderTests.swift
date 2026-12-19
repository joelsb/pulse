import Foundation
import Testing
@testable import Pulse

// MARK: - Test helpers

private struct GeminiStubTransport: GeminiTransport {
    var status: Int = 200
    var body: Data = Data()

    func post(_ request: URLRequest) async throws -> (status: Int, body: Data) {
        (status, body)
    }
}

private struct GeminiRoutingTransport: GeminiTransport {
    var routes: [String: (status: Int, body: Data)]

    func post(_ request: URLRequest) async throws -> (status: Int, body: Data) {
        let url = request.url?.absoluteString ?? ""
        guard let match = routes.first(where: { url.contains($0.key) })?.value else {
            throw ProviderFetchError.network(description: "unrouted request in test")
        }
        return match
    }
}

private actor GeminiCallCounter {
    private(set) var count = 0
    func increment() { count += 1 }
}

private struct GeminiCountingTransport: GeminiTransport {
    let counter: GeminiCallCounter
    var status: Int = 200
    var body: Data = Data()

    func post(_ request: URLRequest) async throws -> (status: Int, body: Data) {
        await counter.increment()
        return (status, body)
    }
}

/// Transport that rejects a specific client_id with `invalid_client` and
/// succeeds for the matching client_id, proving multi-candidate fallback.
private struct GeminiCandidateTransport: GeminiTransport {
    let validClientID: String
    let validClientSecret: String
    let counter: GeminiCallCounter

    func post(_ request: URLRequest) async throws -> (status: Int, body: Data) {
        await counter.increment()
        let body = request.httpBody.flatMap { String(data: $0, encoding: .utf8) } ?? ""
        if body.contains("client_id=\(validClientID)") && body.contains("client_secret=\(validClientSecret)") {
            return (200, Data(#"{"access_token":"refreshed-ok","expires_in":3600,"token_type":"Bearer"}"#.utf8))
        }
        return (401, Data(#"{"error":"invalid_client","error_description":"The provided client secret is invalid."}"#.utf8))
    }
}

/// Encodes a JSON string in zalando/go-keyring's macOS format.
private func goKeyringBase64(_ json: String) -> String {
    "go-keyring-base64:" + Data(json.utf8).base64EncodedString()
}

private let farFutureISO = "2100-01-01T00:00:00Z"

private func makeAgyPayload(
    accessToken: String? = "at-live",
    refreshToken: String? = "rt-live",
    expiry: String? = farFutureISO,
    email: String? = "developer@example.com",
    authMethod: String? = "consumer",
    wrapped: Bool = true
) -> String {
    var token: [String: Any] = ["token_type": "Bearer"]
    if let accessToken { token["access_token"] = accessToken }
    if let refreshToken { token["refresh_token"] = refreshToken }
    if let expiry { token["expiry"] = expiry }
    var root: [String: Any] = ["token": token]
    if let email { root["id_token_email"] = email }
    if let authMethod { root["auth_method"] = authMethod }
    let data = try! JSONSerialization.data(withJSONObject: root)
    let json = String(decoding: data, as: UTF8.self)
    return wrapped ? goKeyringBase64(json) : json
}

/// Fixture OAuth clients built by concatenation so no literal resembles a real
/// Google credential (GitHub push protection scans tests too).
let fakeOAuthClient = GeminiOAuthClient(
    clientID: "123456789012-" + String(repeating: "a", count: 24) + ".apps." + "googleusercontent.com",
    clientSecret: "GOCSPX" + "-" + String(repeating: "B", count: 28)
)

let fakeWrongOAuthClient = GeminiOAuthClient(
    clientID: "999999999999-" + String(repeating: "z", count: 24) + ".apps." + "googleusercontent.com",
    clientSecret: "GOCSPX" + "-" + String(repeating: "Z", count: 28)
)

// MARK: - Credentials

@Suite("GeminiCredentials")
struct GeminiCredentialsTests {
    @Test func decodesGoKeyringBase64Payload() {
        let raw = makeAgyPayload(
            accessToken: "at-1",
            refreshToken: "rt-1",
            expiry: "2026-11-30T17:52:40.661757Z",
            email: "joel@gmail.com",
            authMethod: "consumer",
            wrapped: true
        )
        let creds = GeminiAuth.parseKeychainPayload(raw)
        #expect(creds?.accessToken == "at-1")
        #expect(creds?.refreshToken == "rt-1")
        #expect(creds?.email == "joel@gmail.com")
        #expect(creds?.authMethod == "consumer")
        #expect(creds?.expiry != nil)
    }

    @Test func decodesUnwrappedJSONPayload() {
        let raw = makeAgyPayload(accessToken: "at-2", refreshToken: "rt-2", expiry: farFutureISO, wrapped: false)
        let creds = GeminiAuth.parseKeychainPayload(raw)
        #expect(creds?.accessToken == "at-2")
        #expect(creds?.refreshToken == "rt-2")
    }

    @Test func garbageIsNil() {
        #expect(GeminiAuth.parseKeychainPayload("not json") == nil)
        #expect(GeminiAuth.parseKeychainPayload("go-keyring-base64:%%%") == nil)
        #expect(GeminiAuth.parseKeychainPayload("[1,2]") == nil)
    }

    @Test func freshnessUsesSixtySecondLeeway() {
        let expiry = Date(timeIntervalSince1970: 2_000_000_000)
        var creds = GeminiAuth.Credentials(
            accessToken: "at", refreshToken: "rt", expiry: expiry, email: nil, authMethod: nil
        )
        #expect(creds.isFresh(now: expiry.addingTimeInterval(-61)))
        #expect(!creds.isFresh(now: expiry.addingTimeInterval(-60)))
        #expect(!creds.isFresh(now: expiry.addingTimeInterval(-30)))
        #expect(!creds.isFresh(now: expiry.addingTimeInterval(10)))

        creds.accessToken = ""
        #expect(!creds.isFresh(now: expiry.addingTimeInterval(-3600)))
        creds.accessToken = "at"
        creds.expiry = nil
        #expect(!creds.isFresh(now: expiry.addingTimeInterval(-3600)))
    }
}

// MARK: - Probe

@Suite("GeminiProbe")
struct GeminiProbeTests {
    @Test func signedInCLIWithoutLegacyKeychain() async throws {
        let provider = GeminiProvider(
            keychainExists: { false },
            readKeychain: { throw KeychainReader.Failure.itemNotFound },
            cliAvailable: { true },
            fetchUsageSummary: {
                "Gemini Models\tWeekly Limit Remaining\t76%\t2026-12-22T09:54:00Z\nGemini Models\tFive Hour Limit Remaining\t62%\t2026-12-20T02:43:38Z\nClaude and GPT models\tWeekly Limit Remaining\t100%\t"
            }
        )
        #expect(await provider.probeConnection() == .available)
        let snapshot = try await provider.fetch()
        #expect(snapshot.primary?.utilization == 38)
        #expect(snapshot.secondary?.utilization == 24)
        #expect(snapshot.extraWindows.first?.utilization == 0)
    }

    @Test func notConnectedWhenCLIAndKeychainMissing() async {
        let provider = GeminiProvider(
            transport: GeminiStubTransport(),
            keychainExists: { false },
            readKeychain: { throw KeychainReader.Failure.itemNotFound },
            cliAvailable: { false },
            fetchUsageSummary: { nil }
        )
        let connection = await provider.probeConnection()
        #expect(connection == .notConnected(hint: "Run `agy` and sign in with Google to start tracking."))
    }

    @Test func availableWhenKeychainItemExists() async {
        let provider = GeminiProvider(
            transport: GeminiStubTransport(),
            keychainExists: { true },
            readKeychain: { makeAgyPayload() },
            cliAvailable: { false },
            fetchUsageSummary: { nil }
        )
        #expect(await provider.probeConnection() == .available)
    }
}

// MARK: - Bucket math

@Suite("GeminiQuotaMath")
struct GeminiQuotaMathTests {
    @Test func keepsLowestFractionPerModelAndSortsWorstFirst() {
        let buckets = [
            GeminiQuotaAPI.QuotaBucket(remainingFraction: 0.8, resetTime: "2026-01-01T00:00:00Z", tokenType: "output", modelId: "gemini-2.5-pro"),
            GeminiQuotaAPI.QuotaBucket(remainingFraction: 0.4, resetTime: "2026-01-01T00:00:00Z", tokenType: "input", modelId: "gemini-2.5-pro"),
            GeminiQuotaAPI.QuotaBucket(remainingAmount: "900", remainingFraction: 0.9, resetTime: "2026-01-01T01:00:00Z", modelId: "gemini-2.5-flash"),
        ]
        let windows = GeminiQuotaAPI.quotaWindows(from: buckets)
        #expect(windows.count == 2)
        #expect(windows[0].id == "quota.gemini-2.5-pro")
        #expect(abs(windows[0].utilization - 60) < 0.0001)
        #expect(windows[0].title == "gemini-2.5-pro")
        #expect(windows[0].systemImage == "sparkle")
        #expect(windows[0].windowDuration == TimeInterval(5 * 3600))
        #expect(windows[0].resetsAt == Date(timeIntervalSince1970: 1_767_225_600))
        #expect(windows[1].id == "quota.gemini-2.5-flash")
        #expect(abs(windows[1].utilization - 10) < 0.0001)
    }

    @Test func skipsBucketsWithoutModelOrFractionAndInternalPlaceholders() {
        let buckets = [
            GeminiQuotaAPI.QuotaBucket(remainingFraction: 0.5),
            GeminiQuotaAPI.QuotaBucket(resetTime: "2026-01-01T00:00:00Z", modelId: "gemini-2.5-pro"),
            GeminiQuotaAPI.QuotaBucket(remainingFraction: 1.0, modelId: "chat_20706"),
            GeminiQuotaAPI.QuotaBucket(remainingFraction: 1.0, modelId: "tab_flash_lite_preview"),
        ]
        #expect(GeminiQuotaAPI.quotaWindows(from: buckets).isEmpty)
    }

    @Test func clampsOutOfRangeFractions() {
        let windows = GeminiQuotaAPI.quotaWindows(from: [
            GeminiQuotaAPI.QuotaBucket(remainingFraction: 1.2, modelId: "a"),
            GeminiQuotaAPI.QuotaBucket(remainingFraction: -0.2, modelId: "b"),
        ])
        #expect(windows.count == 2)
        #expect(windows[0].id == "quota.b")
        #expect(windows[0].utilization == 100)
        #expect(windows[1].id == "quota.a")
        #expect(windows[1].utilization == 0)
    }

    @Test func parsesISOResetTimes() {
        #expect(GeminiQuotaAPI.parseISO("2026-01-01T00:00:00Z") == Date(timeIntervalSince1970: 1_767_225_600))
        #expect(GeminiQuotaAPI.parseISO("2026-01-01T00:00:00.500Z") == Date(timeIntervalSince1970: 1_767_225_600.5))
        #expect(GeminiQuotaAPI.parseISO("2026-01-01T01:00:00+00:00") == Date(timeIntervalSince1970: 1_767_225_600 + 3600))
        #expect(GeminiQuotaAPI.parseISO("yesterday") == nil)
    }
}

// MARK: - Tier & Account labels

@Suite("GeminiTierAndAccount")
struct GeminiTierAndAccountTests {
    @Test func mapsKnownTiers() {
        #expect(GeminiQuotaAPI.tierLabel(id: "free-tier", isWorkspace: false) == "Free")
        #expect(GeminiQuotaAPI.tierLabel(id: "standard-tier", isWorkspace: false) == "Paid")
        #expect(GeminiQuotaAPI.tierLabel(id: "legacy-tier", isWorkspace: false) == "Legacy")
        #expect(GeminiQuotaAPI.tierLabel(id: nil, isWorkspace: false) == nil)
        #expect(GeminiQuotaAPI.tierLabel(id: "enterprise-tier", isWorkspace: false) == "Enterprise Tier")
    }

    @Test func masksEmails() {
        #expect(GeminiAuth.maskedEmail("christian@example.com") == "ch…@example.com")
        #expect(GeminiAuth.maskedEmail("ab@x.de") == "ab…@x.de")
        #expect(GeminiAuth.maskedEmail("a@x.de") == "a…@x.de")
        #expect(GeminiAuth.maskedEmail("@x.de") == nil)
        #expect(GeminiAuth.maskedEmail("no-at-sign") == nil)
        #expect(GeminiAuth.maskedEmail("dangling@") == nil)
    }
}

// MARK: - Token refresh & OAuth client extraction

@Suite("GeminiRefresh")
struct GeminiRefreshTests {
    @Test func refreshBodyIsExactFormEncoding() {
        let body = GeminiAuth.refreshRequestBody(refreshToken: "1//a+b/c=d", client: fakeOAuthClient)
        #expect(body == "grant_type=refresh_token"
            + "&refresh_token=1%2F%2Fa%2Bb%2Fc%3Dd"
            + "&client_id=\(fakeOAuthClient.clientID)"
            + "&client_secret=\(fakeOAuthClient.clientSecret)")
    }

    @Test func locatorExtractsExactLengthBoundedConstantsFromConcatenatedBinaryStrings() {
        // Go binaries pool string literals without null terminators, so a greedy
        // regex would swallow trailing ASCII after the 28-char GOCSPX secret.
        let source = "prefix\(fakeOAuthClient.clientID)NextSymbol"
            + "other\(fakeOAuthClient.clientSecret)TrailingGoString"
        let clients = GeminiOAuthClientLocator.extractAll(fromSource: source)
        #expect(clients == [fakeOAuthClient])
        #expect(GeminiOAuthClientLocator.extractAll(fromSource: "no credentials here").isEmpty)
    }

    @Test func usesStoredTokenWhileFresh() async throws {
        let auth = GeminiAuth(
            transport: GeminiRoutingTransport(routes: [:]),
            setupHint: "setup",
            keychainExists: { true },
            readKeychain: { makeAgyPayload(accessToken: "at-live", expiry: farFutureISO) },
            oauthClients: [fakeOAuthClient]
        )
        #expect(try await auth.accessToken() == "at-live")
    }

    @Test func triesCandidateOAuthClientsUntilMatchAndCachesInMemory() async throws {
        let counter = GeminiCallCounter()
        let transport = GeminiCandidateTransport(
            validClientID: fakeOAuthClient.clientID,
            validClientSecret: fakeOAuthClient.clientSecret,
            counter: counter
        )
        let auth = GeminiAuth(
            transport: transport,
            setupHint: "setup",
            keychainExists: { true },
            readKeychain: { makeAgyPayload(accessToken: "stale", refreshToken: "rt", expiry: "2020-01-01T00:00:00Z") },
            oauthClients: [fakeWrongOAuthClient, fakeOAuthClient]
        )
        #expect(try await auth.accessToken() == "refreshed-ok")
        #expect(try await auth.accessToken() == "refreshed-ok")
        // 1st attempt rejected (wrong client), 2nd succeeded, 3rd served from cache.
        #expect(await counter.count == 2)
    }

    @Test func invalidGrantMapsToNotLoggedIn() async throws {
        let transport = GeminiStubTransport(status: 400, body: Data(#"{"error":"invalid_grant"}"#.utf8))
        let auth = GeminiAuth(
            transport: transport,
            setupHint: "setup",
            keychainExists: { true },
            readKeychain: { makeAgyPayload(accessToken: "stale", refreshToken: "rt", expiry: "2020-01-01T00:00:00Z") },
            oauthClients: [fakeOAuthClient]
        )
        await #expect(throws: ProviderFetchError.notLoggedIn(hint: "Sign in again with `agy`")) {
            _ = try await auth.accessToken()
        }
    }

    @Test func otherRefreshFailuresMapToHTTP() async throws {
        let transport = GeminiStubTransport(status: 500, body: Data())
        let auth = GeminiAuth(
            transport: transport,
            setupHint: "setup",
            keychainExists: { true },
            readKeychain: { makeAgyPayload(accessToken: "stale", refreshToken: "rt", expiry: "2020-01-01T00:00:00Z") },
            oauthClients: [fakeOAuthClient]
        )
        await #expect(throws: ProviderFetchError.http(status: 500)) {
            _ = try await auth.accessToken()
        }
    }

    @Test func missingRefreshTokenWithStaleAccessTokenSignalsSignIn() async throws {
        let auth = GeminiAuth(
            transport: GeminiStubTransport(),
            setupHint: "setup",
            keychainExists: { true },
            readKeychain: { makeAgyPayload(accessToken: "stale", refreshToken: nil, expiry: "2020-01-01T00:00:00Z") },
            oauthClients: [fakeOAuthClient]
        )
        await #expect(throws: ProviderFetchError.notLoggedIn(hint: "Sign in again with `agy`")) {
            _ = try await auth.accessToken()
        }
    }
}

// MARK: - RPC response decoding

@Suite("GeminiAPIDecoding")
struct GeminiAPIDecodingTests {
    @Test func usesDailyCloudcodeHost() {
        #expect(GeminiQuotaAPI.loadCodeAssistURL.host == "daily-cloudcode-pa.googleapis.com")
        #expect(GeminiQuotaAPI.retrieveUserQuotaURL.host == "daily-cloudcode-pa.googleapis.com")
    }

    @Test func parsesLoadCodeAssistPrefersPaidTierName() {
        let json = """
        {"currentTier":{"id":"free-tier","name":"Antigravity"},
         "paidTier":{"id":"g1-pro-tier","name":"Google AI Pro"},
         "cloudaicompanionProject":"proj-1"}
        """
        let parsed = GeminiQuotaAPI.parseLoadCodeAssist(Data(json.utf8))
        #expect(parsed == GeminiQuotaAPI.LoadCodeAssist(tierID: "free-tier", paidTierName: "Google AI Pro", project: "proj-1"))
    }

    @Test func parsesLoadCodeAssistWithObjectProject() {
        let byID = GeminiQuotaAPI.parseLoadCodeAssist(Data(#"{"cloudaicompanionProject":{"id":"proj-2","name":"x"}}"#.utf8))
        #expect(byID.project == "proj-2")
        let byProjectId = GeminiQuotaAPI.parseLoadCodeAssist(Data(#"{"cloudaicompanionProject":{"projectId":"proj-3"}}"#.utf8))
        #expect(byProjectId.project == "proj-3")
    }

    @Test func parsesQuotaBucketsLossily() {
        let json = """
        {"buckets":[
          {"remainingAmount":"950","remainingFraction":0.95,"resetTime":"2026-01-01T00:00:00Z","tokenType":"WTUS","modelId":"gemini-2.5-pro"},
          {"remainingFraction":"0.5","modelId":"m2"},
          {"remainingFraction":{"bad":true},"modelId":"m3"},
          42
        ]}
        """
        let buckets = GeminiQuotaAPI.parseQuotaBuckets(Data(json.utf8))
        #expect(buckets.count == 3)
        #expect(buckets[0].remainingFraction == 0.95)
        #expect(buckets[1].remainingFraction == 0.5)
        #expect(buckets[2].remainingFraction == nil)
    }
}

// MARK: - Full fetch through the provider

@Suite("GeminiFetch")
struct GeminiFetchTests {
    @Test func assemblesQuotaSnapshotFromAgyKeychain() async throws {
        let load = """
        {"currentTier":{"id":"free-tier","name":"Antigravity"},
         "paidTier":{"id":"g1-pro-tier","name":"Google AI Pro"},
         "cloudaicompanionProject":"proj-1"}
        """
        let quota = """
        {"buckets":[
          {"remainingFraction":0.4,"resetTime":"2026-01-01T00:00:00Z","tokenType":"WTUS","modelId":"gemini-4-hydrogen-sonar"},
          {"remainingFraction":0.9,"resetTime":"2026-01-01T01:00:00Z","tokenType":"WTUS","modelId":"gemini-2.5-flash"}
        ]}
        """
        let provider = GeminiProvider(
            transport: GeminiRoutingTransport(routes: [
                "daily-cloudcode-pa.googleapis.com/v1internal:loadCodeAssist": (200, Data(load.utf8)),
                "daily-cloudcode-pa.googleapis.com/v1internal:retrieveUserQuota": (200, Data(quota.utf8)),
            ]),
            keychainExists: { true },
            readKeychain: { makeAgyPayload(email: "developer@example.com") },
            cliAvailable: { false },
            fetchUsageSummary: { nil }
        )

        let snapshot = try await provider.fetch()
        #expect(snapshot.plan == "Google AI Pro")
        #expect(snapshot.accountLabel == "de…@example.com")
        #expect(snapshot.primary?.id == "quota")
        #expect(snapshot.primary?.title == "Quota")
        #expect(snapshot.primary?.systemImage == "gauge")
        #expect(snapshot.primary?.detail == "gemini-4-hydrogen-sonar")
        #expect(abs((snapshot.primary?.utilization ?? 0) - 60) < 0.0001)
        #expect(snapshot.primary?.resetsAt == Date(timeIntervalSince1970: 1_767_225_600))
        #expect(snapshot.primary?.windowDuration == TimeInterval(5 * 3600))
        #expect(snapshot.extraWindows.count == 1)
        #expect(snapshot.extraWindows[0].id == "quota.gemini-2.5-flash")
        #expect(snapshot.tokens == nil)
        #expect(snapshot.dailyUsage.isEmpty)
        #expect(snapshot.statusNotes.isEmpty)
    }

    @Test func missingProjectShortCircuitsWithStatusNote() async throws {
        let provider = GeminiProvider(
            transport: GeminiRoutingTransport(routes: [
                ":loadCodeAssist": (200, Data(#"{"currentTier":{"id":"free-tier"}}"#.utf8)),
            ]),
            keychainExists: { true },
            readKeychain: { makeAgyPayload() },
            cliAvailable: { false },
            fetchUsageSummary: { nil }
        )
        let snapshot = try await provider.fetch()
        #expect(snapshot.plan == "Free")
        #expect(snapshot.primary == nil)
        #expect(snapshot.statusNotes == ["No project provisioned yet — run an Antigravity prompt first"])
    }

    @Test func sunsetStatusesMapToDataUnavailable() async throws {
        for status in [403, 404] {
            let provider = GeminiProvider(
                transport: GeminiRoutingTransport(routes: [
                    ":loadCodeAssist": (200, Data(#"{"cloudaicompanionProject":"p"}"#.utf8)),
                    ":retrieveUserQuota": (status, Data("{}".utf8)),
                ]),
                keychainExists: { true },
                readKeychain: { makeAgyPayload() },
                cliAvailable: { false },
                fetchUsageSummary: { nil }
            )
            await #expect(throws: ProviderFetchError.dataUnavailable(description: "Gemini quota API unavailable for this account")) {
                _ = try await provider.fetch()
            }
        }
    }

    @Test func unauthorizedRPCStaysUnauthorized() async throws {
        let provider = GeminiProvider(
            transport: GeminiRoutingTransport(routes: [
                ":loadCodeAssist": (401, Data("{}".utf8)),
            ]),
            keychainExists: { true },
            readKeychain: { makeAgyPayload() },
            cliAvailable: { false },
            fetchUsageSummary: { nil }
        )
        await #expect(throws: ProviderFetchError.unauthorized) {
            _ = try await provider.fetch()
        }
    }

    @Test func usageSummaryPopulatesPrimary5hAndSecondaryWeeklyAndDropsEpochReset() async throws {
        let tsv = """
        Gemini Models\tWeekly Limit Remaining\t82%\t2026-12-07T12:43:40Z
        Gemini Models\tFive Hour Limit Remaining\t51%\t2026-11-30T22:43:40Z
        Claude and GPT models\tWeekly Limit Remaining\t100%\t1970-01-01T00:00:00Z
        Claude and GPT models\tFive Hour Limit Remaining\t100%\t1970-01-01T00:00:00Z
        """
        let provider = GeminiProvider(
            transport: GeminiRoutingTransport(routes: [
                ":loadCodeAssist": (200, Data(#"{"paidTier":{"name":"Google AI Pro"},"cloudaicompanionProject":"p"}"#.utf8)),
                ":retrieveUserQuota": (200, Data(#"{"buckets":[{"modelId":"gemini-2.5-flash","remainingFraction":0.51,"resetTime":"2026-11-30T22:43:40Z"}]}"#.utf8)),
            ]),
            keychainExists: { true },
            readKeychain: { makeAgyPayload() },
            fetchUsageSummary: { tsv }
        )
        let snapshot = try await provider.fetch()
        #expect(snapshot.primary?.title == "5-Hour Session")
        #expect(snapshot.primary?.utilization == 49)
        #expect(snapshot.primary?.windowDuration == 5 * 3600)
        #expect(snapshot.secondary?.title == "Weekly")
        #expect(snapshot.secondary?.utilization == 18)
        #expect(snapshot.secondary?.windowDuration == 7 * 24 * 3600)
        #expect(snapshot.secondary?.resetsAt != nil)
        let claudeWeekly = snapshot.extraWindows.first { $0.id == "summary.claude-and-gpt-models.weekly" }
        #expect(claudeWeekly?.utilization == 0)
        #expect(claudeWeekly?.resetsAt == nil)
    }
}
