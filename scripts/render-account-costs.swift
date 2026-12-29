// Compiled with the real sources by scripts/render-account-costs.sh.
import AppKit
import SwiftUI

/// Only the account keys; AccountCosts keeps its own copy private.
struct SavedKeys: Decodable {
    struct Machine: Decodable { var days: [String: [String: Ignored]] }
    struct Ignored: Decodable {}
    var machines: [String: Machine]
}

func provider(for key: String) -> ProviderID? {
    switch key {
    case "anthropic": .claude
    case "openai-codex": .codex
    case AccountCosts.antigravityKey: .gemini
    case _ where key.hasPrefix("anthropic-"): .claudeConnected(uuid: key)
    case _ where key.hasPrefix("openai-codex-"): .codexAccount(slot: key)
    default: nil
    }
}

func fail(_ message: String) -> Never {
    FileHandle.standardError.write(Data("FAIL: \(message)\n".utf8))
    exit(1)
}

let output = URL(fileURLWithPath: CommandLine.arguments[1])
let input = CommandLine.arguments[2]
let data: Data, costs: AccountCosts, saved: SavedKeys
do {
    data = try Data(contentsOf: URL(fileURLWithPath: input))
    costs = try AccountCosts(data: data)
    saved = try JSONDecoder().decode(SavedKeys.self, from: data)
} catch {
    fail("cannot read costs in \(input): \(error)")
}

let keys = Set(saved.machines.values.flatMap { $0.days.values.flatMap(\.keys) }).sorted()
let rows = keys.compactMap { key in provider(for: key).map { (key: key, id: $0) } }
for key in keys where provider(for: key) == nil { print("not drawn, unknown key:", key) }
if rows.isEmpty { fail("no known account in \(input)") }

// This process's own defaults domain, never the app's.
UserDefaults.standard.set(CostPeriod.week.rawValue, forKey: AccountCostStore.periodKey)

func total(_ key: String) -> String { Formatters.groupedMoney(costs.cost(of: key, in: .week).total) }
for row in rows { print(row.key, total(row.key)) }

let view = HStack(alignment: .top, spacing: 16) {
    VStack {
        ForEach(rows, id: \.key) { row in
            ProviderOverviewRow(
                id: row.id, accountNumber: nil, name: row.key, record: ProviderRecord(),
                direction: .remaining, showPaceMarker: false, isSelected: row.key == rows.first?.key,
                cost: total(row.key), select: {}
            )
        }
    }
    .frame(width: 228)
    ForEach(Array(stride(from: 0, to: rows.count, by: 3)), id: \.self) { start in
        VStack {
            ForEach(rows[start..<min(start + 3, rows.count)], id: \.key) { AccountCostCard(costs: costs, key: $0.key) }
        }
        .frame(width: 336)
    }
}
.padding(16)
.background(Color.white)
.environment(\.colorScheme, .light)

_ = NSApplication.shared
let host = NSHostingView(rootView: view)
host.appearance = NSAppearance(named: .aqua)
host.frame = NSRect(origin: .zero, size: host.fittingSize)
let window = NSWindow(contentRect: host.frame, styleMask: .borderless, backing: .buffered, defer: false)
window.contentView = host
host.layoutSubtreeIfNeeded()
RunLoop.main.run(until: Date().addingTimeInterval(1))
let bitmap = host.bitmapImageRepForCachingDisplay(in: host.bounds)!
host.cacheDisplay(in: host.bounds, to: bitmap)
do {
    try bitmap.representation(using: .png, properties: [:])!.write(to: output)
} catch {
    fail("cannot write \(output.path): \(error.localizedDescription)")
}
