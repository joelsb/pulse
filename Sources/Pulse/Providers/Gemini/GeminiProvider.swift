import Foundation

/// Gemini / Antigravity quota via Google's `daily-cloudcode-pa` private API,
/// authenticated with Antigravity CLI's (`agy`) Keychain session.
/// Quota-only by design: exposes per-model rolling 5h quotas, plan, and account.
actor GeminiProvider: UsageProvider {
    private static let setupHintText = "Run `agy` and sign in with Google to start tracking."

    nonisolated let id: ProviderID = .gemini
    nonisolated let descriptor = ProviderDescriptor(
        id: .gemini,
        name: "Antigravity",
        shortCode: "AGY",
        appBundleID: nil,
        webURL: URL(string: "https://antigravity.google.com/u/1/")!,
        setupHint: GeminiProvider.setupHintText
    )

    private let auth: GeminiAuth
    private let api: GeminiQuotaAPI
    private let fetchUsageSummary: @Sendable () async -> String?

    init(
        transport: any GeminiTransport = GeminiURLSessionTransport(),
        keychainExists: (@Sendable () async -> Bool)? = nil,
        readKeychain: (@Sendable () async throws -> String)? = nil,
        oauthClients: [GeminiOAuthClient]? = nil,
        fetchUsageSummary: (@Sendable () async -> String?)? = nil
    ) {
        self.auth = GeminiAuth(
            transport: transport,
            setupHint: GeminiProvider.setupHintText,
            keychainExists: keychainExists,
            readKeychain: readKeychain,
            oauthClients: oauthClients
        )
        self.api = GeminiQuotaAPI(transport: transport)
        self.fetchUsageSummary = fetchUsageSummary ?? Self.defaultFetchUsageSummary
    }

    func probeConnection() async -> ProviderConnection {
        await auth.probe()
    }

    func fetch() async throws -> UsageSnapshot {
        do {
            return try await fetchOnce()
        } catch ProviderFetchError.unauthorized {
            await auth.invalidate()
            return try await fetchOnce()
        }
    }

    private func fetchOnce() async throws -> UsageSnapshot {
        let token = try await auth.accessToken()
        let assist = try await api.loadCodeAssist(token: token)

        var snapshot = UsageSnapshot(providerID: .gemini)
        snapshot.plan = assist.paidTierName ?? GeminiQuotaAPI.tierLabel(id: assist.tierID, isWorkspace: false)
        snapshot.accountLabel = await auth.accountLabel()

        guard let project = assist.project else {
            snapshot.statusNotes.append("No project provisioned yet — run an Antigravity prompt first")
            return snapshot
        }

        async let bucketsTask = api.retrieveUserQuota(token: token, project: project)
        async let summaryTask = fetchUsageSummary()

        let buckets = try await bucketsTask
        let summaryOutput = await summaryTask
        let summary = summaryOutput.map { GeminiQuotaAPI.summaryWindows(from: GeminiQuotaAPI.parseUsageSummary($0)) }
        var modelWindows = GeminiQuotaAPI.quotaWindows(from: buckets)

        if let summary, summary.primary != nil || summary.secondary != nil {
            snapshot.primary = summary.primary ?? modelWindows.first.map {
                LimitWindow(
                    id: "session",
                    title: "5-Hour Session",
                    systemImage: "gauge",
                    utilization: $0.utilization,
                    resetsAt: $0.resetsAt,
                    windowDuration: $0.windowDuration,
                    detail: $0.title
                )
            }
            snapshot.secondary = summary.secondary
            snapshot.extraWindows = summary.extras + modelWindows
            return snapshot
        }

        guard !modelWindows.isEmpty else {
            snapshot.statusNotes.append("No quota data yet")
            return snapshot
        }

        let worst = modelWindows.removeFirst()
        snapshot.primary = LimitWindow(
            id: "quota",
            title: "Quota",
            systemImage: "gauge",
            utilization: worst.utilization,
            resetsAt: worst.resetsAt,
            windowDuration: worst.windowDuration,
            detail: worst.title
        )
        snapshot.extraWindows = modelWindows
        return snapshot
    }

    /// Runs `agy -p /usage` (a local slash command that prints TSV rows for
    /// Gemini Models and Claude/GPT Weekly + 5-Hour limits) with a 10s timeout.
    /// Returns nil on failure so `fetchOnce` falls back cleanly to per-model buckets.
    private static func defaultFetchUsageSummary() async -> String? {
        let fm = FileManager.default
        guard let binary = GeminiOAuthClientLocator.candidateBinaries(fileManager: fm).first(where: { fm.isExecutableFile(atPath: $0.path) }) else {
            return nil
        }

        return await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .utility).async {
                let proc = Process()
                proc.executableURL = binary
                proc.arguments = ["-p", "/usage"]
                let out = Pipe()
                proc.standardOutput = out
                proc.standardError = FileHandle.nullDevice

                let box = OnceBox(continuation)
                let timer = DispatchSource.makeTimerSource(queue: .global(qos: .utility))
                timer.schedule(deadline: .now() + 10)
                timer.setEventHandler {
                    if proc.isRunning { proc.terminate() }
                    box.resume(nil)
                }
                timer.resume()

                do {
                    try proc.run()
                    let data = out.fileHandleForReading.readDataToEndOfFile()
                    proc.waitUntilExit()
                    timer.cancel()
                    guard proc.terminationStatus == 0,
                          let text = String(data: data, encoding: .utf8),
                          !text.isEmpty
                    else {
                        box.resume(nil)
                        return
                    }
                    box.resume(text)
                } catch {
                    timer.cancel()
                    box.resume(nil)
                }
            }
        }
    }

    private final class OnceBox: @unchecked Sendable {
        private let lock = NSLock()
        private var continuation: CheckedContinuation<String?, Never>?

        init(_ continuation: CheckedContinuation<String?, Never>) {
            self.continuation = continuation
        }

        func resume(_ value: String?) {
            lock.lock()
            let cont = continuation
            continuation = nil
            lock.unlock()
            cont?.resume(returning: value)
        }
    }
}
