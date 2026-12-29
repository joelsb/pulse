import Foundation
import Observation

/// What one account cost in one period. A nil kind means its tool does not
/// record that kind, never that it was free.
struct AccountCost: Equatable, Sendable {
    var memory: Double?
    var subagent: Double?
    var main: Double
    /// Calls to a model without a known price, so not in `main`.
    var unpriced = 0

    var total: Double { (memory ?? 0) + (subagent ?? 0) + main }
}

enum CostPeriod: String, CaseIterable, Identifiable, Sendable {
    case today, week, month, all

    var id: String { rawValue }

    var label: String {
        switch self {
        case .today: "Today"
        case .week: "7 days"
        case .month: "30 days"
        case .all: "All"
        }
    }
}

/// The daily costs that `scripts/account-cost.py` saves every hour: per
/// machine, UTC day and account, in list-price US dollars. Read-only here.
struct AccountCosts: Sendable {
    /// The pi keys got their present logins between 9 Oct and 6 Nov 2026;
    /// before that `anthropic` was the login `anthropic-2` is now. Older days
    /// stay saved but are not shown, because they would name the wrong account.
    static let loginsSettled = "2026-11-07"
    static let antigravityKey = "antigravity"
    static let lateAfter: TimeInterval = 3 * 3600
    static var fileURL: URL { AppPaths.appSupport.appendingPathComponent("account-costs.json") }

    private struct File: Decodable {
        var machines: [String: Machine]
    }

    private struct Machine: Decodable {
        var readAt: Date?
        var days: [String: [String: Kinds]]
    }

    private struct Kinds: Decodable {
        var memory: Double?
        var subagent: Double?
        var main: Double
        var unpriced: Int?
    }

    private let machines: [String: Machine]

    init(data: Data) throws {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        machines = try decoder.decode(File.self, from: data).machines
    }

    static func load() -> AccountCosts? {
        (try? Data(contentsOf: fileURL)).flatMap { try? AccountCosts(data: $0) }
    }

    func cost(of key: String, in period: CostPeriod, now: Date = .now) -> AccountCost {
        let first = Self.firstDay(of: period, now: now)
        let splits = key != Self.antigravityKey
        var sum = AccountCost(memory: splits ? 0 : nil, subagent: splits ? 0 : nil, main: 0)
        for machine in machines.values {
            for (day, accounts) in machine.days where day >= first {
                guard let kinds = accounts[key] else { continue }
                if splits {
                    sum.memory! += kinds.memory ?? 0
                    sum.subagent! += kinds.subagent ?? 0
                }
                sum.main += kinds.main
                sum.unpriced += kinds.unpriced ?? 0
            }
        }
        return sum
    }

    /// Today counts as one of the 7 or 30 days.
    private static func firstDay(of period: CostPeriod, now: Date) -> String {
        let back: Double
        switch period {
        case .today: back = 0
        case .week: back = 6
        case .month: back = 29
        case .all: return loginsSettled
        }
        let day = now.addingTimeInterval(-back * 86400).formatted(.iso8601.year().month().day())
        return max(day, loginsSettled)
    }

    /// Machines whose newest costs are missing from the totals.
    func lateMachines(now: Date = .now) -> [String] {
        machines.filter { now.timeIntervalSince($0.value.readAt ?? .distantPast) > Self.lateAfter }.keys.sorted()
    }

    func readNote(now: Date = .now) -> String {
        let late = lateMachines(now: now)
        guard late.isEmpty, let oldest = machines.values.compactMap(\.readAt).min() else {
            return "Not up to date: " + late.joined(separator: ", ")
        }
        return "Read " + Formatters.relativeAge(of: oldest, now: now)
    }

    /// Which saved key each panel row shows, matched by login. Antigravity
    /// does not save which login ran a call, so its costs go on the first row.
    static func keys(
        claude: [ProviderID: String],
        codex: [ProviderID: String],
        claudeKeys: [String: String],
        codexKeys: [String: String]
    ) -> [ProviderID: String] {
        var result: [ProviderID: String] = [.gemini: antigravityKey]
        for (rows, keys) in [(claude, claudeKeys), (codex, codexKeys)] {
            for (id, login) in rows {
                result[id] = keys.first { $0.value == login }?.key
            }
        }
        return result
    }
}

/// The saved costs and the key each row shows, read again while the panel is open.
@MainActor
@Observable
final class AccountCostStore {
    /// The period chosen in the card, shared with the rail.
    nonisolated static let periodKey = "costPeriod"

    private(set) var costs: AccountCosts?
    private(set) var keys: [ProviderID: String] = [:]

    func update(costs: AccountCosts?, keys: [ProviderID: String]) {
        self.costs = costs
        self.keys = keys
    }
}
