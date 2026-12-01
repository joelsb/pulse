import Foundation

/// Composition point for all provider engines, in canonical display order.
enum ProviderFactory {
    /// - Parameter captureTitles: whether the Claude log parser may read
    ///   `ai-title` records (off = strictly content-blind). Set from
    ///   `SettingsStore.useSessionTitles` at launch.
    /// - Parameter pulseOAuthStore: shared across every Claude account (JSB-8)
    ///   — one Keychain service holds every account's grant already
    ///   distinguished by uuid, so one store instance is enough, and sharing
    ///   it is what lets Settings sign in through the same object every
    ///   `ClaudeProvider` reads from.
    /// - Parameter codexOAuthStore: JSB-9's Codex equivalent — shared with
    ///   Settings the same way, so a Codex sign-in updates the same object
    ///   `CodexProvider` reads from.
    /// - Parameter codexAccounts: JSB-112's extra Codex accounts, shared with
    ///   Settings for the same reason.
    /// - Parameter codexAccountEntries: the indexed extra accounts; each
    ///   becomes its own provider right after Codex, like a Claude account.
    static func makeAll(
        captureTitles: Bool = true,
        pulseOAuthStore: PulseOAuthStore = PulseOAuthStore(),
        codexOAuthStore: CodexOAuthStore = CodexOAuthStore(),
        codexAccounts: CodexAccounts? = nil,
        codexAccountEntries: [CodexAccountEntry] = [],
        claudeAccounts: ClaudeAccounts? = nil,
        claudeAccountEntries: [ClaudeAccountEntry] = [],
        geminiAccounts: GeminiAccounts? = nil,
        geminiAccountEntries: [GeminiAccountEntry] = [],
        registry: ProviderRegistry = .shared
    ) -> [any UsageProvider] {
        // Claude accounts are discovered from ~/.claude* at launch, so the
        // registry has to learn about them before anything reads allCases
        // (tab order, settings, menu bar).
        // JSB-112: only the Mac's own Claude login is read from disk; every
        // further Claude account is one Joel connected in Settings > Accounts.
        let accounts = [ClaudeAccount.primary()]
        let claudeProviders = claudeAccounts.map {
            ClaudeConnectedProvider.make(entries: claudeAccountEntries, accounts: $0)
        } ?? []
        let codexProviders = codexAccounts.map {
            CodexAccountProvider.make(entries: codexAccountEntries, accounts: $0)
        } ?? []
        let geminiProviders = geminiAccounts.map {
            GeminiAccountProvider.make(entries: geminiAccountEntries, accounts: $0)
        } ?? []
        registry.register(
            claudeAccounts: accounts.map(\.id) + claudeProviders.map(\.id),
            codexAccounts: codexProviders.map(\.id),
            geminiAccounts: geminiProviders.map(\.id)
        )

        var list: [any UsageProvider] = accounts.map {
            ClaudeProvider(account: $0, pulseOAuthStore: pulseOAuthStore, captureTitles: captureTitles)
        }
        list.append(contentsOf: claudeProviders)
        list.append(CodexProvider(codexOAuthStore: codexOAuthStore, accounts: codexAccounts))
        list.append(contentsOf: codexProviders)
        list.append(CursorProvider())
        list.append(CopilotProvider())
        list.append(GeminiProvider())
        list.append(contentsOf: geminiProviders)
        list.append(GrokProvider())
        return list
    }
}
